variable "client_pub" {
  default = "./fieldresearch-qa-bastion.pub"
}

variable "aws_account" {
  default = ""
}

variable "role" {
  default = "bastion"
}

variable "app_environment" {
  default = ""
}

variable "tags" {
  type = map(string)
}

variable "env" {
  type = map(string)
}

variable "region" {
  default = "ca-central-1"
}

variable "subnet_id" {
  description = "The VPC subnet ID to create the instance in"
  type        = string
  default     = ""
}

variable "forward_only_sshkey" {
  type        = string
  description = "Path to the forward-only SSH private key"
  default     = ""
}

variable "bastion" {
  type    = map(string)
  default = {}
}

variable "bastion_defaults" {
  type = map(string)
  default = {
    ami_id               = ""
    ami_name_filter      = ""
    instance_arch        = "x86_64"
    instance_type        = "t3.micro"
    use_eip              = true
    root_vol_type        = "gp3"
    root_vol_size        = 8
    root_vol_del_on_term = true
  }
}

variable "dns" {
  type    = map(string)
  default = {}
}

variable "dns_defaults" {
  type = map(string)
  default = {
    bastion_prefix = ""
    zone_name      = ""
    ttl            = 120
  }
}

variable "ami_owner" {
  default = ""
}

variable "ipv4_ingress_cidrs" {
  type        = list(string)
  description = "IPv4 CIDR blocks allowed to connect to the bastion host"
  default = []
}

variable "ipv6_ingress_cidrs" {
  type        = list(string)
  description = "IPv6 CIDR blocks allowed to connect to the bastion host"
  default     = []
}

variable "tf_state_s3_bucket" {
  default = ""
}

variable "bastion_key_pair" {
  default = ""
}

variable "ebs_size" {
  type = string
  default = ""
}
