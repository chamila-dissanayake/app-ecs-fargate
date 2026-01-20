provider "aws"{
  region = var.region
}

data "terraform_remote_state" "vpc" {
  backend = "s3"
  config = {
    bucket = var.tf_state_s3_bucket
    # key    = "${var.tags["t_environment"]}/vpc/terraform.tfstate"
    key    = "${var.tags.environment}/vpc/terraform.tfstate"
    region = var.region
  }
}

locals {
  bastion = merge(var.bastion_defaults, var.bastion)

  dns = merge(var.dns_defaults, var.dns)

  tags = {
    Name         = format("%s-bastion", var.tags.environment)
    service-type = "bastion"
  }
}

data "aws_ami" "bastion" {
  most_recent = true
  owners      = [var.ami_owner]
  name_regex  = var.bastion_defaults.ami_name_filter

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}

###
# Security Group
###
resource "aws_security_group" "bastion" {
  name        = local.tags.Name
  description = format("%s bastion host security group", var.tags.environment)
  vpc_id      = data.terraform_remote_state.vpc.outputs.vpc.id
  tags        = merge(var.tags, local.tags)
}

resource "aws_security_group_rule" "egress" {
  type      = "egress"
  protocol  = "-1"
  to_port   = 0
  from_port = 0

  description       = "Allow all traffic out to any destination"
  security_group_id = aws_security_group.bastion.id
  cidr_blocks       = ["0.0.0.0/0"]
  ipv6_cidr_blocks  = ["::/0"]
}

resource "aws_security_group_rule" "ssh_in" {
  count     = length(var.ipv4_ingress_cidrs) > 0 || length(var.ipv6_ingress_cidrs) > 0 ? 1 : 0
  type      = "ingress"
  protocol  = "tcp"
  to_port   = 22
  from_port = 22

  description       = "Allow SSH from select external addresses"
  security_group_id = aws_security_group.bastion.id
  cidr_blocks       = var.ipv4_ingress_cidrs
  ipv6_cidr_blocks  = var.ipv6_ingress_cidrs
}

resource "aws_key_pair" "bastion_key_pair" {
  key_name   = "${var.tags.environment}-bastion"
  public_key = file("${path.module}/${var.client_pub}")
  tags = {
    Name = "${var.tags.environment}-bastion"
  }
}

resource "aws_eip" "e" {
  count = var.bastion_defaults.use_eip ? 1 : 0
  vpc   = true
  tags  = merge(var.tags, local.tags)
}

resource "aws_eip_association" "e" {
  count = var.bastion_defaults.use_eip ? 1 : 0
  allocation_id = aws_eip.e[count.index].id
  instance_id   = aws_instance.bastion.id
}

###
# Instance Profile
###
resource "aws_iam_instance_profile" "bastion" {
  name = local.tags.Name
  role = aws_iam_role.r.name
}

resource "aws_iam_role" "r" {
  name = local.tags.Name
  tags = merge(var.tags, local.tags)

  assume_role_policy = data.aws_iam_policy_document.p.json
}

data "aws_iam_policy_document" "p" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      identifiers = ["ec2.amazonaws.com"]
      type        = "Service"
    }
  }
}

resource "aws_iam_role_policy_attachment" "ssm" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  role       = aws_iam_role.r.name
}

###
# Route53
###
# data "aws_route53_zone" "z" {
#   count        = length(local.dns["zone_name"]) > 0 ? 1 : 0
#   name         = local.dns["zone_name"]
#   private_zone = false
# }
#
# resource "aws_route53_record" "bastion_ipv4" {
#   count   = length(data.aws_route53_zone.z)
#   name    = "${local.dns["bastion_prefix"] != "" ? local.dns["bastion_prefix"] : local.tags.Name}.${data.aws_route53_zone.z[count.index].name}"
#   type    = "A"
#   ttl     = local.dns["ttl"]
#   zone_id = data.aws_route53_zone.z[count.index].zone_id
#   records = [length(aws_eip.e) > 0 ? join("", aws_eip.e[*].public_ip) : aws_instance.bastion.public_ip]
# }

