
variable "role" {
  default = "shield"
}

variable "env" {
  description = "A map of environment variables"
  type        = map
}

variable "tags" {
  description = "A map of tags to add to all resources"
  type        = map
}

variable "drt_policy" {
  default = "AWSShieldDRTAccessPolicy"
}

variable "managed_rules" {
  type = list(object({
    name            = string
    priority        = number
    override_action = string
    excluded_rules  = list(string)
    exceptions      = list(string)
  }))
  description = "List of Managed WAF rules."
  default = [
    {
      name            = "AWSManagedRulesKnownBadInputsRuleSet",
      priority        = 10
      override_action = "none"
      excluded_rules  = [
        "Host_localhost_HEADER",
        "PROPFIND_METHOD",
        "ExploitablePaths_URIPATH"
      ]
      exceptions      = []
    },
    {
      name            = "AWSManagedRulesSQLiRuleSet",
      priority        = 11
      override_action = "count"
      excluded_rules  = []
      exceptions      = []
    },
    {
      name            = "AWSManagedRulesBotControlRuleSet",
      priority        = 12
      override_action = "none"
      excluded_rules  = ["SignalNonBrowserUserAgent", "CategorySearchEngine", "CategorySeo", "CategoryHttpLibrary", "CategoryMonitoring"]
      exceptions      = ["awswaf:managed:aws:bot-control:bot:name:apache", "awswaf:managed:aws:bot-control:bot:name:java"]
    },
    {
      name            = "AWSManagedRulesCommonRuleSet",
      priority        = 13
      override_action = "count"
      excluded_rules  = []
      exceptions      = []
    },
    {
      name            = "AWSManagedRulesAmazonIpReputationList",
      priority        = 14
      override_action = "count"
      excluded_rules  = []
      exceptions      = []
    }
  ]
}

variable "group_rules" {
  type = list(object({
    name            = string
    #arn_cf          = string
    arn_regional    = string
    priority        = number
    override_action = string
    excluded_rules  = list(string)
  }))
  description = "List of WAFv2 Rule Groups."
  default     = []
}

variable "default_action" {
  type        = string
  description = "The action to perform if none of the rules contained in the WebACL match."
  default     = "allow"
}

variable "default_action_back_office" {
  type        = string
  description = "The action to perform if none of the rules contained in the WebACL match in back-office ACLs."
  default     = "block"
}

variable "ip-limit" { default = 1000 }


variable "internal_ingress_cidr" {
  type = list(string)
  default = []
}

variable "route53_healthcheck_cidrs" {
  description = "AWS CIDRS that AWS Route53 health checks come and should be allowed from the WAF"
  default = [
    "15.177.83.0/24",
    "15.177.89.0/24",
    "15.177.64.0/23",
    "15.177.75.0/24",
    "15.177.81.0/24",
    "54.252.254.192/26",
    "54.252.79.128/26",
    "176.34.159.192/26",
    "54.228.16.0/26",
    "107.23.255.0/26",
    "54.243.31.192/26",
    "54.183.255.128/26",
    "54.241.32.64/26"
  ]
}