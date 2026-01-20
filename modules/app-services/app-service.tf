provider "aws" {
  region = var.env.region
}

data "aws_wafv2_web_acl" "waf_wacl_regional" {
  name  = "${var.tags.Name}-acl-regional"
  scope = "REGIONAL"
}

data "aws_wafv2_web_acl" "back_office_regional" {
  name  = "${var.tags.Name}-aurora-acl-regional"
  scope = "REGIONAL"
}

data "aws_sns_topic" "sns_topic" {
  name = "${var.tags.environment}-notifications"
}

data "aws_ssm_parameter" "tomcat_params" {
  name = local.app.ssm_parameter_name == "" ? "/myapp/${lower(var.tags.t_environment)}/${local.app.app_suffix}/tomcat" : local.app.ssm_parameter_name
}

data "aws_secretsmanager_secret" "newrelic" {
  name = local.app.nr_secret != "" ? local.app.nr_secret : (var.tags.t_environment == "PRD" ? "myapp/prd/newrelic" : "myapp/nonprd/newrelic")
}

data "aws_secretsmanager_secret" "app_secret" {
  name = local.app.app_secret
}

locals {
  identifier_short      = format("%s-${local.app.app_suffix}-${var.role}", var.tags.environment)
  override_remote_state = var.override_remote_state != "" ? var.override_remote_state : var.tags.environment
  rds_security_group    = var.shared_rds_sg != "" ? var.shared_rds_sg : var.tags.environment
  tomcat_params_map     = jsondecode(data.aws_ssm_parameter.tomcat_params.value)
  container_cpu         = local.app.task_cpu - local.app.nr_container_cpu
  container_memory      = local.app.task_memory - local.app.nr_container_memory
}

data "terraform_remote_state" "vpc" {
  backend = "s3"
  config = {
    bucket = var.env.tf_state_s3_bucket
    key    = "${local.override_remote_state}/vpc/terraform.tfstate"
    region = var.env.region
  }
}

data "aws_security_group" "db" {
  name = "${local.rds_security_group}-db"
}

// getting db security group from rds remote state
data "terraform_remote_state" "rds" {
  backend = "s3"
  config = {
    bucket = var.env.tf_state_s3_bucket
    key    = "${var.tags.environment}/app/terraform.tfstate"
    region = var.env.region
  }
}

