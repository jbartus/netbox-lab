#!/bin/bash

set -xeuo pipefail

dnf install -y https://s3.amazonaws.com/ec2-downloads-windows/SSMAgent/latest/linux_amd64/amazon-ssm-agent.rpm
dnf install -y ansible-core unzip jq

curl -sSo /tmp/awscliv2.zip https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip
unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install

# the containerized installer runs rootless podman as a regular user, which needs a lingering systemd user session
EC2_UID=$(id -u ec2-user)
loginctl enable-linger ec2-user
until [ -S /run/user/$EC2_UID/bus ]; do sleep 2; done

cd /home/ec2-user
/usr/local/bin/aws s3 cp "s3://${bucket}/${installer}.tar.gz" .
tar -xf ${installer}.tar.gz

# growth topology on one host, minus hub and metrics
HOST=$(hostname -f)
cat << EOF > ${installer}/inventory-lab
[automationgateway]
$HOST

[automationcontroller]
$HOST

[automationeda]
$HOST

[database]
$HOST

EOF

cat << 'EOF' >> ${installer}/inventory-lab
[all:vars]
ansible_connection=local
postgresql_admin_username=postgres
postgresql_admin_password=${admin_password}
registry_username=${registry_user}
registry_password=${registry_token}
redis_mode=standalone
# the 2.7 installer fails preflight without this
automationmetrics_skip_install=true
gateway_admin_password=${admin_password}
gateway_pg_password=${admin_password}
controller_admin_password=${admin_password}
controller_pg_password=${admin_password}
controller_percent_memory_capacity=0.5
eda_admin_password=${admin_password}
eda_pg_password=${admin_password}
EOF

for svc in gateway controller eda; do echo "$${svc}_pg_host=$HOST" >> ${installer}/inventory-lab; done

chown -R ec2-user: /home/ec2-user/${installer}
sudo -iu ec2-user env XDG_RUNTIME_DIR=/run/user/$EC2_UID \
  bash -c "cd ${installer} && ansible-playbook -i inventory-lab ansible.containerized_installer.install"

API=https://localhost/api/controller/v2
curl -fsSk -u 'admin:${admin_password}' -H 'Content-Type: application/json' -X POST $API/config/subscriptions/ \
  -d '{"subscriptions_client_id": "${rh_client_id}", "subscriptions_client_secret": "${rh_client_secret}"}' > /root/rh-subscriptions.json
SUB_ID=$(jq -r '[.[] | select(.product_name | test("Ansible Automation Platform"))][0].subscription_id' /root/rh-subscriptions.json)
curl -fsSk -u 'admin:${admin_password}' -H 'Content-Type: application/json' -X POST $API/config/attach/ \
  -d "{\"subscription_id\": \"$SUB_ID\"}"
curl -fsSk -u 'admin:${admin_password}' -H 'Content-Type: application/json' -X PATCH $API/settings/jobs/ \
  -d '{"AWX_TASK_ENV": {"ANSIBLE_DEPRECATION_WARNINGS": "False", "ANSIBLE_ACTION_WARNINGS": "False"}}'

# podman 5+ dropped slirp4netns, which the installer hard-codes for job containers (red hat kb 7149971)
sed -i 's/"--network", "slirp4netns:enable_ipv6=true", //' /home/ec2-user/aap/controller/etc/settings.py
sudo -iu ec2-user env XDG_RUNTIME_DIR=/run/user/$EC2_UID systemctl --user restart automation-controller-web automation-controller-task

%{ if enable_enterprise ~}
# branch merge in netbox -> eda -> render-push job; netbox objects are created from here since only aap knows its own ip

# wait for enterprise to publish its api url and token
until /usr/local/bin/aws s3 cp --quiet "s3://${bucket}/netbox.env" /root/netbox.env; do sleep 30; done
. /root/netbox.env

NETBOX_API=$${NETBOX_API%/}
aap_ip=$(hostname -I | awk '{print $1}')

######## netbox ########

# the template file from the repo, written out for the post below
cat << 'EOF' > /root/arista-leaf.j2
${arista_leaf_j2}
EOF

# leaf config template, rendered per device by the push job
template_id=$(jq -n --rawfile t /root/arista-leaf.j2 '{name: "arista-leaf", template_code: $t}' |
  curl -fsSk -X POST $NETBOX_API/api/extras/config-templates/ \
    -H "Authorization: Bearer $NETBOX_TOKEN" \
    -H 'Content-Type: application/json' \
    -d @- | jq -r .id)

