provider "aws" {
  region = var.env.region
}

provider "aws" {
  alias  = "virginia"
  region = "us-east-1"
}


data "aws_iam_policy" "drt_policy" {
  name = var.drt_policy
}

# Create SRT IAM role
resource "aws_iam_role" "drt_role" {
  name = "${var.tags["Name"]}-shield-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "drt.shield.amazonaws.com"
        }
      },
    ]
  })

  #tags = var.tags
  tags = merge(var.tags, { Name = "${var.tags.Name}-${var.role}-iam-role" })
}

#Attach policy for SRT access
resource "aws_iam_role_policy_attachment" "srt" {
  role       = aws_iam_role.drt_role.name
  policy_arn = data.aws_iam_policy.drt_policy.arn
}

# Associate drt role to shield 
resource "null_resource" "associate_drt_role" {
  triggers = {
    drt_role_arn = aws_iam_role.drt_role.arn
  }

  provisioner "local-exec" {
    command = "aws shield associate-drt-role --role-arn ${aws_iam_role.drt_role.arn}"
  }
}

resource "aws_shield_protection_group" "group_eip" {
  protection_group_id = "${var.tags.Name}-${var.role}-eip-grp"
  aggregation         = "SUM"
  pattern             = "BY_RESOURCE_TYPE"
  resource_type       = "ELASTIC_IP_ALLOCATION"

  tags = merge(var.tags, { Name = "${var.tags.Name}-${var.role}-eip-grp" })
}

resource "aws_shield_protection_group" "group_alb" {
  protection_group_id = "${var.tags.Name}-${var.role}-alb-grp"
  aggregation         = "MEAN"
  pattern             = "BY_RESOURCE_TYPE"
  resource_type       = "APPLICATION_LOAD_BALANCER"

  tags = merge(var.tags, { Name = "${var.tags.Name}-${var.role}-alb-grp" })
}

resource "aws_shield_protection_group" "group_r53" {
  protection_group_id = "${var.tags.Name}-${var.role}-r53-grp"
  aggregation         = "SUM"
  pattern             = "BY_RESOURCE_TYPE"
  resource_type       = "ROUTE_53_HOSTED_ZONE"

  tags = merge(var.tags, { Name = "${var.tags.Name}-${var.role}-r53-grp" })
}

resource "aws_shield_protection_group" "group_cfd" {
  protection_group_id = "${var.tags.Name}-${var.role}-cfd-grp"
  aggregation         = "MAX"
  pattern             = "BY_RESOURCE_TYPE"
  resource_type       = "CLOUDFRONT_DISTRIBUTION"

  tags = merge(var.tags, { Name = "${var.tags.Name}-${var.role}-cfd-grp" })
}