//cloudwatch log group
resource "aws_cloudwatch_log_group" "app_log" {
  name = "/${var.tags.environment}/${var.app.log_group_name}"

  retention_in_days = local.app.retention_in_days
  lifecycle {
    prevent_destroy = false
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-log-group", local.identifier_short) }))
}

data "template_file" "logging_policy" {
  template = file("${path.module}/templates/logging_policy.json")

  vars = {
    region         = var.env.region
    environment    = var.tags.environment
    log_group_name = var.app.log_group_name
  }
}

resource "aws_iam_policy" "logging" {
  name        = "${var.tags.environment}-${local.app.app_suffix}-logging"
  description = "Allows logging of events for ${var.tags.environment}"
  policy      = data.template_file.logging_policy.rendered
}

// ======== Create security group =====
resource "aws_security_group" "app" {
  name        = "${var.tags.environment}-${local.app.app_suffix}-app"
  description = "APP security group for environment ${var.tags.environment}"
  vpc_id      = data.terraform_remote_state.vpc.outputs.vpc.id

  lifecycle {
    create_before_destroy = false
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-app-sg", "${var.tags.environment}-${local.app.app_suffix}") }))
}

resource "aws_security_group_rule" "app_allow_all_out" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = -1
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.app.id
}



resource "aws_security_group" "alb" {
  name        = "${var.tags.environment}-${local.app.app_suffix}-alb"
  description = "ALB security group for environment ${var.tags.environment}"
  vpc_id      = data.terraform_remote_state.vpc.outputs.vpc.id

  lifecycle {
    create_before_destroy = false
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-alb-sg", "${var.tags.environment}-${local.app.app_suffix}") }))
}

resource "aws_security_group_rule" "alb_egress" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = -1
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.alb.id
}

resource "aws_security_group_rule" "allow_http" {
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_blocks       = var.ssh_ingress_cidr // any list of internal ingress rules that needs to be applied
  security_group_id = aws_security_group.alb.id
}

resource "aws_security_group_rule" "allow_https" {
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_blocks       = var.ssh_ingress_cidr // any list of internal ingress rules that needs to be applied
  security_group_id = aws_security_group.alb.id
}

resource "aws_security_group_rule" "allow_alb_to_task" {
  type                     = "ingress"
  protocol                 = -1
  from_port                = 0
  to_port                  = 0
  source_security_group_id = aws_security_group.alb.id
  security_group_id        = aws_security_group.app.id
  depends_on               = [aws_security_group.app, aws_security_group.alb]
  description              = "Allow ALB traffic to Fargate"
}

resource "aws_security_group_rule" "allow_task_to_db" {
  type                     = "ingress"
  protocol                 = -1
  from_port                = 3306
  to_port                  = 3306
  source_security_group_id = aws_security_group.app.id
  security_group_id        = data.aws_security_group.db.id
  depends_on               = [aws_security_group.app, aws_security_group.alb]
  description              = "Allow ALB traffic to Fargate"
}


// ======== Create Target Group ========
resource "aws_alb_target_group" "app_tg" {
  name                 = "${var.tags.environment}-${local.app.app_suffix}-tg"
  port                 = 8080
  protocol             = "HTTP"
  deregistration_delay = 60
  vpc_id               = data.terraform_remote_state.vpc.outputs.vpc.id
  target_type          = "ip"

  stickiness {
    type            = "lb_cookie"
    cookie_duration = local.app.lb_cookie_duration
    enabled         = local.app.lb_cookie_enabled
  }

  tags = merge(
    var.tags, tomap(
      { "Name" = format("%s-tg", local.identifier_short) },
    ),
    { "service-name" = format("%s-target-group", local.identifier_short) },
    { "service-type" = "target-group" }
  )

  health_check {
    path                = local.app.lb_health_check_path
    unhealthy_threshold = local.app.lb_unhealthy_threshold
    healthy_threshold   = local.app.lb_healthy_threshold
    interval            = local.app.lb_interval
    timeout             = local.app.lb_timeout
  }
}

// ========  Create load balancer for app ========
resource "aws_lb" "app_lb" {
  name            = "${var.tags.environment}-${local.app.app_suffix}"
  security_groups = [aws_security_group.alb.id]
  subnets         = data.terraform_remote_state.vpc.outputs.public_subnets.id
  idle_timeout    = local.app.lb_idle_timeout
  internal        = local.app.lb_scheme_internal

  access_logs {
    bucket  = local.app.lb_access_logs
    prefix  = local.app.app_suffix
    enabled = local.app.lb_logs_enabled
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-alb", "${local.identifier_short}") }))
}

// ========== Add LB to shield ==========
resource "aws_shield_protection" "app_alb_shield" {
  name         = "${var.tags.Name}-${local.app.app_suffix}-alb-shield"
  resource_arn = aws_lb.app_lb.arn

  //tags = merge(var.tags, { "Name" = format("${var.tags.Name}-alb-shield") })
  tags = merge(var.tags, tomap({ "Name" = format("%s-alb-shield", "${local.identifier_short}") }))
}

// ========== Associate LB to WAF2 regional web ACL ==========
resource "aws_wafv2_web_acl_association" "app_alb_assoc" {
  resource_arn = aws_lb.app_lb.arn
  web_acl_arn  = local.app.app_suffix == "aurora" ? data.aws_wafv2_web_acl.back_office_regional.arn : data.aws_wafv2_web_acl.waf_wacl_regional.arn
}

// ======== Create ALB Listener Rules ========
resource "aws_alb_listener" "http" {
  load_balancer_arn = aws_lb.app_lb.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    target_group_arn = aws_alb_target_group.app_tg.arn
    type             = "forward"
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-http-alb-listener", "${local.identifier_short}") }))
}

resource "aws_alb_listener" "ssl" {
  load_balancer_arn = aws_lb.app_lb.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS-1-2-2017-01"
  #certificate_arn   = var.tags.t_environment == "PRD" ?  data.aws_acm_certificate.current.arn : var.app.ssl_cert_arn
  certificate_arn = var.app.ssl_cert_arn

  default_action {
    target_group_arn = aws_alb_target_group.app_tg.arn
    type             = "forward"
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-https-alb-shield", "${local.identifier_short}") }))
}


// ======== Create ECS Service ========
resource "aws_ecs_service" "app_service" {
  depends_on = [
    aws_alb_listener.http,
    aws_alb_listener.ssl,
  ]
  name                               = "${var.tags.environment}-${local.app.app_suffix}"
  cluster                            = var.tags.environment
  task_definition                    = aws_ecs_task_definition.app_td.arn
  desired_count                      = local.app.service_autoscaling_desired
  health_check_grace_period_seconds  = local.app.health_check_grace_period_seconds
  deployment_maximum_percent         = local.app.deployment_maximum_percent
  deployment_minimum_healthy_percent = local.app.deployment_minimum_healthy_percent
  enable_execute_command             = local.app.enable_execute_command
  propagate_tags                     = "SERVICE"

  wait_for_steady_state = true

  capacity_provider_strategy {
    capacity_provider = "FARGATE_SPOT"
    weight            = local.app.capacity_provider_fargatespot_weight
    base              = local.app.capacity_provider_fargatespot_base
  }
  capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = local.app.capacity_provider_fargate_weight
    base              = local.app.capacity_provider_fargate_base
  }

  network_configuration {
    security_groups = [aws_security_group.app.id]
    //subnets = data.terraform_remote_state.vpc.outputs.private_subnets.id
    subnets = var.private_subnets // Temporary fix for the issue SRETEAM4-2392
  }

  load_balancer {
    target_group_arn = aws_alb_target_group.app_tg.arn
    container_name   = "${var.tags.environment}-${local.app.app_suffix}"
    container_port   = local.app.container_port
  }

  tags = merge(var.tags, tomap({ "Name" = format("%s-service", local.identifier_short) }))
}

resource "aws_ecs_task_definition" "app_td" {
  family             = "${var.tags.environment}-${local.app.app_suffix}"
  network_mode       = local.app.network_mode
  execution_role_arn = aws_iam_role.ecs_task_execution_role.arn
  task_role_arn      = aws_iam_role.ecs_task_execution_role.arn
  cpu                = local.app.task_cpu
  memory             = local.app.task_memory

  requires_compatibilities = ["FARGATE"]
  volume {
    name = "${var.tags.environment}-${local.app.app_suffix}"
  }

  container_definitions = jsonencode([
    # Log router container definition
    {
      name      = "${var.tags.environment}-${local.app.app_suffix}-log-router"
      image     = "533243300146.dkr.ecr.${var.env.region}.amazonaws.com/newrelic/logging-firelens-fluentbit:${local.app.firelens_image_version}"
      essential = true
      firelensConfiguration = {
        type = "fluentbit"
        options = {
          enable-ecs-log-metadata = "true"
        }
      },
      environment = [
        {
          name  = "ENV"
          value = var.env.environment-type
        },
        {
          name  = "AWS_DEFAULT_REGION"
          value = var.env.region
        },
        {
          name  = "AWS_REGION"
          value = var.env.region
        },
        {
          name  = "NEW_RELIC_APP_NAME"
          value = "${var.tags.environment}-${local.app.app_suffix}"
        },
        {
          name  = "LOG_ROUTER_NAME"
          value = "${var.tags.environment}-${local.app.app_suffix}-log-router"
        },
        {
          name  = "FLUENT_BIT_LOG_LEVEL"
          value = local.app.nr_log_level
        }
      ],
      secrets = [
        {
          name      = "NEW_RELIC_LICENSE_KEY"
          valueFrom = "${data.aws_secretsmanager_secret.newrelic.arn}:license_key::"
        }
      ],
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = "/ecs/${var.tags.environment}-${local.app.app_suffix}-log-router"
          awslogs-region        = var.env.region
          awslogs-stream-prefix = "firelens-router"
          awslogs-create-group  = "true"
        }
      }
    },
    # App container definition
    {
      name              = "${var.tags.environment}-${local.app.app_suffix}"
      family            = "fargate-task-definition"
      image             = "${var.env.image_account_id}.dkr.ecr.${var.env.region}.amazonaws.com/${local.app.app_repo_name}:${var.app_image_version}"
      cpu               = tonumber(local.app.app_cpu)
      memory            = tonumber(local.app.app_memory)
      memoryReservation = tonumber(local.app.app_rsv_memory)
      linuxParameters = {
        initProcessEnabled = true
      }
      portMappings = [
        {
          containerPort = local.app.container_port
          hostPort      = local.app.host_port
          protocol      = "tcp"
        }
      ]
      essential = true
      environment = concat(
        [
          {
            name  = "ENV"
            value = var.env.environment-type
          },
          {
            name  = "SECRET"
            value = local.app.app_secret
          },
          {
            name  = "AWS_DEFAULT_REGION"
            value = var.env.region
          },
          {
            name  = "AWS_REGION"
            value = var.env.region
          },
          {
            name  = "ADDL_JAVA_OPTS"
            value = local.app.add_java_opts
          },
          {
            name  = "NEW_RELIC_APPLICATION_LOGGING_FORWARDING_ENABLED"
            value = tostring(local.app.nr_app_logs_forwarding_enabled)
          },
          {
            name  = "NEW_RELIC_APP_NAME"
            value = "${var.tags.environment}-${local.app.app_suffix}"
          },
          {
            name  = "NEW_RELIC_HOST"
            value = local.app.nr_host
          },
          {
            name  = "NEW_RELIC_DISTRIBUTED_TRACING_ENABLED"
            value = tostring(local.app.nr_dist_tracing_enabled)
          },
          {
            name  = "NEW_RELIC_NO_CONFIG_FILE"
            value = "true"
          },
          {
            name  = "NEW_RELIC_LABELS"
            value = "env:${var.tags.environment};service:${var.tags.environment}-${local.app.app_suffix};t_AppID:${var.tags.t_AppID};platform:myapp"
          }
        ],
        [
          for key, value in local.tomcat_params_map : {
            name  = key
            value = tostring(value)
          }
        ]
      )
      secrets = [
        {
          name      = "NEW_RELIC_LICENSE_KEY"
          valueFrom = "${data.aws_secretsmanager_secret.newrelic.arn}:license_key::"
        }
      ]
      logConfiguration = {
        logDriver = "awsfirelens"
        options = {
          Name = "newrelic"
        },
        secretOptions = [
          {
            name      = "licenseKey"
            valueFrom = "${data.aws_secretsmanager_secret.newrelic.arn}:license_key::"
          }
        ]
      },
      expanded = true
      healthCheck = {
        retries = local.app.container_hc_retries
        command = [
          "CMD-SHELL",
          "curl -f http://localhost:${local.app.container_port}${local.app.lb_health_check_path} || exit 1"
        ]
        timeout     = local.app.container_hc_timeout
        interval    = local.app.container_hc_interval
        startPeriod = local.app.container_hc_start_period
      }
    }
    ])

  tags = merge(var.tags, tomap({ "Name" = format("%s-td", "${local.identifier_short}") }))
}