// values for the count attribute must be fully resolved during plan-time, which means it can't rely on values
// from the subnet data source or bastion ec2 instance available after they are created.  To keep the logic somewhat
// simple, we'll create an IPv6 Route53 record if a zone was provided and we enabled IPv6 access via the security group
# resource "aws_route53_record" "bastion_ipv6" {
#   count   = length(var.ipv6_ingress_cidrs) > 0 && length(data.aws_route53_zone.z) > 0 ? length(data.aws_route53_zone.z) : 0
#   name    = aws_route53_record.bastion_ipv4[count.index].name
#   type    = "AAAA"
#   ttl     = aws_route53_record.bastion_ipv4[count.index].ttl
#   zone_id = data.aws_route53_zone.z[count.index].zone_id
#   records = aws_instance.bastion.ipv6_addresses
# }

/*
resource "aws_ebs_volume" "bastion_sec_volume" {
  availability_zone = var.env.region
  encrypted         = true
  size              = var.ebs_size
  iops              = 3000
  throughput        = 125
  type              = "gp3"

  tags  = merge(var.tags, local.tags)
}*/

resource "aws_instance" "bastion" {
  ami           = length(local.bastion.ami_id) > 0 ? local.bastion.ami_id : data.aws_ami.bastion.image_id
  key_name      = var.bastion_key_pair
  instance_type = local.bastion.instance_type
  #  subnet_id     = data.aws_subnet.s.id
  subnet_id = data.terraform_remote_state.vpc.outputs.public_subnets.id[1]
  tags      = merge(var.tags, local.tags, map("public-ip-exception", "bastion"), map("Patch Group", "bastion"))

  vpc_security_group_ids      = [aws_security_group.bastion.id]
  associate_public_ip_address = true
  #  iam_instance_profile        = "PCS-SSMInstanceRoleProfile"
  iam_instance_profile = "PCMSSMCore"
  user_data_base64     = data.template_cloudinit_config.cloud_config.rendered

  root_block_device {
    volume_type           = local.bastion["root_vol_type"]
    volume_size           = local.bastion["root_vol_size"]
    encrypted             = true
    delete_on_termination = local.bastion["root_vol_del_on_term"]
  }
}

/*
resource "ews_volume_attachment" "bastion_ebs" {
  device_name = "/dev/sdh"
  volume_id   = aws_ebs_volume.bastion_sec_volume.id
  instance_id = aws_instance.bastion.id
}*/

###
# User Data
###
data "template_cloudinit_config" "cloud_config" {
  gzip          = true
  base64_encode = true

  part {
    content_type = "text/cloud-config"
    content      = file("${path.module}/user-data/common.cloud_init")
  }

  part {
    content_type = "text/x-shellscript"
    # content      = file("${path.module}/user-data/bootstrap.sh") # use this when no varioables need to be sent to bootstarp
    content = templatefile("${path.module}/user-data/bootstrap.sh", { role = "var.role", environment = var.tags.environment })
    # above command sends variables to bootstrap
  }

  # Render this as a distinct cloud-config part so we can account for
  # cases where a forward-only ssh key isn't configured
  part {
    content_type = "text/cloud-config"
    content      = join("", data.template_file.ssh_key[*].rendered)
  }
}

data "template_file" "ssh_key" {
  count    = length(data.tls_public_key.ssh)
  template = file("${path.module}/user-data/ssh_fwd_key.tmpl")

  vars = {
    forward_only_sshkey = data.tls_public_key.ssh[count.index].public_key_openssh
  }
}

data "tls_public_key" "ssh" {
  count           = length(var.forward_only_sshkey) > 0 ? 1 : 0
  private_key_pem = file(pathexpand(var.forward_only_sshkey))
}
