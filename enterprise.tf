resource "aws_security_group" "enterprise_lab" {
  count  = var.enable_enterprise ? 1 : 0
  vpc_id = module.vpc.vpc_id
}

# allow outbound by default, but not if mitmproxy is enabled
resource "aws_vpc_security_group_egress_rule" "enterprise_allow_all_out" {
  count             = var.enable_enterprise && !var.enable_mitmproxy ? 1 : 0
  security_group_id = aws_security_group.enterprise_lab[0].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# allow communication with the proxy and vpc endpoints for ssm & dns
resource "aws_vpc_security_group_egress_rule" "enterprise_allow_vpc_out" {
  count             = var.enable_enterprise && var.enable_mitmproxy ? 1 : 0
  security_group_id = aws_security_group.enterprise_lab[0].id
  cidr_ipv4         = module.vpc.vpc_cidr_block
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "enterprise_allow_https_in" {
  count             = var.enable_enterprise ? 1 : 0
  security_group_id = aws_security_group.enterprise_lab[0].id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "enterprise_allow_grpc_in" {
  count             = var.enable_enterprise ? 1 : 0
  security_group_id = aws_security_group.enterprise_lab[0].id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "enterprise_allow_30k_in" {
  count             = var.enable_enterprise ? 1 : 0
  security_group_id = aws_security_group.enterprise_lab[0].id
  cidr_ipv4         = local.my_cidr
  from_port         = 30000
  to_port           = 30000
  ip_protocol       = "tcp"
}

# backup credentials -- the console's backup settings form and the restore cli both take typed keys
# lets the enterprise vm find and export the account's wildcard certificate
resource "aws_iam_role_policy" "enterprise_tls" {
  count = var.enable_enterprise ? 1 : 0
  role  = aws_iam_role.ssm_instance_role.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action   = ["acm:ListCertificates", "acm:ExportCertificate"]
      Resource = "*"
      Effect   = "Allow"
    }]
  })
}

resource "aws_iam_user" "backup" {
  count         = var.enable_enterprise ? 1 : 0
  name          = "lab-backup-${local.stack}"
  force_destroy = true
}

resource "aws_iam_access_key" "backup" {
  count = var.enable_enterprise ? 1 : 0
  user  = aws_iam_user.backup[0].name
}

resource "aws_iam_user_policy" "backup" {
  count = var.enable_enterprise ? 1 : 0
  user  = aws_iam_user.backup[0].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:ListMultipartUploadParts",
          "s3:AbortMultipartUpload",
        ]
        Resource = ["${aws_s3_bucket.files.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads"]
        Resource = [aws_s3_bucket.files.arn]
      },
    ]
  })
}

locals {
  enterprise_hostname    = "enterprise-${local.stack}.${var.dns_zone}"
  enterprise_ui_hostname = "enterprise-ui-${local.stack}.${var.dns_zone}"
}

resource "aws_instance" "enterprise_instance" {
  count                       = var.enable_enterprise ? 1 : 0
  ami                         = data.aws_ssm_parameter.al2023_ami_x86-64.value
  instance_type               = "m7i.2xlarge"
  subnet_id                   = module.vpc.public_subnets[0]
  vpc_security_group_ids      = [aws_security_group.enterprise_lab[0].id]
  user_data_replace_on_change = true
  user_data = templatefile("${path.module}/enterprise.sh.tpl", {
    enterprise_license_id       = var.enterprise_license_id,
    enterprise_console_password = var.enterprise_console_password,
    enterprise_admin_password   = var.enterprise_admin_password,
    netbox_hostname             = local.enterprise_hostname,
    config_yaml = templatefile("${path.module}/enterprise-config.yaml.tpl", {
      enterprise_admin_password = var.enterprise_admin_password
      netbox_hostname           = local.enterprise_hostname
      ui_hostname               = local.enterprise_ui_hostname
      ca_cert_pem               = local.mitmproxy_ca_cert
      # interim workaround for the empty-lowercase-proxy-env bug
      proxy_url = local.mitmproxy_proxy_url
    })
    enterprise_wh_sh     = file("${path.module}/enterprise-wheelhouse.sh")
    clear_deviations_sh  = file("${path.module}/clear-deviations.sh")
    proxy_url            = local.mitmproxy_proxy_url
    ca_cert_pem          = local.mitmproxy_ca_cert
    bucket               = aws_s3_bucket.files.id
    enable_orb           = var.enable_orb
    enable_msft_dns_dhcp = var.enable_msft_dns_dhcp
    region               = data.aws_region.current.region
    dns_zone             = var.dns_zone
    enterprise_version   = var.enterprise_version
    access_key_id        = aws_iam_access_key.backup[0].id
    secret_access_key    = aws_iam_access_key.backup[0].secret
  })
  iam_instance_profile = aws_iam_instance_profile.ssm_instance_profile.name

  root_block_device {
    volume_size = 100
  }

  tags = {
    Name = "enterprise"
  }
}

resource "aws_route53_record" "enterprise" {
  count   = var.enable_enterprise ? 1 : 0
  zone_id = data.aws_route53_zone.lab.zone_id
  name    = local.enterprise_hostname
  type    = "A"
  ttl     = 60
  records = [aws_instance.enterprise_instance[0].public_ip]
}

resource "aws_route53_record" "enterprise_ui" {
  count   = var.enable_enterprise ? 1 : 0
  zone_id = data.aws_route53_zone.lab.zone_id
  name    = local.enterprise_ui_hostname
  type    = "A"
  ttl     = 60
  records = [aws_instance.enterprise_instance[0].public_ip]
}

output "enterprise_ssm_command" {
  value = var.enable_enterprise ? "aws ssm start-session --target ${aws_instance.enterprise_instance[0].id} --document-name AWS-StartInteractiveCommand --parameters command='sudo -i'" : null
}

output "enterprise_console_url" {
  value = var.enable_enterprise ? "https://${aws_route53_record.enterprise[0].fqdn}:30000" : null
}

output "enterprise_platform_ui_url" {
  value = var.enable_enterprise ? "https://${aws_route53_record.enterprise_ui[0].fqdn}" : null
}

output "enterprise_webui_url" {
  value = var.enable_enterprise ? "https://${aws_route53_record.enterprise[0].fqdn}" : null
}