// ======== Enable ECS service Autoscaling ========
resource "aws_appautoscaling_target" "app_autoscaling_service" {
  max_capacity = local.app.service_autoscaling_max
  min_capacity = local.app.service_autoscaling_min
  resource_id  = "service/${var.tags.environment}/${aws_ecs_service.app_service.name}"
  //role_arn = data.aws_iam_role.app_autoscaling_iam_role.arn
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  tags = merge(var.tags, tomap({ "Name" = format("%s-app-autoscaling-target", "${local.identifier_short}") }))
}

//=========== Auto scaling policies based on CPU utilization ===========
resource "aws_appautoscaling_policy" "scale_up_cpu" {
  name               = "${var.tags.environment}-${local.app.app_suffix}-cpu-based-scale-up"
  resource_id        = "service/${var.tags.environment}/${aws_ecs_service.app_service.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 120
    metric_aggregation_type = "Average"

    step_adjustment {
      metric_interval_lower_bound = 0
      scaling_adjustment          = 1
    }
  }

  depends_on = [aws_appautoscaling_target.app_autoscaling_service]
}

resource "aws_appautoscaling_policy" "scale_down_cpu" {
  name               = "${var.tags.environment}-${local.app.app_suffix}-cpu-based-scale-down"
  resource_id        = "service/${var.tags.environment}/${aws_ecs_service.app_service.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 120
    metric_aggregation_type = "Average"

    step_adjustment {
      metric_interval_upper_bound = 0
      metric_interval_lower_bound = ""
      scaling_adjustment          = -1
    }
  }

  depends_on = [aws_appautoscaling_target.app_autoscaling_service]
}

