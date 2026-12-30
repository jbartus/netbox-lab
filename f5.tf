resource "aws_security_group" "f5" {
  count  = var.enable_f5 ? 1 : 0
  vpc_id = module.vpc.vpc_id
}

resource "aws_vpc_security_group_egress_rule" "f5_allow_all_out" {
  count             = var.enable_f5 ? 1 : 0
  security_group_id = aws_security_group.f5[0].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "f5_allow_in" {
  for_each          = var.enable_f5 ? { ssh = ["tcp", 22], https = ["tcp", 8443], snmp = ["udp", 161] } : {}
  security_group_id = aws_security_group.f5[0].id
  cidr_ipv4         = module.vpc.vpc_cidr_block
  from_port         = each.value[1]
  to_port           = each.value[1]
  ip_protocol       = each.value[0]
}

resource "aws_vpc_security_group_ingress_rule" "f5_allow_gui_in" {
  count             = var.enable_f5 ? 1 : 0
  security_group_id = aws_security_group.f5[0].id
  cidr_ipv4         = local.my_cidr
  from_port         = 8443
  to_port           = 8443
  ip_protocol       = "tcp"
}

data "aws_ami" "f5" {
  count       = var.enable_f5 ? 1 : 0
  owners      = ["aws-marketplace"]
  most_recent = true
  filter {
    name   = "name"
    values = ["F5 BIGIP-17.5*PAYG-Good 25Mbps*"]
  }
}

resource "aws_instance" "f5_instance" {
  count                       = var.enable_f5 ? 1 : 0
  ami                         = data.aws_ami.f5[0].id
  instance_type               = "m5.xlarge"
  subnet_id                   = module.vpc.public_subnets[0]
  vpc_security_group_ids      = [aws_security_group.f5[0].id]
  associate_public_ip_address = true
  user_data_replace_on_change = true
  user_data                   = <<-EOF
    #cloud-config
    chpasswd:
      list: |
        admin:hardcode
      expire: False
    write_files:
      - path: /config/custom-config.sh
        permissions: "0755"
        content: |
          #!/bin/bash
          source /usr/lib/bigstart/bigip-ready-functions
          wait_bigip_ready
          tmsh modify sys snmp allowed-addresses add { ${module.vpc.vpc_cidr_block} }
          tmsh save sys config
    runcmd:
      - /config/custom-config.sh &
  EOF

  tags = {
    Name = "f5"
  }
}

resource "aws_route53_record" "f5" {
  count   = var.enable_f5 ? 1 : 0
  zone_id = data.aws_route53_zone.lab.zone_id
  name    = "f5-${data.external.whoami.result.username}.${var.dns_zone}"
  type    = "A"
  ttl     = 60
  records = [aws_instance.f5_instance[0].public_ip]
}

output "f5_url" {
  value = var.enable_f5 ? "https://${aws_route53_record.f5[0].fqdn}:8443" : null
}
