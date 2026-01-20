variable "env" {
  type = map(string)
}

variable "tags" {
  type = map(string)
}

variable "role" {
  type    = string
  default = "app"
}

variable "confd" {
  type = map(string)
  default = {
    confd_repo_name     = "confd"
    confd_image_version = "latest"
  }
}

variable "app_image_version" { default = "" }

variable "env_domain" { default = "example.com" }

variable "ecs_launch_type" { default = "fargate" }

variable "ssh_ingress_cidr" {
  type    = list(string)
  default = []
}

variable "app" {
  type    = map(string)
  default = {}
}

variable "splunk" {
  type = map(string)
  default = {
    token = "18439c94-7030-4529-b27a-7e5c56c85bcd"
    index = "app_field-research"
    url   = "https://http-inputs-pearsonedu.splunkcloud.com:443"
  }
}

locals {
  defaults = {
    app_suffix                           = ""
    app_repo_name                        = ""
    domain_name                          = ""
    dns_name                             = ""
    host_port                            = 8080
    app_cpu                              = 512
    app_memory                           = 1024
    app_rsv_memory                       = 1024
    task_memory                          = 1024
    task_cpu                             = 512
    network_mode                         = "awsvpc" // if ecs_launch_type is ec2 defaults to bridge else if fargate defaults to awsvpc.
    service_autoscaling_desired          = 1
    service_autoscaling_min              = 1
    service_autoscaling_max              = 1
    retention_in_days                    = 30
    lb_health_check_path                 = "/"
    lb_idle_timeout                      = 60
    lb_cookie_duration                   = 28800
    lb_cookie_enabled                    = true
    lb_unhealthy_threshold               = 4  // The number of consecutive health check failures required before considering a target unhealthy (2-10).
    lb_healthy_threshold                 = 2  // The number of consecutive health checks successes required before considering an unhealthy target healthy (2-10).
    lb_interval                          = 50 // The approximate amount of time between health checks of an individual target (5-300 seconds).
    lb_timeout                           = 5  // The amount of time, in seconds, during which no response means a failed health check (2-120 seconds)
    health_check_grace_period_seconds    = 120
    deployment_maximum_percent           = 200
    deployment_minimum_healthy_percent   = 100
    log_group_name                       = {}
    capacity_provider_fargatespot_weight = 0
    capacity_provider_fargatespot_base   = 0
    capacity_provider_fargate_weight     = 1
    capacity_provider_fargate_base       = 1
    container_port                       = 8080
    internal_access                      = false
    add_java_opts                        = "-XX:+UseContainerSupport -XX:InitialRAMPercentage=70.0 -XX:MaxRAMPercentage=80.0 -XX:+UseG1GC -XX:InitiatingHeapOccupancyPercent=30 -XX:G1ReservePercent=20"
    enable_execute_command               = true
    memory_eval_period                   = 5  //Ocurrence(s)
    memory_high_period                   = 60 //Seconds
    memory_low_period                    = 60 //Seconds
    memory_high_threshold                = 80 //Percentage
    memory_low_threshold                 = 70 //Percentage
    cpu_eval_period                      = 3  //Ocurrence(s)
    cpu_high_period                      = 60 //Seconds
    cpu_low_period                       = 60 //Seconds
    cpu_high_threshold                   = 80 //Percentage
    cpu_low_threshold                    = 60 //Percentage
    app_secret                           = ""
    ssm_parameter_name                   = ""
    nr_log_level                         = "info"  # off, severe, warning, info, fine, finer, finest
    nr_secret                            = ""
    nr_app_logs_enabled                  = true
    nr_app_logs_forwarding_enabled       = false
    nr_app_logs_local_decorating_enabled = true
    nr_host                              = "collector.newrelic.com"
    nr_dist_tracing_enabled              = true
    firelens_image_version               = "1.17.1"
    container_hc_retries                 = 3
    container_hc_start_period            = 180
    container_hc_interval                = 30
    container_hc_timeout                 = 5
  }
  app = merge(
    local.defaults,
    var.app
  )
}

variable "override_remote_state" {
  default = ""
}

variable "shared_rds_sg" {
  default = ""
}

// Temporary fix for the issue SRETEAM4-2392
variable "private_subnets" {
  default = []
}
