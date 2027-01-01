variable "aap_admin_password" {
  type      = string
  sensitive = true
  default   = ""
}

variable "catcenter_ssh_password" {
  type        = string
  sensitive   = true
  description = "Password for the Catalyst Center maglev (SSH) user."
}

variable "dns_zone" {
  type        = string
  description = "Existing public Route 53 zone; hosts get <name>-<stack>.<zone> records."
}

variable "enable_aap" {
  description = "Ansible Automation Platform 2.7 on RHEL. A branch merge in NetBox triggers a job that renders and pushes switch config. Needs the installer tar in aap/ and the rh_* values. Uses enable_enterprise."
  type        = bool
  default     = false
}

variable "enable_c8kv" {
  description = "A Cisco Catalyst 8000V router from AWS Marketplace, as a discovery target for enable_orb."
  type        = bool
  default     = false
}

variable "enable_catcenter" {
  description = "Cisco Catalyst Center 3.1.5 from AWS Marketplace. The largest VM in the lab."
  type        = bool
  default     = false
}

variable "enable_clab" {
  description = "Four Arista cEOS switches and two Linux hosts in containerlab on one VM, as a discovery target for enable_orb. Needs the cEOS image in clab-images/."
  type        = bool
  default     = false
  # mitmproxy caps orb's egress at the vpc cidr, which blackholes clab mgmt
  validation {
    condition     = !(var.enable_clab && var.enable_mitmproxy)
    error_message = "enable_clab and enable_mitmproxy cannot both be true."
  }
}

variable "enable_community" {
  description = "NetBox Community on one VM."
  type        = bool
  default     = false
}

variable "enable_community_data" {
  description = "Loads demo data into enable_community."
  type        = bool
  default     = false
}

variable "enable_docker" {
  description = "NetBox Community from the netbox-docker compose stack."
  type        = bool
  default     = false
}

variable "enable_eks" {
  description = "A three-node EKS cluster. NetBox goes on with enterprise-helm.sh or community-helm.sh."
  type        = bool
  default     = false
}

variable "enable_ent_ha" {
  description = "NetBox Enterprise on three nodes behind a load balancer."
  type        = bool
  default     = false
}

variable "enable_enterprise" {
  description = "NetBox Enterprise on one VM, with backups to S3. Many other components tie back to it."
  type        = bool
  default     = false
}

variable "enable_enterprise_dr" {
  description = "A second Enterprise VM staged to restore the backup from enable_enterprise. The restore is run by hand."
  type        = bool
  default     = false
}

variable "enable_f5" {
  description = "An F5 BIG-IP from AWS Marketplace."
  type        = bool
  default     = false
}

variable "enable_ldap" {
  description = "A Windows domain controller as an LDAP login source for enable_enterprise. ad-ldap-config.txt is pasted into the console by hand."
  type        = bool
  default     = false
}

variable "enable_mitmproxy" {
  description = "A TLS-inspecting proxy. Removes direct internet access from the enable_enterprise and enable_orb VMs so everything goes through it."
  type        = bool
  default     = false
}

variable "enable_msft_dns_dhcp" {
  description = "A Windows server running DNS and DHCP, as a source for the Microsoft DNS and DHCP integrations run by enable_orb. Needs the nbl_registry_* values."
  type        = bool
  default     = false
}

variable "enable_orb" {
  description = "The discovery agent VM, plus Grafana. Discovers enable_c8kv, enable_clab and enable_msft_dns_dhcp when they are on, and sends results to enable_enterprise."
  type        = bool
  default     = false
}

variable "enable_postgres" {
  description = "An RDS Postgres database, used only by community-helm.sh on enable_eks."
  type        = bool
  default     = false
}

variable "enable_rhel" {
  description = "A bare RHEL VM for distro-specific tests."
  type        = bool
  default     = false
}

variable "enable_saml" {
  description = "A Keycloak server as a SAML login source for enable_enterprise. saml-config.txt is filled in and pasted into the console by hand."
  type        = bool
  default     = false
}

variable "enable_ubuntu" {
  description = "A bare Ubuntu VM for distro-specific tests."
  type        = bool
  default     = false
}

variable "enterprise_admin_password" {
  type        = string
  sensitive   = true
  description = "A password of at least 12 characters for the NetBox Enterprise admin user."
  validation {
    condition     = length(var.enterprise_admin_password) >= 12
    error_message = "NetBox Enterprise admin password must be at least 12 characters long."
  }
}

variable "enterprise_console_password" {
  type        = string
  sensitive   = true
  description = "A password of at least 6 characters for the NetBox Enterprise console user."
  validation {
    condition     = length(var.enterprise_console_password) >= 6
    error_message = "NetBox Enterprise console password must be at least 6 characters long."
  }
}

variable "enterprise_license_id" {
  type        = string
  sensitive   = true
  description = "License ID supplied by Netbox Labs for your NetBox Enterprise instance."
  validation {
    condition     = length(var.enterprise_license_id) > 0
    error_message = "NetBox Enterprise License ID must not be empty."
  }
}

variable "enterprise_version" {
  type        = string
  default     = ""
  description = "A NetBox Enterprise release to install, such as 2.6.0. Empty installs the latest."
}

variable "nbl_registry_token" {
  type      = string
  sensitive = true
}

variable "nbl_registry_user" {
  type      = string
  sensitive = true
}

variable "postgres_password" {
  type        = string
  sensitive   = true
  description = "A password of at least 8 characters for the PostgreSQL database."
  validation {
    condition     = length(var.postgres_password) >= 8
    error_message = "PostgreSQL password must be at least 8 characters long."
  }
}

variable "rh_client_id" {
  type      = string
  sensitive = true
  default   = ""
}

variable "rh_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}

variable "rh_registry_token" {
  type      = string
  sensitive = true
  default   = ""
}

variable "rh_registry_user" {
  type      = string
  sensitive = true
  default   = ""
}
