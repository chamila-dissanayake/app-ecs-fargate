provider "aws" {
  region = var.env.region
}

resource "aws_kms_key" "execmd" {
  description             = "KMS key for execute command var.tags.environment "
  key_usage               = "ENCRYPT_DECRYPT"
  deletion_window_in_days = local.ecs.kms_key_deletion_window_in_days
  is_enabled              = "true"
  enable_key_rotation     = local.ecs.kms_key_enable_key_rotation

  tags = var.tags
}

//cloudwatch log group
resource "aws_cloudwatch_log_group" "execmd_log" {
  name = "/${var.tags.environment}/execmd-logs"
  retention_in_days = local.ecs.retention_in_days
  #kms_key_id = aws_kms_key.execmd.arn

  lifecycle {
    prevent_destroy = false
  }

  depends_on = [aws_kms_key.execmd]
}

// ECS Cluster -  one for the application
resource "aws_ecs_cluster" "ecs_cluster" {
  name = var.tags.environment


  setting {
    name  = "containerInsights"
    value = var.container_insights
  }

  configuration {
    execute_command_configuration {
      kms_key_id = aws_kms_key.execmd.arn
      logging    = "OVERRIDE"

      log_configuration {
        cloud_watch_encryption_enabled = false
        cloud_watch_log_group_name     = aws_cloudwatch_log_group.execmd_log.name
        }
      }
    }

  tags = var.tags
}

resource "aws_ecs_cluster_capacity_providers" "ecs_cluster_capacity" {
  cluster_name = aws_ecs_cluster.ecs_cluster.name

  capacity_providers = ["${local.ecs.capacity_provider}"]

  default_capacity_provider_strategy {
    base              = local.ecs.base
    weight            = local.ecs.weight
    capacity_provider = "${local.ecs.capacity_provider}"
  }
}

