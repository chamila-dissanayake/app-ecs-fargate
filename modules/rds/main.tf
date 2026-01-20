provider "aws" {
  region = var.env.region
}

data "aws_kms_key" "kms" {
  key_id = "alias/${var.tags.environment}"
}

locals {
  override_remote_state = var.override_remote_state != "" ? var.override_remote_state : var.tags.environment
  bastion_host_name     = var.bastion_host_name != "" ? var.bastion_host_name : var.tags.environment
  role                  = "rds"
  identifier_short      = format("%s-${local.role}", var.tags.environment)
}

data "terraform_remote_state" "vpc" {
  backend = "s3"
  config = {
    bucket = var.env.tf_state_s3_bucket
    key    = "${local.override_remote_state}/vpc/terraform.tfstate"
    region = var.env.region
  }
}


data "aws_subnet" "s" {
  id = data.terraform_remote_state.vpc.outputs.public_subnets.id[0]
}


# Create new staging DB
resource "aws_rds_cluster_instance" "aurora" {
  count                        = local.rds.db_instance_count
  identifier                   = "${local.rds.rds_cluster_identifier}-${count.index}"
  apply_immediately            = local.rds.apply_immediately
  engine                       = local.rds.rds_engine
  engine_version               = local.rds.engine_version
  db_subnet_group_name         = aws_db_subnet_group.db.name
  db_parameter_group_name      = local.rds.param_group_name
  publicly_accessible          = "false"
  instance_class               = local.rds.instance_class
  cluster_identifier           = aws_rds_cluster.aurora.id
  performance_insights_enabled = var.env.environment-type == "prod" ? true : false
  copy_tags_to_snapshot        = "true"
  ca_cert_identifier           = "rds-ca-rsa2048-g1"
  auto_minor_version_upgrade   = local.rds.auto_minor_version_upgrade

  tags = merge(var.tags, tomap({ "Name" = format("%s-instance-${count.index}", local.identifier_short) }))
}


resource "aws_rds_cluster" "aurora" {
  cluster_identifier              = local.rds.rds_cluster_identifier
  engine                          = local.rds.rds_engine
  engine_version                  = local.rds.engine_version
  db_subnet_group_name            = aws_db_subnet_group.db.name
  apply_immediately               = var.env.environment-type == "prod" ? false : true
  vpc_security_group_ids          = [aws_security_group.db.id]
  snapshot_identifier             = local.rds.snapshot_identifier
  skip_final_snapshot             = local.rds.skip_final_snapshot
  master_username                 = local.rds.db_master_username
  db_cluster_parameter_group_name = local.rds.cluster_param_group_name
  backup_retention_period         = local.rds.backup_retention
  preferred_maintenance_window    = local.rds.maintenance_window
  preferred_backup_window         = local.rds.backup_window
  deletion_protection             = local.rds.deletion_protection
  kms_key_id                      = data.aws_kms_key.kms.arn
  copy_tags_to_snapshot           = "true"
  iam_roles                       = local.rds.archive_s3_bucket != "" ? ["arn:aws:iam::${var.env.account_id}:role/${var.tags.environment}-rds-role"] : []

  lifecycle {
    ignore_changes = [snapshot_identifier]
  }

  tags = merge(
    var.tags,
    tomap({ "Name" = format("%s-cluster", local.identifier_short) }),
    var.tags.t_environment == "PRD" ? tomap({ t_awsbackup_default = "true" }) : var.tags
  )
}

resource "aws_db_subnet_group" "db" {
  name_prefix = "${var.tags.Name}-subnets-"
  description = "Subnet Group for Aurora cluster ${local.rds.cluster_name} "
  subnet_ids  = [data.terraform_remote_state.vpc.outputs.private_subnets.id[0], data.terraform_remote_state.vpc.outputs.private_subnets.id[1]]

  tags = merge(var.tags, tomap({ "Name" = format("%s-subnet-group", local.identifier_short) }))
}

### Security Group ###
resource "aws_security_group" "db" {
  name        = "${var.tags.Name}-db"
  description = "Security Group for Aurora cluster ${local.rds.cluster_name}"
  vpc_id      = data.aws_subnet.s.vpc_id

  tags = merge(var.tags, tomap({ "Name" = format("%s-security-group", local.identifier_short) }))
}

resource "aws_security_group_rule" "egress" {
  type      = "egress"
  from_port = local.rds.port
  to_port   = local.rds.port
  protocol  = "tcp"
  self      = true

  security_group_id = aws_security_group.db.id
}

data "aws_prefix_list" "s3" {
  name = "com.amazonaws.${var.env.region}.s3"
}

resource "aws_security_group_rule" "s3_egress" {
  type            = "egress"
  from_port       = 443
  to_port         = 443
  protocol        = "tcp"
  prefix_list_ids = [data.aws_prefix_list.s3.id]

  security_group_id = aws_security_group.db.id
}

data "aws_security_group" "lookup_bastion_id" {
  name = "${local.bastion_host_name}-bastion"
}

