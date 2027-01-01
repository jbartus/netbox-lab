# What this is

A Terraform project that builds short-lived NetBox labs in AWS: NetBox Community, NetBox Enterprise, and the things they talk to (discovery targets, auth servers, a proxy). It exists for three things:

- Hands-on learning: finding out how a NetBox feature works by building it.
- Proving and testing: each component is a reproducible example that shows something works, or shows where it breaks.
- Demonstrations: a live environment to show that feature to someone else.

Everything is meant to live for hours, then be destroyed. Nothing here is production practice.

Read the relevant `.tf` and `.sh.tpl` before predicting what the lab will do; the scripts are short and are the only spec.

# How it is put together

- Each component is one `<name>.tf` behind an `enable_<name>` boolean, all `false` by default. `terraform.tfvars` (gitignored, copied from `terraform.tfvars.example`) turns them on and holds the passwords and license ID.
- Each VM configures itself on first boot from `<name>.sh` or `<name>.sh.tpl`, run by cloud-init as root. Terraform finishing only means the VMs exist; the installs run for minutes after that.
- VMs that depend on each other hand off through files in the lab's S3 bucket (`bucket_name` output). Example: the Enterprise VM finishes installing and publishes its API token to the bucket; the orb and AAP VMs wait for that file, then use the token to talk to NetBox. A VM that seems stuck is usually waiting on a file its upstream never wrote, so look at the upstream VM first.
- No SSH from outside. Shell access is AWS SSM (`ssm.tf`), using the `*_ssm_command` outputs. To log into a host that can't run the SSM agent, use the orb VM as the jump box: open a shell on it and SSH on from there.

# First-time setup

1. Tools: `terraform aws session-manager-plugin kubectl helm`, plus `tmux` for the `ui/` shell tab. On a Mac: `brew install terraform awscli kubernetes-cli helm tmux` and `brew install --cask session-manager-plugin`. The plugin is what lets `aws ssm start-session` open a shell; without it every shell command and the UI's shell tab fail.
   On Ubuntu or WSL:
   - terraform: https://developer.hashicorp.com/terraform/tutorials/aws-get-started/install-cli
   - aws cli: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html
   - session manager plugin: https://docs.aws.amazon.com/systems-manager/latest/userguide/install-plugin-debian-and-ubuntu.html
   - kubectl: `sudo apt install -y kubectl`
   - helm: https://helm.sh/docs/intro/install/#from-apt-debianubuntu
2. AWS credentials that work: `aws sts get-caller-identity`. The `[default]` profile in `~/.aws/config` must be an SSO profile that `aws sso login` can refresh, because the UI's sign-in button runs exactly that. The region comes from that profile; nothing in the repo sets one.
3. `terraform init`, then `cp terraform.tfvars.example terraform.tfvars` and edit it.
4. `dns_zone` must be a public Route 53 zone that already exists in the account. Hosts get `<name>-<stack>.<zone>` records. The stack is the username plus three characters fixed at a checkout's first `apply` (`providers.tf`), which is what lets several people share one account and one person run two labs at once.
5. NetBox Enterprise needs `enterprise_license_id`.
6. Some components need a vendor download dropped in a gitignored folder before `apply`, because the vendors do not allow redistribution: the Arista cEOS image in `clab-images/`, the AAP installer tar in `aap/`.
7. Install the NetBox Labs agent skills, which cover NetBox itself (discovery, assurance, the API): https://github.com/netboxlabs/skills

# Build, use, destroy

- `terraform apply`, use it, `terraform destroy`. To try one component without editing the file: `terraform apply -var enable_eks=true -var enable_enterprise=false`. Destroy with the same `-var` flags.
- Poking at a running lab is fine: log in, change things by hand, test an idea. `destroy` wipes all of it.
- A change to the repo's own files is different. The setup scripts only run on a VM's first boot, so editing a `.sh.tpl` doesn't change a VM that is already up. The only proof that a script change works is a fresh build, so test those with `destroy` then `apply` before committing.
- For the same reason, Terraform's forced-replacement warnings do not matter here; anything that would break a fresh `apply` does.
- How long after `apply` returns before it is usable: Community about 5 minutes, Enterprise about 10, three-node Enterprise HA about 15. An EKS cluster takes about 11 minutes inside `apply` and about 11 to destroy.
- A lab stops itself 48 hours after the last `apply` (`autostop.tf`): VMs stop, EKS nodes scale to zero, the Postgres database stops. Run `apply` again to push that back 48 hours.
- `apply` does not wake a stopped lab. Start it first (`aws ec2 start-instances`, `aws eks update-nodegroup-config --scaling-config desiredSize=3`, `aws rds start-db-instance`), then `apply`, which points the DNS names at the new public IPs. On VMs that are still stopped, `apply` fails on those records and leaves the VMs alone.
- Stopped is not destroyed: disks, the EKS control plane and its NAT gateway keep billing.
- To run two labs side by side, for example to compare two Enterprise versions, use a Terraform workspace per lab: `terraform workspace new v26`, then `terraform apply -var enterprise_version=2.6.0`. Each workspace is a separate lab with its own stack ID and hostnames. Check `terraform workspace show` before every `apply` or `destroy`, and destroy a workspace's lab before deleting the workspace.
- Always destroy when done. Every resource is tagged `Owner=<username>`, `Stack=<stack>` and `Created=<time of first apply>`; in a shared account, other owners' resources belong to teammates and must be left alone.