# leaf role carries the template to every leaf discovery finds
curl -fsSk -X POST $NETBOX_API/api/dcim/device-roles/ \
  -H "Authorization: Bearer $NETBOX_TOKEN" \
  -H 'Content-Type: application/json' \
  -d @- << EOF
{
  "name": "leaf",
  "slug": "leaf",
  "config_template": $template_id
}
EOF

# values the template fills in: default route and admin password hash
curl -fsSk -X POST $NETBOX_API/api/extras/config-contexts/ \
  -H "Authorization: Bearer $NETBOX_TOKEN" \
  -H 'Content-Type: application/json' \
  -d @- << 'EOF'
{
  "name": "arista",
  "data": {
    "default_gateway": "172.20.20.1",
    "admin_sha512": "$6$esewdmY.Dy1mDbpI$67jBp7JhEcWPV.o8PI5C2Aq0YOjRrHJwXDnY.5GvNFuFOYRP/XTzwIfkVi7XY.jOOnQjGPpWgDdKwUCIOz3VE1"
  }
}
EOF

# webhook into the eda rulebook listening on aap port 5000
webhook_id=$(curl -fsSk -X POST $NETBOX_API/api/extras/webhooks/ \
  -H "Authorization: Bearer $NETBOX_TOKEN" \
  -H 'Content-Type: application/json' \
  -d @- << EOF | jq -r .id
{
  "name": "aap-eda",
  "payload_url": "http://$aap_ip:5000/endpoint",
  "http_method": "POST",
  "http_content_type": "application/json"
}
EOF
)

# fire that webhook once per branch merge
curl -fsSk -X POST $NETBOX_API/api/extras/event-rules/ \
  -H "Authorization: Bearer $NETBOX_TOKEN" \
  -H 'Content-Type: application/json' \
  -d @- << EOF
{
  "name": "branch-merged-to-aap",
  "object_types": ["netbox_branching.branch"],
  "event_types": ["branch_merged"],
  "action_type": "webhook",
  "action_object_type": "extras.webhook",
  "action_object_id": $webhook_id
}
EOF

######## aap controller ########

# wait for the controller to come back from the restart above
until curl -fsSk https://localhost/api/controller/v2/ping/ > /dev/null; do sleep 10; done

# custom credential type that hands jobs the netbox url and token as env vars
netbox_type_id=$(curl -fsSk -X POST https://localhost/api/controller/v2/credential_types/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << 'EOF' | jq -r .id
{
  "name": "netbox",
  "kind": "cloud",
  "inputs": {
    "fields": [
      {"id": "netbox_api", "type": "string", "label": "NetBox URL"},
      {"id": "netbox_token", "type": "string", "label": "NetBox API token", "secret": true}
    ],
    "required": ["netbox_api", "netbox_token"]
  },
  "injectors": {
    "env": {"NETBOX_API": "{{ netbox_api }}", "NETBOX_TOKEN": "{{ netbox_token }}"}
  }
}
EOF
)

# netbox login for the inventory sync and the render task
netbox_cred_id=$(curl -fsSk -X POST https://localhost/api/controller/v2/credentials/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << EOF | jq -r .id
{
  "name": "netbox-lab",
  "organization": 1,
  "credential_type": $netbox_type_id,
  "inputs": {"netbox_api": "$NETBOX_API", "netbox_token": "$NETBOX_TOKEN"}
}
EOF
)

machine_type_id=$(curl -fsSk 'https://localhost/api/controller/v2/credential_types/?name=Machine' \
  -u 'admin:${admin_password}' | jq -r '.results[0].id')

# switch login for the push
arista_cred_id=$(curl -fsSk -X POST https://localhost/api/controller/v2/credentials/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << EOF | jq -r .id
{
  "name": "arista",
  "organization": 1,
  "credential_type": $machine_type_id,
  "inputs": {"username": "admin", "password": "admin"}
}
EOF
)

# this repo, synced on every launch so jobs run the latest playbook
project_id=$(curl -fsSk -X POST https://localhost/api/controller/v2/projects/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << 'EOF' | jq -r .id
{
  "name": "netbox-lab",
  "organization": 1,
  "scm_type": "git",
  "scm_url": "https://github.com/jbartus/netbox-lab",
  "scm_update_on_launch": true
}
EOF
)

# a job template can only name a playbook once the project has synced
until curl -fsSk https://localhost/api/controller/v2/projects/$project_id/ \
  -u 'admin:${admin_password}' | jq -e '.status == "successful"'; do sleep 10; done

