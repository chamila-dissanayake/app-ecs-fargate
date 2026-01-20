variable "rds_cluster_identifier" {
  default = ""
}
variable "tags" {
  type = map(string)
}

# variable "subnet_ids" { type = "list" }
variable "env" {
  type = map(string)
}

variable "rds" {
  type = map(string)
}

locals {
  defaults = {
    cluster_name                 = ""
    port                         = 3306
    db_instance_count            = 1
    rds_engine                   = "aurora-mysql"
    engine_version               = "8.0.mysql_aurora.3.08.1"
    snapshot_identifier          = ""
    instance_class               = ""
    db_master_username           = "dba_admin"
    cluster_param_group_name     = "default.aurora-mysql5.7"
    param_group_name             = "default.aurora-mysql5.7"
    backup_window                = "06:45-07:15"
    maintenance_window           = "sun:06:00-sun:06:30"
    backup_retention             = 30
    freeable_memory_threshold    = 512000000    # bytes
    freeable_memory_period       = 300          # seconds
    high_cpu_threshold           = 70           # percentage
    high_cpu_period              = 300          # seconds
    deletion_protection          = true
    apply_immediately            = true
    performance_insights_enabled = false
    storage_encryption_enabled   = true
    skip_final_snapshot          = true
    auto_minor_version_upgrade   = true
    archive_s3_bucket            = ""
  }
  rds = merge(
    local.defaults,
    var.rds
  )
}

variable "db_master_password" {
  default     = ""
}

variable "dns_name" {
  default = "fieldresearch-qa-rds"
}

variable "rds_zone_id" {
  default = ""
}

variable "route53_zone_id_front" {
  default = ""
}

variable "route53_zone_id_back" {
  default = ""
}

variable "internal_ingress_cidr" {
  default = ""
}


variable "override_remote_state" {
  default = ""
}

variable "bastion_host_name" {
  default = ""
}

# variable "cluster_size" {
#   default = "1"
# }
