variable "env" {
  type = map(string)
}

variable "tags" {
  type = map(string)
}

variable "role" {
  default = "cloudfront-frontend"
}

variable "cf" {
  type = map(string)
}