//========= Auto scaling policies based on Memory utilization ===========
resource "aws_appautoscaling_policy" "scale_up_mem" {
  name               = "${var.tags.environment}-${local.app.app_suffix}-memory-based-scale-up"
  resource_id        = "service/${var.tags.environment}/${aws_ecs_service.app_service.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 120
    metric_aggregation_type = "Average"

    step_adjustment {
      metric_interval_lower_bound = 0
      scaling_adjustment          = 1
    }
  }

  depends_on = [aws_appautoscaling_target.app_autoscaling_service]
}

resource "aws_appautoscaling_policy" "scale_down_mem" {
  name               = "${var.tags.environment}-${local.app.app_suffix}-memory-based-scale-down"
  resource_id        = "service/${var.tags.environment}/${aws_ecs_service.app_service.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 120
    metric_aggregation_type = "Average"

    step_adjustment {
      metric_interval_upper_bound = 0
      metric_interval_lower_bound = ""
      scaling_adjustment          = -1
    }
  }

  depends_on = [aws_appautoscaling_target.app_autoscaling_service]
}

// ======== Create Cloud Watch Alarms ========
resource "aws_cloudwatch_metric_alarm" "app_high_cpu_alarm" {
  actions_enabled     = true
  alarm_actions       = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn, aws_appautoscaling_policy.scale_up_cpu.arn] : [aws_appautoscaling_policy.scale_up_cpu.arn]
  alarm_description   = "${aws_ecs_service.app_service.name} CPU is above ${local.app.cpu_high_threshold}% for last ${(local.app.cpu_high_period * local.app.cpu_eval_period) / 60} minutes! Starting to scale up."
  alarm_name          = "${var.tags.environment}-${local.app.app_suffix}-cpu-based-scaleup"
  comparison_operator = "GreaterThanOrEqualToThreshold"

  dimensions = {
    "ClusterName" = var.tags.environment
    "ServiceName" = aws_ecs_service.app_service.name
  }

  evaluation_periods = local.app.cpu_eval_period
  metric_name        = "CPUUtilization"
  namespace          = "AWS/ECS"
  period             = local.app.cpu_high_period
  statistic          = "Average"
  threshold          = local.app.cpu_high_threshold

  tags = merge(var.tags, tomap({ "Name" = format("%s-alarm-high-cpu", "${local.identifier_short}") }))
}