//GLOBAL waf for CloudFront
resource "aws_wafv2_web_acl" "waf_wacl_Global" {
  provider    = aws.virginia
  name        = "${var.tags.Name}-acl-global"
  description = "WAFv2 CloudFront ACL for ${var.tags.Name} front-office UI"
  tags        = merge(var.tags, { Name = "${var.tags.Name}-waf-acl-global" })
  scope       = "CLOUDFRONT"

  default_action {
    dynamic "allow" {
      for_each = var.default_action == "allow" ? [1] : []
      content {}
    }

    dynamic "block" {
      for_each = var.default_action == "block" ? [1] : []
      content {}
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    sampled_requests_enabled   = true
    metric_name                = "${var.tags.Name}-waf-acl-global"
  }

  dynamic "rule" {
    for_each = var.managed_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        managed_rule_group_statement {
          name        = rule.value.name
          vendor_name = "AWS"

          dynamic "rule_action_override" {
            for_each = rule.value.excluded_rules
            content {
              name = rule_action_override.value
              action_to_use {
                count {}
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }

    }
  }

  dynamic "rule" {
    for_each = var.group_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        rule_group_reference_statement {
          arn = rule.value.arn_cf

          dynamic "excluded_rule" {
            for_each = rule.value.excluded_rules
            content {
              name = excluded_rule.value
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }
    }
  }

  rule {
    name     = "DDoS-rule"
    priority = 1
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.ip-limit
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      sampled_requests_enabled   = true
      metric_name                = "${var.tags.Name}-ddos-rule"
    }
  }

  lifecycle {
    ignore_changes = [tags]
  }

}

//Regional waf for ALBs
resource "aws_wafv2_web_acl" "waf_wacl_regional" {
  name        = "${var.tags.Name}-acl-regional"
  description = "WAFv2 Regional ACL for ${var.tags.Name} front-office back end"
  tags        = merge(var.tags, { Name = "${var.tags.Name}-waf-acl-regional" })
  scope       = "REGIONAL"

  default_action {
    dynamic "allow" {
      for_each = var.default_action == "allow" ? [1] : []
      content {}
    }

    dynamic "block" {
      for_each = var.default_action == "block" ? [1] : []
      content {}
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
    sampled_requests_enabled   = true
    metric_name                = "${var.tags.Name}-waf-acl-regional"
  }

  dynamic "rule" {
    for_each = var.managed_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        managed_rule_group_statement {
          name        = rule.value.name
          vendor_name = "AWS"

          dynamic "rule_action_override" {
            for_each = rule.value.excluded_rules
            content {
              name = rule_action_override.value
              action_to_use {
                count {}
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }

    }
  }

  dynamic "rule" {
    for_each = var.group_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        rule_group_reference_statement {
          arn = rule.value.arn_regional

          dynamic "excluded_rule" {
            for_each = rule.value.excluded_rules
            content {
              name = excluded_rule.value
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }
    }
  }

  rule {
    name     = "DDoS-rule"
    priority = 1
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.ip-limit
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
      sampled_requests_enabled   = true
      metric_name                = "${var.tags.Name}-DDoS-rule"
    }
  }

  lifecycle {
    ignore_changes = [tags]
  }
}

#----------- WAF ACLs for the back-office to restrict only for Pearson internal users --------------
resource "aws_wafv2_ip_set" "ingress_cidrs_global" {
  name               = "${var.tags.environment}-${var.role}-ingress-ip-set-global"
  description        = "IP CIDR blocks in ingress list"
  scope              = "CLOUDFRONT"
  provider           = aws.virginia
  ip_address_version = "IPV4"
  addresses          = concat(var.internal_ingress_cidr, var.route53_healthcheck_cidrs)

  tags = merge(var.tags, { "Name" = format("${var.tags.Name}-${var.role}-ingress-ip-set-global") })
}

resource "aws_wafv2_web_acl" "back_office_global" {
  provider    = aws.virginia
  name        = "${var.tags.Name}-back-office-acl-global"
  description = "WAFv2 CloudFront ACL for ${var.tags.Name} back-office front-end"
  tags        = merge(var.tags, { Name = "${var.tags.Name}-back-office-waf-acl-global" })
  scope       = "CLOUDFRONT"

  default_action {
    dynamic "allow" {
      for_each = var.default_action_back_office == "allow" ? [1] : []
      content {}
    }

    dynamic "block" {
      for_each = var.default_action_back_office == "block" ? [1] : []
      content {}
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
    sampled_requests_enabled   = true
    metric_name                = "${var.tags.Name}-back-office-waf-acl-global"
  }

  dynamic "rule" {
    for_each = var.managed_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        managed_rule_group_statement {
          name        = rule.value.name
          vendor_name = "AWS"

          dynamic "rule_action_override" {
            for_each = rule.value.excluded_rules
            content {
              name = rule_action_override.value
              action_to_use {
                count {}
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }
    }
  }

  dynamic "rule" {
    for_each = var.group_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        rule_group_reference_statement {
          arn = rule.value.arn_cf

          dynamic "excluded_rule" {
            for_each = rule.value.excluded_rules
            content {
              name = excluded_rule.value
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }
    }
  }

  rule {
    name     = "DDoS-rule"
    priority = 1
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.ip-limit
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
      sampled_requests_enabled   = true
      metric_name                = "${var.tags.Name}-ddos-rule-back-office"
    }
  }

  rule {
    name      = "white-listed-cidrs"
    priority  = 0
    action {
      allow {}
    }

    statement {
      ip_set_reference_statement {
        arn = aws_wafv2_ip_set.ingress_cidrs_global.arn
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
      metric_name                = "${var.tags.environment}-back-office-ui-allowed-cloudfront"
      sampled_requests_enabled   = true
    }
  }

  lifecycle {
    ignore_changes = [tags]
  }
}

#----------- Regional WAF ACL for the back-office to restrict only for Pearson internal users --------------

resource "aws_wafv2_ip_set" "ingress_cidrs_regional" {
  name               = "${var.tags.environment}-${var.role}-ingress-ip-set-regional"
  description        = "IP CIDR blocks in ingress list"
  scope              = "REGIONAL"
  ip_address_version = "IPV4"
  addresses          = concat(var.internal_ingress_cidr, var.route53_healthcheck_cidrs)

  tags = merge(var.tags, { "Name" = format("${var.tags.Name}-${var.role}-ingress-ip-set-regional") })
}

resource "aws_wafv2_web_acl" "back_office_regional" {
  name        = "${var.tags.Name}-back-office-acl-regional"
  description = "WAFv2 Regional ACL for ${var.tags.Name} back-end"
  tags        = merge(var.tags, { Name = "${var.tags.Name}-back-end-waf-acl-regional" })
  scope       = "REGIONAL"

  default_action {
    dynamic "allow" {
      for_each = var.default_action_back_office == "allow" ? [1] : []
      content {}
    }

    dynamic "block" {
      for_each = var.default_action_back_office == "block" ? [1] : []
      content {}
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
    sampled_requests_enabled   = true
    metric_name                = "${var.tags.Name}-back-office-waf-acl-regional"
  }

  dynamic "rule" {
    for_each = var.managed_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        managed_rule_group_statement {
          name        = rule.value.name
          vendor_name = "AWS"

          dynamic "rule_action_override" {
            for_each = rule.value.excluded_rules
            content {
              name = rule_action_override.value
              action_to_use {
                count {}
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }

    }
  }

  dynamic "rule" {
    for_each = var.group_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        dynamic "none" {
          for_each = rule.value.override_action == "none" ? [1] : []
          content {}
        }

        dynamic "count" {
          for_each = rule.value.override_action == "count" ? [1] : []
          content {}
        }
      }

      statement {
        rule_group_reference_statement {
          arn = rule.value.arn_regional

          dynamic "excluded_rule" {
            for_each = rule.value.excluded_rules
            content {
              name = excluded_rule.value
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
        sampled_requests_enabled   = true
        metric_name                = rule.value.name
      }
    }
  }

  rule {
    name     = "DDoS-rule"
    priority = 1
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.ip-limit
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
      sampled_requests_enabled   = true
      metric_name                = "${var.tags.Name}-ddos-rule-back-office"
    }
  }

  rule {
    name      = "white-listed-cidrs"
    priority  = 0
    action {
      allow {}
    }

    statement {
      ip_set_reference_statement {
        arn = aws_wafv2_ip_set.ingress_cidrs_regional.arn

        ip_set_forwarded_ip_config {
          fallback_behavior = "MATCH"
          header_name       = "X-Forwarded-For"
          position          = "FIRST"
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = var.tags.t_environment == "PRD" ? true : false
      metric_name                = "${var.tags.environment}-back-office-be-allowed-${var.env.region}"
      sampled_requests_enabled   = true
    }
  }

  lifecycle {
    ignore_changes = [tags]
  }
}

#----------------- Logging for WAF ACLs -----------------

# Front-Office Global
resource "aws_cloudwatch_log_group" "front_office_cf_waf_log" {
  provider          = aws.virginia
  name              = "aws-waf-logs-${var.tags.Name}/front-office-acl-global"
  retention_in_days = var.env.environment-type == "prod" ? 30 : 14
}

resource "aws_wafv2_web_acl_logging_configuration" "front_office_cf_waf_log_config" {
  provider                = aws.virginia
  log_destination_configs = [ aws_cloudwatch_log_group.front_office_cf_waf_log.arn ]
  resource_arn            = aws_wafv2_web_acl.waf_wacl_Global.arn
}

# Front-Office Regional
resource "aws_cloudwatch_log_group" "front_office_alb_waf_log" {
  name              = "aws-waf-logs-${var.tags.Name}/front-office-acl-regional"
  retention_in_days = var.env.environment-type == "prod" ? 30 : 14
}

resource "aws_wafv2_web_acl_logging_configuration" "front_office_alb_waf_log_config" {
  log_destination_configs = [ "${aws_cloudwatch_log_group.front_office_alb_waf_log.arn}" ]
  resource_arn            = aws_wafv2_web_acl.waf_wacl_regional.arn
}

# Back-Office Global
resource "aws_cloudwatch_log_group" "back_office_cf_waf_log" {
  provider          = aws.virginia
  name              = "aws-waf-logs-${var.tags.Name}/back-office-acl-global"
  retention_in_days = var.env.environment-type == "prod" ? 30 : 14
}

resource "aws_wafv2_web_acl_logging_configuration" "back_office_cf_waf_log_config" {
  provider                = aws.virginia
  #log_destination_configs = [ "${aws_cloudwatch_log_group.back_office_cf_waf_log.arn}" ]
  log_destination_configs = [ aws_cloudwatch_log_group.back_office_cf_waf_log.arn ]
  resource_arn            = aws_wafv2_web_acl.back_office_global.arn
}

# Back-Office Regional
resource "aws_cloudwatch_log_group" "back_office_alb_waf_log" {
  name              = "aws-waf-logs-${var.tags.Name}/back-office-acl-regional"
  retention_in_days = var.env.environment-type == "prod" ? 30 : 14
}

resource "aws_wafv2_web_acl_logging_configuration" "back_office_alb_waf_log_config" {
  log_destination_configs = [ "${aws_cloudwatch_log_group.back_office_alb_waf_log.arn}" ]
  resource_arn            = aws_wafv2_web_acl.back_office_regional.arn
}

# Roles and policies
resource "aws_iam_role" "waf_logging_role" {
  name = "${var.tags.Name}-waf-logging-role"
  tags = merge(var.tags, { Name = "${var.tags.Name}-waf-logging-role" })

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "waf.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

data "aws_iam_policy_document" "waf_log_policy_doc" {
  version = "2012-10-17"
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [
      "${aws_cloudwatch_log_group.front_office_cf_waf_log.arn}:*",
      "${aws_cloudwatch_log_group.front_office_alb_waf_log.arn}:*",
      "${aws_cloudwatch_log_group.back_office_cf_waf_log.arn}:*",
      "${aws_cloudwatch_log_group.back_office_alb_waf_log.arn}:*"
      ]
    effect    = "Allow"
    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = [
        "arn:aws:logs:us-east-1:${var.env.account_id}:*",
        "arn:aws:logs:${var.env.region}:${var.env.account_id}:*"
      ]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.env.account_id]
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "waf_log_policy" {
  policy_document = data.aws_iam_policy_document.waf_log_policy_doc.json
  policy_name     = "${var.tags.Name}-waf-logs-policy"
}