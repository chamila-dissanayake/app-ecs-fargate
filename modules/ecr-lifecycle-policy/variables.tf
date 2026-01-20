variable "region" {
  type    = string
  default = "ca-central-1"
}

variable "ecr_repository_names" {
  type = list(string)
  default = []
}