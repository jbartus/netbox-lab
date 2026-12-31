resource "aws_security_group" "keycloak" {
  count  = var.enable_saml ? 1 : 0
  vpc_id = module.vpc.vpc_id
}

resource "aws_vpc_security_group_egress_rule" "keycloak_allow_all_out" {
  count             = var.enable_saml ? 1 : 0
  security_group_id = aws_security_group.keycloak[0].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "keycloak_allow_https_in" {
  count             = var.enable_saml ? 1 : 0
  security_group_id = aws_security_group.keycloak[0].id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_instance" "keycloak_instance" {
  count                       = var.enable_saml ? 1 : 0
  ami                         = data.aws_ssm_parameter.al2023_ami_arm64.value
  instance_type               = "m8g.large"
  subnet_id                   = module.vpc.public_subnets[0]
  vpc_security_group_ids      = [aws_security_group.keycloak[0].id]
  user_data_replace_on_change = true
  user_data                   = file("${path.module}/keycloak.sh")
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.ssm_instance_profile.name

  tags = {
    Name = "keycloak"
  }
}

output "keycloak_ssm_command" {
  value = var.enable_saml ? "aws ssm start-session --target ${aws_instance.keycloak_instance[0].id} --document-name AWS-StartInteractiveCommand --parameters command='sudo -i'" : null
}

resource "aws_route53_record" "keycloak" {
  count   = var.enable_saml ? 1 : 0
  zone_id = data.aws_route53_zone.lab.zone_id
  name    = "keycloak-${data.external.whoami.result.username}.${var.dns_zone}"
  type    = "A"
  ttl     = 60
  records = [aws_instance.keycloak_instance[0].public_ip]
}

output "keycloak_url" {
  value = var.enable_saml ? "https://${aws_route53_record.keycloak[0].fqdn}/admin" : null
}