resource "aws_cloudwatch_metric_alarm" "app_low_cpu_alarm" {
  actions_enabled     = true
  alarm_actions       = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn, aws_appautoscaling_policy.scale_down_cpu.arn] : [aws_appautoscaling_policy.scale_down_cpu.arn]
  alarm_description   = "${aws_ecs_service.app_service.name} CPU is below ${local.app.cpu_low_threshold}% for last ${(local.app.cpu_low_period * local.app.cpu_eval_period) / 60} minutes! Starting to scale down."
  alarm_name          = "${var.tags.environment}-${local.app.app_suffix}-cpu-based-scaledown"
  comparison_operator = "LessThanOrEqualToThreshold"

  dimensions = {
    "ClusterName" = var.tags.environment
    "ServiceName" = aws_ecs_service.app_service.name
  }

  evaluation_periods = local.app.cpu_eval_period
  metric_name        = "CPUUtilization"
  namespace          = "AWS/ECS"
  period             = local.app.cpu_low_period
  statistic          = "Average"
  threshold          = local.app.cpu_low_threshold

  tags = merge(var.tags, tomap({ "Name" = format("%s-alarm-low-cpu", "${local.identifier_short}") }))
}

resource "aws_cloudwatch_metric_alarm" "app_cw_memory_high" {
  actions_enabled     = true
  alarm_actions       = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn, aws_appautoscaling_policy.scale_up_mem.arn] : [aws_appautoscaling_policy.scale_up_mem.arn]
  alarm_description   = "${aws_ecs_service.app_service.name} memory is above ${local.app.memory_high_threshold}% for last ${(local.app.memory_high_period * local.app.memory_eval_period) / 60} minutes! Starting to scale up."
  alarm_name          = "${var.tags.environment}-${local.app.app_suffix}-memory-based-scaleup"
  comparison_operator = "GreaterThanOrEqualToThreshold"

  dimensions = {
    "ClusterName" = var.tags.environment
    "ServiceName" = aws_ecs_service.app_service.name
  }

  evaluation_periods = local.app.memory_eval_period
  metric_name        = "MemoryUtilization"
  namespace          = "AWS/ECS"
  period             = local.app.memory_high_period
  statistic          = "Average"
  threshold          = local.app.memory_high_threshold

  tags = merge(var.tags, tomap({ "Name" = format("%s-alarm-high-mem", "${local.identifier_short}") }))
}

