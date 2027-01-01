#!/bin/bash

set -xeuo pipefail

cd /root

%{ if proxy_url != "" ~}
# used by curl, ignored by EC (which needs them passed explicitly as install command args)
# no_proxy or IMDS gets proxied and answers with mitmproxy's identity
export http_proxy="${proxy_url}" https_proxy="${proxy_url}"
export no_proxy="localhost,127.0.0.1,169.254.169.254" NO_PROXY="localhost,127.0.0.1,169.254.169.254"

# add the tls proxy cert to this hosts trust store, the installer's --private-ca doesn't reach containerd
cat > /etc/pki/ca-trust/source/anchors/mitmproxy-ca-cert.pem << 'CACERT'
${ca_cert_pem}
CACERT
update-ca-trust

# wait for mitmproxy to work
until curl -s -o /dev/null https://app.enterprise.netboxlabs.com; do sleep 5; done
%{ endif ~}

# install netbox enterprise
# note: the channel segment in the url is ignored, only the server-side setting matters
curl -f "https://app.enterprise.netboxlabs.com/embedded/netbox-enterprise/ignored" -H "Authorization: ${enterprise_license_id}" -o netbox-enterprise.tgz -s

tar zxvf netbox-enterprise.tgz

cat << 'EOF' > config.yaml
${config_yaml}
EOF

# use the account's exportable wildcard certificate for the lab's zone if there is one; without it the installer self-signs
dnf -y install jq
TLS_ARGS=""
CERT_ARN=$(aws acm list-certificates --region ${region} --query "CertificateSummaryList[?DomainName=='*.${dns_zone}' && ExportOption=='ENABLED'].CertificateArn | [0]" --output text)
if [ "$CERT_ARN" != "None" ]; then
  openssl rand -hex 16 | tr -d '\n' > tls.pass
  aws acm export-certificate --region ${region} --certificate-arn "$CERT_ARN" --passphrase fileb://tls.pass > tls.json
  jq -r '.Certificate, .CertificateChain' tls.json > tls.crt
  jq -r .PrivateKey tls.json | openssl pkey -passin file:tls.pass -out tls.key
  rm tls.pass tls.json
  TLS_ARGS="--tls-cert tls.crt --tls-key tls.key --hostname ${netbox_hostname}"
fi

./netbox-enterprise install \
  --license license.yaml \
  $TLS_ARGS \
  --admin-console-password ${enterprise_console_password} \
  --config-values config.yaml \
%{ if proxy_url != "" ~}
  --http-proxy ${proxy_url} \
  --https-proxy ${proxy_url} \
%{ endif ~}
  --yes

# place wheelhouse plugin install script
cat << 'EOF' > enterprise-wheelhouse.sh
${enterprise_wh_sh}
EOF

chmod +x enterprise-wheelhouse.sh

# make a dummy cert for saml
mkdir saml
openssl req -x509 -newkey rsa -keyout saml/key.pem -out saml/cert.pem -nodes -subj /CN=example.org

# automatically run enterprise shell on login
echo './netbox-enterprise shell' >> /root/.bash_profile

# handy shortcuts
cat << 'EOF' >> /root/.bashrc
alias klogs='kubectl -n kotsadm logs deployment/netbox-enterprise -f'
alias kexec='kubectl -n kotsadm exec deployment/netbox-enterprise -it -- /bin/bash'
EOF

# diode db flush
cat << 'EOF' >> clear-deviations.sh
${clear_deviations_sh}
EOF

chmod +x clear-deviations.sh

# point disaster recovery at s3 -- what the console's backup settings form does, via the kotsadm pod's /kots
until ./netbox-enterprise shell -c "kubectl exec -n kotsadm deploy/kotsadm -- /kots velero configure-aws-s3 access-key \
  --namespace kotsadm \
  --bucket ${bucket} \
  --path nbe-backups \
  --region ${region} \
  --access-key-id ${access_key_id} \
  --secret-access-key ${secret_access_key}"; do sleep 30; done

export KUBECONFIG=/var/lib/embedded-cluster/k0s/pki/admin.conf
export PATH=/var/lib/embedded-cluster/bin:$PATH

%{ if enable_orb ~}
# mint a diode ingest credential and publish it to s3 for the orb host to fetch
# this is the same call the Client Credentials > Add button makes in the web ui
cat << 'EOF' > mint-diode-creds.py
from netbox_diode_plugin.client import create_client
creds = create_client(None, "orb1", "diode:ingest")
print("CLIENT_ID", creds["client_id"])
print("CLIENT_SECRET", creds["client_secret"])
EOF

# retry until netbox is up and diode's hydra is actually issuing tokens -- the
# deployments report Available well before that. manage.py shell mixes a startup
# banner into stdout, so keep the whole thing and pick the two lines we want out
until MINT_OUTPUT=$(kubectl exec -i -n kotsadm deploy/netbox-netbox -c netbox -- /opt/netbox/netbox/manage.py shell < mint-diode-creds.py); do sleep 30; done
CLIENT_ID=$(awk '/^CLIENT_ID/ {print $2}' <<< "$MINT_OUTPUT")
CLIENT_SECRET=$(awk '/^CLIENT_SECRET/ {print $2}' <<< "$MINT_OUTPUT")
# the orb host's scan.sh downloads this as its .env
# by name: netbox only answers on its hostnames, and mitmproxy needs a name to mint a cert for
# no /diode path: nbe 2.6's gateway routes grpc only at /diode.v1.IngesterService/
cat << EOF > diode.env
DIODE_SERVER=grpcs://${netbox_hostname}
%{ if proxy_url == "" ~}
DIODE_SKIP_TLS_VERIFY=true
%{ endif ~}
DIODE_CLIENT_ID=$CLIENT_ID
DIODE_CLIENT_SECRET=$CLIENT_SECRET
EOF