resource "aws_security_group_rule" "allow_bastion" {
  description = "allow bastion host connection"
  type        = "ingress"
  from_port   = local.rds.port
  to_port     = local.rds.port
  protocol    = "tcp"

  security_group_id        = aws_security_group.db.id
  source_security_group_id = data.aws_security_group.lookup_bastion_id.id

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "allow_internal_ingress_cidr" {
  type              = "ingress"
  protocol          = "tcp"
  from_port         = local.rds.port
  to_port           = local.rds.port
  cidr_blocks       = var.internal_ingress_cidr // any list of internal ingress rules that needs to be applied
  security_group_id = aws_security_group.db.id
}

resource "aws_security_group_rule" "ingress" {
  type      = "ingress"
  from_port = local.rds.port
  to_port   = local.rds.port
  protocol  = "tcp"
  self      = true

  security_group_id = aws_security_group.db.id


  lifecycle {
    create_before_destroy = true
  }
}


resource "aws_route53_record" "fieldresearch-r53-readonly" {
  zone_id         = var.rds_zone_id
  name            = "${var.tags.environment}-readonly"
  type            = "CNAME"
  ttl             = "300"
  allow_overwrite = "true"
  records         = [aws_rds_cluster.aurora.reader_endpoint]
}

resource "aws_route53_record" "fieldresearch-r53-readwrite" {
  zone_id         = var.rds_zone_id
  name            = "${var.tags.environment}-writer"
  type            = "CNAME"
  ttl             = "300"
  allow_overwrite = "true"
  records         = [aws_rds_cluster.aurora.endpoint]
}

data "aws_sns_topic" "sns_topic" {
  name = "${var.tags.environment}-notifications"
}

resource "aws_cloudwatch_metric_alarm" "high_cpu_alarm" {
  count               = local.rds.db_instance_count
  alarm_name          = "${local.rds.rds_cluster_identifier}-${count.index}-high-cpu"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "CPUUtilization"
  namespace           = "AWS/RDS"
  period              = local.rds.high_cpu_period
  statistic           = "Average"
  threshold           = local.rds.high_cpu_threshold
  treat_missing_data  = "missing"
  alarm_description   = "Average CPU utilization of the RDS instance ${local.rds.rds_cluster_identifier}-${count.index} is more than ${local.rds.high_cpu_threshold}% during last ${local.rds.high_cpu_period / 60} minutes. performance may suffer!!!"
  alarm_actions       = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn] : []
  ok_actions          = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn] : []
  dimensions = {
    DBInstanceIdentifier = "${local.rds.rds_cluster_identifier}-${count.index}"
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-${count.index}-high-cpu", local.rds.rds_cluster_identifier) }))
}

resource "aws_cloudwatch_metric_alarm" "freeable_memory_too_low" {
  count               = local.rds.db_instance_count
  alarm_name          = "${local.rds.rds_cluster_identifier}-${count.index}-low-freeable-memory"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "FreeableMemory"
  namespace           = "AWS/RDS"
  period              = local.rds.freeable_memory_period
  statistic           = "Average"
  threshold           = local.rds.freeable_memory_threshold
  treat_missing_data  = "missing"
  alarm_description   = "Average database freeable memory of RDS instance ${local.rds.rds_cluster_identifier}-${count.index} is less than ${local.rds.freeable_memory_threshold / (1024 * 1024 * 1024)} GB in last ${local.rds.freeable_memory_period / 60} minutes. performance may suffer!!!"
  alarm_actions       = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn] : []
  ok_actions          = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn] : []

  dimensions = {
    DBInstanceIdentifier = "${local.rds.rds_cluster_identifier}-${count.index}"
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-${count.index}-low-freeable-memory", local.rds.rds_cluster_identifier) }))
}


#================ Data archive components =================

# RDS Policy
resource "aws_iam_role" "rds" {
  count = local.rds.archive_s3_bucket != "" ? 1 : 0
  name  = "${local.identifier_short}-role"
  assume_role_policy = jsonencode(
    {
      Version = "2012-10-17"
      Statement = [
        {
          Effect = "Allow"
          Action = "sts:AssumeRole"
          Principal = {
            Service = "rds.amazonaws.com"
          }
        }
      ]
    }
  )
}


data "template_file" "rds_s3_policy" {
  count    = local.rds.archive_s3_bucket != "" ? 1 : 0
  template = file("${path.module}/policies/rds_s3.json")
  vars = {
    s3_bucket = local.rds.archive_s3_bucket
  }
}

resource "aws_iam_policy" "rds_to_access_s3" {
  count       = local.rds.archive_s3_bucket != "" ? 1 : 0
  name        = "${var.tags.environment}-rds-s3-access"
  description = "Policy to allow RDS to access S3 bucket"
  path        = "/"
  policy      = data.template_file.rds_s3_policy.*.rendered[0]
}


resource "aws_iam_policy_attachment" "attach_rds_to_access_s3" {
  count      = local.rds.archive_s3_bucket != "" ? 1 : 0
  name       = "${var.tags.environment}-s3-access-attachment"
  roles      = [aws_iam_role.rds.*.name[0]]
  policy_arn = aws_iam_policy.rds_to_access_s3[count.index].arn
}

# S3 bucket policy
data "aws_s3_bucket" "archive_bucket" {
  count  = local.rds.archive_s3_bucket != "" ? 1 : 0
  bucket = local.rds.archive_s3_bucket
}

resource "aws_s3_bucket_policy" "s3_bucket_policy" {
  count  = local.rds.archive_s3_bucket != "" ? 1 : 0
  bucket = data.aws_s3_bucket.archive_bucket[count.index].id
  policy = data.aws_iam_policy_document.s3_bucket_policy_doc[count.index].json
}

data "aws_iam_policy_document" "s3_bucket_policy_doc" {
  count = local.rds.archive_s3_bucket != "" ? 1 : 0
  statement {
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.rds[count.index].arn]
    }

    sid = "AllowRDSToAccessS3"

    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:AbortMultipartUpload",
      "s3:ListBucket",
      "s3:DeleteObject",
      "s3:GetObjectVersion",
      "s3:ListMultipartUploadParts"
    ]

    resources = [
      "arn:aws:s3:::${local.rds.archive_s3_bucket}",
      "arn:aws:s3:::${local.rds.archive_s3_bucket}/*"
    ]
  }
}