resource "aws_cloudwatch_metric_alarm" "app_cw_memory_low" {
  actions_enabled     = true
  alarm_actions       = var.tags.t_environment == "PRD" ? [data.aws_sns_topic.sns_topic.arn, aws_appautoscaling_policy.scale_down_mem.arn] : [aws_appautoscaling_policy.scale_down_mem.arn]
  alarm_description   = "${aws_ecs_service.app_service.name} memory is below ${local.app.memory_low_threshold}% for last ${(local.app.memory_high_period * local.app.memory_eval_period) / 60} minutes! Starting to scale down."
  alarm_name          = "${var.tags.environment}-${local.app.app_suffix}-memory-based-scaledown"
  comparison_operator = "LessThanOrEqualToThreshold"

  dimensions = {
    "ClusterName" = var.tags.environment
    "ServiceName" = aws_ecs_service.app_service.name
  }

  evaluation_periods = local.app.memory_eval_period
  metric_name        = "MemoryUtilization"
  namespace          = "AWS/ECS"
  period             = local.app.memory_low_period
  statistic          = "Average"
  threshold          = local.app.memory_low_threshold

  tags = merge(var.tags, tomap({ "Name" = format("%s-alarm-low-mem", "${local.identifier_short}") }))
}

// Role that the Amazon ECS container agent and the Docker daemon can assume
resource "aws_iam_role" "ecs_task_execution_role" {
  name = "${var.tags.environment}-${local.app.app_suffix}-task-execution-role"
  #assume_role_policy = file("${path.module}/policies/ecs-task-execution-role.json")
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Principal = {
          Service = [
            "ecs-tasks.amazonaws.com",
            "ecs.amazonaws.com"
          ]
        },
        Action = "sts:AssumeRole"
      }
    ]
  })
}
resource "aws_iam_role_policy" "ecs_execution_role_policy" {
  name = "${var.tags.environment}-${local.app.app_suffix}-task-execution-role-policy"
  #policy = file("${path.module}/policies/ecs-execution-role-policy.json")
  role = aws_iam_role.ecs_task_execution_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ECRAccess"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage"
        ]
        Resource = [
          "arn:aws:ecr:${var.env.region}:${var.env.image_account_id}:repository/${local.app.app_repo_name}",
          "arn:aws:ecr:${var.env.region}:533243300146:repository/newrelic/logging-firelens-fluentbit"
        ]
      },
      {
        Sid      = "ECRAuthAccess"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "CloudWatchLogsAccess"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:CreateLogGroup",
          "logs:DescribeLogStreams",
          "logs:DescribeLogGroups",
        ]
        Resource = "arn:aws:logs:${var.env.region}:${var.env.account_id}:log-group:/ecs/*"
      },
      {
        Sid    = "SecretsManagerAccess"
        Effect = "Allow"
        Action = [
          "secretsmanager:Describe*",
          "secretsmanager:Get*",
          "secretsmanager:List*"
        ]
        Resource = [
          "${data.aws_secretsmanager_secret.newrelic.arn}",
          "${data.aws_secretsmanager_secret.app_secret.arn}"
        ]
      },
      {
        Sid    = "S3Access"
        Effect = "Allow"
        Action = [
          "s3:Get*",
          "s3:Put*",
          "s3:List*",
          "s3:DeleteObject",
          "s3:DeleteObjectVersion",
          "s3:AbortMultipartUpload"
        ]
        Resource = [
          "arn:aws:s3:::${local.app.bucket_name}",
          "arn:aws:s3:::${local.app.bucket_name}/*"
        ]
      },
      {
        Sid    = "SSMMessagingAccess"
        Effect = "Allow"
        Action = [
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel"
        ]
        Resource = "*"
      },
      {
        Sid    = "SSMParameterAccess"
        Effect = "Allow"
        Action = [
          "ssm:GetParameters",
          "ssm:GetParameter",
          "ssm:GetParametersByPath"
        ],
        Resource = "${data.aws_ssm_parameter.tomcat_params.arn}"
      },
      {
        Sid    = "ECSExecuteCommandAccess"
        Effect = "Allow"
        Action = [
          "ecs:ExecuteCommand",
          "ecs:DescribeTasks"
        ],
        Resource = "arn:aws:ecs:${var.env.region}:${var.env.account_id}:task/${var.tags.environment}/*"
      },
      {
        Sid    = "KMSAccess"
        Effect = "Allow"
        Action = [
          "kms:Decrypt"
        ]
        Resource = "*"
      }
    ]
  })
}