# inventory filled from netbox
inventory_id=$(curl -fsSk -X POST https://localhost/api/controller/v2/inventories/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d '{"name": "netbox", "organization": 1}' | jq -r .id)

# resync from netbox on every launch so newly discovered switches are included
curl -fsSk -X POST https://localhost/api/controller/v2/inventory_sources/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << EOF
{
  "name": "netbox",
  "inventory": $inventory_id,
  "source": "scm",
  "source_project": $project_id,
  "source_path": "aap/nb-inventory.yml",
  "credential": $netbox_cred_id,
  "overwrite": true,
  "update_on_launch": true
}
EOF

# the push job: render each leaf in netbox and replace its running config
job_template_id=$(curl -fsSk -X POST https://localhost/api/controller/v2/job_templates/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << EOF | jq -r .id
{
  "name": "netbox-render-push",
  "inventory": $inventory_id,
  "project": $project_id,
  "playbook": "aap/nb-render-push.yaml",
  "diff_mode": true
}
EOF
)

# the job needs both logins
for cred_id in $netbox_cred_id $arista_cred_id; do
  curl -fsSk -X POST https://localhost/api/controller/v2/job_templates/$job_template_id/credentials/ \
    -u 'admin:${admin_password}' \
    -H 'Content-Type: application/json' \
    -d "{\"id\": $cred_id}"
done

# eda launches the job as its own user, so the jobs list shows where it came from
eda_password=$(openssl rand -hex 16)

curl -fsSk -X POST https://localhost/api/gateway/v1/users/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d "{\"username\": \"eda\", \"password\": \"$eda_password\"}"

# the gateway takes a moment to sync new users to the controller
until eda_user_id=$(curl -fsSk 'https://localhost/api/controller/v2/users/?username=eda' \
  -u 'admin:${admin_password}' | jq -er '.results[0].id'); do sleep 5; done

execute_role_id=$(curl -fsSk 'https://localhost/api/controller/v2/role_definitions/?name=JobTemplate+Execute' \
  -u 'admin:${admin_password}' | jq -r '.results[0].id')

# eda may launch the push job and nothing else
curl -fsSk -X POST https://localhost/api/controller/v2/role_user_assignments/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << EOF
{
  "role_definition": $execute_role_id,
  "user": $eda_user_id,
  "object_id": "$job_template_id"
}
EOF

######## aap eda ########

# eda keeps its own projects, so register the repo again
eda_project_id=$(curl -fsSk -X POST https://localhost/api/eda/v1/projects/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << 'EOF' | jq -r .id
{
  "name": "netbox-lab",
  "organization_id": 1,
  "url": "https://github.com/jbartus/netbox-lab"
}
EOF
)

# rulebooks are listed only once the import finishes
until curl -fsSk https://localhost/api/eda/v1/projects/$eda_project_id/ \
  -u 'admin:${admin_password}' | jq -e '.import_state == "completed"'; do sleep 10; done

rulebook_id=$(curl -fsSk "https://localhost/api/eda/v1/rulebooks/?project_id=$eda_project_id&name=netbox.yml" \
  -u 'admin:${admin_password}' | jq -r '.results[0].id')

aap_type_id=$(curl -fsSk 'https://localhost/api/eda/v1/credential-types/?name=Red+Hat+Ansible+Automation+Platform' \
  -u 'admin:${admin_password}' | jq -r '.results[0].id')

decision_env_id=$(curl -fsSk 'https://localhost/api/eda/v1/decision-environments/?name=Default+Decision+Environment' \
  -u 'admin:${admin_password}' | jq -r '.results[0].id')

# eda's controller login, as the eda user
eda_cred_id=$(curl -fsSk -X POST https://localhost/api/eda/v1/eda-credentials/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << EOF | jq -r .id
{
  "name": "aap",
  "organization_id": 1,
  "credential_type_id": $aap_type_id,
  "inputs": {
    "host": "https://$aap_ip/api/controller/",
    "username": "eda",
    "password": "$eda_password",
    "verify_ssl": false
  }
}
EOF
)

# run the rulebook, listening on port 5000 for netbox's merge webhook
curl -fsSk -X POST https://localhost/api/eda/v1/activations/ \
  -u 'admin:${admin_password}' \
  -H 'Content-Type: application/json' \
  -d @- << EOF
{
  "name": "netbox-branch-merge",
  "organization_id": 1,
  "rulebook_id": $rulebook_id,
  "decision_environment_id": $decision_env_id,
  "eda_credentials": [$eda_cred_id],
  "restart_policy": "always"
}
EOF

%{ endif ~}
