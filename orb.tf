resource "aws_security_group" "orb" {
  count  = var.enable_orb ? 1 : 0
  vpc_id = module.vpc.vpc_id
}

# allow outbound by default, but not if mitmproxy is enabled
resource "aws_vpc_security_group_egress_rule" "orb_allow_all_out" {
  count             = var.enable_orb && !var.enable_mitmproxy ? 1 : 0
  security_group_id = aws_security_group.orb[0].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# proxy is the only way out, or nothing proves the traffic went through it
resource "aws_vpc_security_group_egress_rule" "orb_allow_vpc_out" {
  count             = var.enable_orb && var.enable_mitmproxy ? 1 : 0
  security_group_id = aws_security_group.orb[0].id
  cidr_ipv4         = module.vpc.vpc_cidr_block
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "orb_allow_grafana_in" {
  count             = var.enable_orb ? 1 : 0
  security_group_id = aws_security_group.orb[0].id
  cidr_ipv4         = local.my_cidr
  from_port         = 3000
  to_port           = 3000
  ip_protocol       = "tcp"
}

resource "aws_instance" "orb_instance" {
  count                  = var.enable_orb ? 1 : 0
  ami                    = data.aws_ssm_parameter.al2023_ami_arm64.value
  instance_type          = "t4g.large"
  subnet_id              = module.vpc.public_subnets[0]
  vpc_security_group_ids = [aws_security_group.orb[0].id]
  user_data = templatefile("${path.module}/orb.sh.tpl", {
    nbl_registry_user  = var.nbl_registry_user,
    nbl_registry_token = var.nbl_registry_token,
    orb_pro            = var.enable_msft_dns_dhcp
    orb_telemetry      = var.enable_c8kv || var.enable_clab
    # route dockerd's agent pull through mitmproxy when enabled; empty otherwise
    proxy_url   = local.mitmproxy_proxy_url
    ca_cert_pem = local.mitmproxy_ca_cert
    bucket      = aws_s3_bucket.files.id
    # waits for enterprise's api token to give grafana a netbox data source
    enable_enterprise = var.enable_enterprise
    orb_yaml = templatefile("${path.module}/orb.yaml.tpl", {
      public_subnet        = module.vpc.public_subnet_objects[0].cidr_block
      c8kv_ip              = var.enable_c8kv ? aws_instance.c8kv_instance[0].private_ip : ""
      msft_dns_dhcp_ip     = var.enable_msft_dns_dhcp ? aws_instance.msft_dns_dhcp_instance[0].private_ip : ""
      enable_c8kv          = var.enable_c8kv
      enable_clab          = var.enable_clab
      enable_msft_dns_dhcp = var.enable_msft_dns_dhcp
    })
    telemetry_yaml = templatefile("${path.module}/orb-telemetry.yaml.tpl", {
      c8kv_ip     = var.enable_c8kv ? aws_instance.c8kv_instance[0].private_ip : ""
      enable_c8kv = var.enable_c8kv
      enable_clab = var.enable_clab
    })
    telemetry_dashboard = file("${path.module}/grafana-telemetry.json")
  })
  user_data_replace_on_change = true
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.ssm_instance_profile.name

  tags = {
    Name = "orb"
  }

}

output "orb_ssm_command" {
  value = var.enable_orb ? "aws ssm start-session --target ${aws_instance.orb_instance[0].id} --document-name AWS-StartInteractiveCommand --parameters command='sudo -i'" : null
}

resource "aws_route53_record" "orb" {
  count   = var.enable_orb ? 1 : 0
  zone_id = data.aws_route53_zone.lab.zone_id
  name    = "orb-${data.external.whoami.result.username}.${var.dns_zone}"
  type    = "A"
  ttl     = 60
  records = [aws_instance.orb_instance[0].public_ip]
}

output "grafana_url" {
  value = var.enable_orb ? "http://${aws_route53_record.orb[0].fqdn}:3000" : null
}
