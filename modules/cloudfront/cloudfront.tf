provider "aws" {
  region = var.env.region
}

provider "aws" {
  alias  = "virginia"
  region = "us-east-1"
}


data "aws_lb" "ext_app_alb" {
  name = "${var.tags.environment}-${var.cf.ext_app_suffix}"
}

data "aws_acm_certificate" "ext" {
  domain   = var.cf.ext_domain
  types    = ["IMPORTED"]
  provider = aws.virginia
}

// ========== s3 bucket lookup ==========
data "aws_s3_bucket" "s3_cf" {
  bucket = var.cf.s3_fo_cf_bucket
}

# // ======== Create R53 Record ========

data "aws_route53_zone" "hosted_ext_zone" {
  name = var.cf.ext_domain
}

data "aws_wafv2_web_acl" "waf_wacl_global" {
  name     = "${var.tags.Name}-acl-global"
  scope    = "CLOUDFRONT"
  provider = aws.virginia
}

resource "aws_route53_record" "ext_record" {

  depends_on = [aws_cloudfront_distribution.app]
  name       = var.cf.dns_prefix != "" ? "${var.cf.dns_prefix}.${var.cf.ext_domain}" : var.cf.ext_domain
  zone_id    = data.aws_route53_zone.hosted_ext_zone.zone_id
  type       = "A"

  alias {
    name                   = aws_cloudfront_distribution.app.domain_name
    zone_id                = aws_cloudfront_distribution.app.hosted_zone_id
    evaluate_target_health = false
  }

  lifecycle {
    create_before_destroy = true
  }
}

// ========== CloudFront =================
resource "aws_cloudfront_origin_access_identity" "fo_access_id" {
  comment = "access-identity-${var.cf.s3_fo_cf_bucket}.s3.amazonaws.com"
}

resource "aws_cloudfront_origin_access_control" "oac" {
  name                              = "${var.tags.Name}-front-office-cf-oac"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

data "aws_cloudfront_function" "index_redirection" {
  name  = "index-redirection"
  stage = "LIVE"
}

data "aws_cloudfront_cache_policy" "s3_cache_policy" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "elb_cache_policy" {
  name = "UseOriginCacheControlHeaders-QueryStrings"
}

data "aws_cloudfront_origin_request_policy" "elb_origin_request_policy" {
  name = "Managed-AllViewer"
}

resource "aws_cloudfront_distribution" "app" {
  enabled      = true
  http_version = "http2and3"

  origin {
    domain_name = data.aws_lb.ext_app_alb.dns_name
    origin_id   = "FO-ELB-${var.tags.Name}"

    custom_origin_config {
      http_port                = 80
      https_port               = 443
      origin_protocol_policy   = "http-only"
      origin_ssl_protocols     = ["TLSv1.2"]
      origin_keepalive_timeout = 30
      origin_read_timeout      = 60
    }
  }

  origin {
    domain_name              = data.aws_s3_bucket.s3_cf.bucket_domain_name
    origin_id                = "FO-S3-${var.tags.Name}"
    origin_access_control_id = aws_cloudfront_origin_access_control.oac.id

  }

  aliases = [var.cf.dns_prefix != "" ? "${var.cf.dns_prefix}.${var.cf.ext_domain}" : var.cf.ext_domain]

  web_acl_id = data.aws_wafv2_web_acl.waf_wacl_global.arn

  price_class         = "PriceClass_100"
  default_root_object = "index.html"

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "FO-S3-${var.tags.Name}"
    cache_policy_id = data.aws_cloudfront_cache_policy.s3_cache_policy.id

    function_association {
      event_type   = "viewer-request"
      function_arn = data.aws_cloudfront_function.index_redirection.arn
    }

    viewer_protocol_policy = "redirect-to-https"
  }

  ordered_cache_behavior {
    allowed_methods          = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods           = ["GET", "HEAD"]
    target_origin_id         = "FO-ELB-${var.tags.Name}"
    cache_policy_id          = data.aws_cloudfront_cache_policy.elb_cache_policy.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.elb_origin_request_policy.id

    path_pattern = "/*"

    viewer_protocol_policy = "redirect-to-https"
    #min_ttl                = 0
    #default_ttl            = 86400
    #max_ttl                = 31536000
  }

  restrictions {
    geo_restriction {
      restriction_type = "whitelist"
      locations        = ["US", "CA", "VI", "AU", "NL", "GB", "SE", "DK", "NO", "IN", "SG"]
    }
  }

  viewer_certificate {
    #acm_certificate_arn = var.tags.t_environment == "PRD" ?  data.aws_acm_certificate.ext.arn : var.cf.ext_ssl_cert_arn
    acm_certificate_arn      = var.cf.ext_ssl_cert_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  custom_error_response {
    error_caching_min_ttl = 10
    error_code            = 403
    response_code         = 200
    response_page_path    = "/index.html"
  }

  tags = merge(var.tags, { "Name" = format("${var.tags.Name}-${var.role}-cfd-app") })
}

resource "aws_s3_bucket_policy" "s3_policy" {
  bucket = data.aws_s3_bucket.s3_cf.id
  policy = <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AllowCloudFrontServicePrincipalReadOnly",
      "Effect": "Allow",
	    "Principal": {
          "Service": "cloudfront.amazonaws.com"
        },
      "Action": [
          "s3:GetObject"
        ],
      "Resource": "${data.aws_s3_bucket.s3_cf.arn}/*",
      "Condition": {
        "StringEquals": {
          "AWS:SourceArn": "arn:aws:cloudfront::${var.env.account_id}:distribution/${aws_cloudfront_distribution.app.id}"
        }
      }
    },
    {
      "Sid": "AllowLegacyOAIReadOnly",
      "Effect": "Allow",
      "Principal": {
        "AWS": "${aws_cloudfront_origin_access_identity.fo_access_id.iam_arn}"
      },
      "Action": "s3:GetObject",
      "Resource": "${data.aws_s3_bucket.s3_cf.arn}/*"
    }
  ]
}
EOF
}

resource "aws_s3_bucket_versioning" "S3_versioning" {
  bucket = data.aws_s3_bucket.s3_cf.id
  versioning_configuration {
    status = "Suspended"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "s3_lifecycle" {
  bucket = data.aws_s3_bucket.s3_cf.id

  rule {
    id     = "delete-non-current-objects"
    status = "Enabled"

    noncurrent_version_expiration {
      noncurrent_days = 1
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

// ========== Add CFD to shield ==========
data "aws_cloudfront_distribution" "data_cfd_app" {
  id = aws_cloudfront_distribution.app.id
}

resource "aws_shield_protection" "cfd_fo_shield" {
  name         = "${var.tags.Name}-cfd-fo-shield"
  resource_arn = data.aws_cloudfront_distribution.data_cfd_app.arn

  tags = merge(var.tags, { "Name" = format("${var.tags.Name}-${var.role}-shield") })
}