# Getting in

- `terraform output` lists URLs and SSM commands for whatever is enabled.
- Shell: paste an `*_ssm_command` output. It opens as a root login shell, because it carries `--document-name AWS-StartInteractiveCommand --parameters command='sudo -i'`. Nobody has to type `sudo -i`, and one `exit` ends the session. The Windows host's command has no such flags, since Windows has no `sudo`.
- Certificates are self-signed, so browsers warn. That is expected. The exception is single-node Enterprise: if the account has an exportable ACM wildcard certificate for `dns_zone`, it is installed with that and browsers do not warn.
- Logins come from `terraform.tfvars` (`enterprise_admin_password`, `enterprise_console_password`); Community is `admin` / `admin`.
- The Enterprise admin console (port 30000) and Grafana only accept the public IP that ran `apply`. If they time out, the person's IP changed; re-run `apply`.
- `kubectl` on an Enterprise host only exists inside the installer's own shell, `/root/netbox-enterprise shell`. Where a person already is depends on the host:
  - Single-node Enterprise (`enterprise.sh.tpl`): the script adds `./netbox-enterprise shell` to `/root/.bash_profile`, so every root login shell is already inside it. Give plain `kubectl ...` commands. Typing `exit` once drops to an ordinary root shell.
  - That line is written after the install step, so if the install failed the person is in a plain root shell with no `kubectl`. Debug from the cloud-init log instead.
  - HA nodes (`ent-ha*.sh.tpl`) do not add it. Run `./netbox-enterprise shell` first.
  - Anything non-interactive (cloud-init, `aws ssm send-command`) never reads `.bash_profile`. Wrap the command: `./netbox-enterprise shell -c "kubectl ..."`.
- There is no Docker on an Enterprise host; everything there runs under Kubernetes. Docker is on the orb, mitmproxy, clab, keycloak and docker hosts.

# The UI

`ui/ui.sh` starts a local web page at http://127.0.0.1:8000 that does everything above without typing commands. It is optional, needs `uv` and `tmux`, and is written for a Mac.

- Settings: tick components and edit values; it saves to `terraform.tfvars`.
- Run: buttons for `init`, `plan`, `apply` and `destroy`, with live output. The last run's output is kept in `ui/run.log`.
- Outputs: the URLs and commands from `terraform output`, as links.
- Sign in: a button that runs `aws sso login`.
- cloud-init tab: one sub-tab per Linux host, following `/var/log/cloud-init-output.log` from its first line. It reads the whole log again each time it is opened.
- Shell tabs: one per host, each a tmux session on a private socket, retried every 5 seconds until the host's SSM agent registers. They survive closing the page. After a successful run, the tabs of hosts that no longer exist are closed, because an SSM session never notices its instance is gone.
- Claude tab: runs `claude` in the repo, with no MCP servers or connectors loaded because the page is often screenshared.
- To read what is on someone's shell tab without disturbing it: `tmux -L lab ls`, then `tmux -L lab capture-pane -p -t <host> -S -200`.
- Stop it with Ctrl-C in the terminal that started it.

# When it breaks

1. Is the install still running? `cloud-init status` on the host. `tail -n 50 /var/log/cloud-init-output.log` shows where it is or where it died.
2. The exact script that ran: `cat /var/lib/cloud/instance/scripts/part-001`.
3. Waiting on another host? `aws s3 ls s3://<bucket_name>/` shows which hand-off files exist.
4. Enterprise: inside `./netbox-enterprise shell`, `kubectl get pods -A` and `kubectl -n kotsadm get netboxenterprise` show what is not Ready and why.

# Component notes

## Catalyst Center (`enable_catcenter`)

- The API comes up 10 to 20 minutes after the GUI.

## Community (`enable_community`)

- `community.sh.tpl` deliberately follows the NetBox installation docs as closely as possible.

## EKS (`enable_eks`)

- No ingress controller. Reach NetBox with `kubectl port-forward`.

## Enterprise HA (`enable_ent_ha`)

- The load balancer URL is the way in. The per-node names are for troubleshooting: they reach one node directly, bypassing the load balancer. A node that is stopped and started comes back with a new public IP, so its name points at the old one until the next `apply`.

## The proxy (`enable_mitmproxy`)

`enable_mitmproxy` adds a proxy VM that decrypts and re-signs TLS with a lab-made CA, the way a corporate inspection proxy does. Turning it on also removes direct internet access from the Enterprise and orb VMs, so everything they fetch has to go through it.

It tests four separate things, two per VM:

- Orb, pulling in: can the discovery agent be downloaded and started on the orb VM through the proxy?
- Orb, sending out: can the agent then reach its Diode endpoint through the proxy?
- Enterprise, pulling in: can the installer download everything it needs and pull all its images through the proxy?
- Enterprise, sending out: once installed, can it connect outbound through the proxy for its license check, phoning home, and producing a support bundle?

## Orb (`enable_orb`)

Discovery does not start on its own. Run `./scan.sh` in the root shell on the orb VM.
