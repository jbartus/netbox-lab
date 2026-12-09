resource "aws_security_group" "ad-ldap" {
  count  = var.enable_ldap ? 1 : 0
  vpc_id = module.vpc.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "ad-ldap_allow_ldap_in" {
  count             = var.enable_ldap ? 1 : 0
  security_group_id = aws_security_group.ad-ldap[0].id
  cidr_ipv4         = module.vpc.vpc_cidr_block
  from_port         = 389
  to_port           = 389
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "ad-ldap_allow_all_out" {
  count             = var.enable_ldap ? 1 : 0
  security_group_id = aws_security_group.ad-ldap[0].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_instance" "ad-ldap_instance" {
  count                       = var.enable_ldap ? 1 : 0
  ami                         = data.aws_ssm_parameter.windows_server_2022_ami_x86_64.value
  instance_type               = "m7i.xlarge"
  subnet_id                   = module.vpc.public_subnets[0]
  vpc_security_group_ids      = [aws_security_group.ad-ldap[0].id]
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.ssm_instance_profile.name
  user_data_replace_on_change = true
  user_data                   = file("${path.module}/ad-ldap.ps1")

  tags = {
    Name = "ad-ldap"
  }
}

output "ad-ldap_url" {
  value = var.enable_ldap ? "ldap://${aws_instance.ad-ldap_instance[0].private_ip}:389" : null
}
