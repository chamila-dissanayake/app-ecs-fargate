variable "s3-bucket-ids" {
  type = list(string)
  default = []
}


variable "lifecycle_configuration_rules" {
  type = list(object({
    id      = string
    filter = object({
      prefix = string
    })
    status  = string
    transition = list(object({
      days          = number
      storage_class = string
    }))
  }))
  default = [
    {
      id      = "s3-lifecycle-policy"
        filter = {
            prefix = "logs/"
        }
      status  = "Enabled"
      transition = [
        {
          days          = 30
          storage_class = "STANDARD_IA"
        },
        {
          days          = 60
          storage_class = "GLACIER_IR"
        }
      ]
    }
  ]
}
