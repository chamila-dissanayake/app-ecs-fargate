terraform {
  backend "s3" {}
  required_version = ">=1.7.5"
  required_providers {
    aws = ">= 5.0.0"
  }
}

provider "aws" {
  region = var.region
}

data "local_file" "ecr_lifecycle_policy" {
  filename = "${path.module}/ecr_lifecycle_policy.json"
}

resource "aws_ecr_lifecycle_policy" "ecr_lifecycle" {
  for_each = toset(var.ecr_repository_names)
  repository = each.value
  policy = data.local_file.ecr_lifecycle_policy.content
}
