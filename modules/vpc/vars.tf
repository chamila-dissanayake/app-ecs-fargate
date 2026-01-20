variable "tags" {
  type = map(string)
}

variable "env" {
  type = map(string)
}

variable "role" {
  default = "vpc"
}

variable "vpc" {
  type        = map(string)
  description = "Map of options used to configure VPC attributes"
  default     = {}
}

# Configured public subnets on the "front" half of the vpc cidr block
variable "public_cidrs" {
  type        = list(string)
  description = "List of IPv4 CIDR blocks used for public subnets"
  default     = ["172.16.0.0/24", "172.16.1.0/24"]
}

# Configured private subnets on the "back" half of the vpc cidr block
variable "private_cidrs" {
  type        = list(string)
  description = "List of IPv4 CIDR blocks used for private subnets"
  default     = ["172.16.8.0/23", "172.16.10.0/23"]
}
