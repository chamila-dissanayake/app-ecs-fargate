provider "aws" {
  region  = "ca-central-1"
}

resource "aws_s3_bucket_lifecycle_configuration" "s3_lifecycle" {
  for_each = toset(var.s3-bucket-ids)
  bucket   = each.value

  dynamic "rule" {
    for_each = var.lifecycle_configuration_rules
    content {
      id      = rule.value.id
      filter {
        prefix = rule.value.filter.prefix
      }
      status  = rule.value.status
      transition {
        days          = rule.value.transition[0].days
        storage_class = rule.value.transition[0].storage_class
      }
      transition {
        days          = rule.value.transition[1].days
        storage_class = rule.value.transition[1].storage_class
      }
    }
  }
}