aws s3 cp diode.env "s3://${bucket}/diode.env"
%{ endif ~}

# admin api token for post-install setup -- retry until netbox answers
until RESP=$(curl -skf -X POST https://${netbox_hostname}/api/users/tokens/provision/ \
  -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"${enterprise_admin_password}"}'); do sleep 30; done
TOKEN="nbt_$(jq -r .key <<< "$RESP").$(jq -r .token <<< "$RESP")"
nb() { curl -skf -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "https://${netbox_hostname}/api/$1" -d "$2"; }

# change management policy: one admin approval required to merge a branch
POLICY_ID=$(nb plugins/changes/policies/ '{"name": "require-approval", "is_default": true}' | jq -r .id)
nb plugins/changes/policy-rules/ "{\"policy\": $POLICY_ID, \"name\": \"at-least-one-admin\", \"min_reviews\": 1, \"reviewers\": [$(jq -r .user.id <<< "$RESP")]}"

# hand the api token to the orb and aap hosts, which wait for this file
cat << EOF > netbox.env
NETBOX_API=https://${netbox_hostname}/
NETBOX_TOKEN=$TOKEN
EOF
aws s3 cp netbox.env "s3://${bucket}/netbox.env"

# platform ui: a regular user with view-all for visual explorer to be linked to, since superusers can't be linked
VIEWER_ID=$(nb users/users/ "{\"username\": \"ve-viewer\", \"password\": \"$(openssl rand -base64 24)\"}" | jq -r .id)
OBJECT_TYPES=$(curl -skf -H "Authorization: Bearer $TOKEN" "https://${netbox_hostname}/api/core/object-types/?limit=1000&brief=1" | jq -c '[.results[] | "\(.app_label).\(.model)"]')
nb users/permissions/ "{\"name\": \"ve-viewer\", \"actions\": [\"view\"], \"object_types\": $OBJECT_TYPES, \"users\": [$VIEWER_ID]}"

# platform ui: clear the built-in admin's forced authenticator setup and password change, with keycloak's own admin cli
cat << 'EOF' > keycloak-skip-first-login-steps.sh
cd /opt/keycloak/bin
./kcadm.sh config credentials --insecure --config /tmp/kcadm.config --server https://netbox-keycloak-service:8443/sso --realm master --user $KC_BOOTSTRAP_ADMIN_USERNAME --password $KC_BOOTSTRAP_ADMIN_PASSWORD
./kcadm.sh update --insecure --config /tmp/kcadm.config users/777c2c5e-9b3c-4719-9d00-195f7d4f65a0 --target-realm netbox --set 'requiredActions=[]'
EOF

# retry until keycloak has created the account, a little after netbox comes up
until kubectl exec -i -n kotsadm netbox-keycloak-0 -- bash < keycloak-skip-first-login-steps.sh; do sleep 30; done

%{ if enable_msft_dns_dhcp ~}
# pre-populate the msft dhcp & dns discovery integrations's custom fields so we dont have to do the bootstrap round
nb extras/custom-fields/ '[
  {"name": "msft_dns_additional_names", "type": "json", "object_types": ["ipam.ipaddress"], "ui_editable": "no",
   "label": "Microsoft DNS Additional Names", "description": "Additional DNS names pointing to this IP address"},
  {"name": "dhcp_server", "type": "text", "object_types": ["ipam.prefix"], "ui_editable": "no",
   "label": "DHCP Server", "description": "Source DHCP server hostname or IP that this scope was synced from"},
  {"name": "msft_dhcp_scope_name", "type": "text", "object_types": ["ipam.prefix"], "ui_editable": "no",
   "label": "MS DHCP Scope Name", "description": "Microsoft DHCP scope display name"},
  {"name": "msft_dhcp_scope_state", "type": "text", "object_types": ["ipam.prefix"], "ui_editable": "no",
   "label": "MS DHCP Scope State", "description": "Microsoft DHCP scope state (e.g. Active, Inactive)"},
  {"name": "msft_dhcp_scope_start_range", "type": "text", "object_types": ["ipam.prefix"], "ui_editable": "no",
   "label": "MS DHCP Scope Start Range", "description": "First address in the Microsoft DHCP scope range"},
  {"name": "msft_dhcp_scope_end_range", "type": "text", "object_types": ["ipam.prefix"], "ui_editable": "no",
   "label": "MS DHCP Scope End Range", "description": "Last address in the Microsoft DHCP scope range"},
  {"name": "msft_dhcp_lease_duration_seconds", "type": "integer", "object_types": ["ipam.prefix"], "ui_editable": "no",
   "label": "MS DHCP Lease Duration (seconds)", "description": "Microsoft DHCP scope lease duration in seconds"},
  {"name": "msft_dhcp_options", "type": "json", "object_types": ["ipam.prefix"], "ui_editable": "no",
   "label": "MS DHCP Options", "description": "Microsoft DHCP scope-level option values as reported by Get-DhcpServerv4OptionValue. List of objects with OptionId, Name, Type, Value."}
]'
%{ endif ~}