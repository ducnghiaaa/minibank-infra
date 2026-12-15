# Front door (infra spec §7): bank.andrewnguyen.cloud
#   /          -> S3 (the web app, private bucket, read through CloudFront only)
#   /api/*     -> origin.andrewnguyen.cloud (ALB in the cluster, account)
#   /signer/*  -> same origin (stand-in signer, ADR 0007/0008)
# Everything here stays when the cluster is down. The origin record and the ALB are
# ephemeral: external-dns points origin.andrewnguyen.cloud at each new ALB.

locals {
  name   = "minibank-dev"
  domain = "andrewnguyen.cloud"
  bank   = "bank.${local.domain}"
  origin = "origin.${local.domain}"
}

data "aws_caller_identity" "current" {}

data "terraform_remote_state" "dns" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/dns/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/network/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

locals {
  zone_id  = data.terraform_remote_state.dns.outputs.zone_id
  vpc_id   = data.terraform_remote_state.network.outputs.vpc_id
  vpc_cidr = data.terraform_remote_state.network.outputs.vpc_cidr
}

# ---------- certificates (free) ----------

# viewer side: browsers talk to CloudFront
resource "aws_acm_certificate" "bank" {
  provider          = aws.use1
  domain_name       = local.bank
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# origin side: CloudFront talks HTTPS to the ALB, so the token never crosses the Internet in clear
resource "aws_acm_certificate" "origin" {
  domain_name       = local.origin
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "validation" {
  # keyed by domain name: known at plan time, unlike the record name
  for_each = {
    for o in concat(
      tolist(aws_acm_certificate.bank.domain_validation_options),
      tolist(aws_acm_certificate.origin.domain_validation_options),
    ) : o.domain_name => o
  }

  zone_id         = local.zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 60
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "bank" {
  provider                = aws.use1
  certificate_arn         = aws_acm_certificate.bank.arn
  validation_record_fqdns = [for o in aws_acm_certificate.bank.domain_validation_options : o.resource_record_name]
  depends_on              = [aws_route53_record.validation]
}

resource "aws_acm_certificate_validation" "origin" {
  certificate_arn         = aws_acm_certificate.origin.arn
  validation_record_fqdns = [for o in aws_acm_certificate.origin.domain_validation_options : o.resource_record_name]
  depends_on              = [aws_route53_record.validation]
}

# ---------- web bucket ----------

resource "aws_s3_bucket" "web" {
  bucket = "${local.name}-web-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_public_access_block" "web" {
  bucket                  = aws_s3_bucket.web.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "web" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.web.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.main.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "web" {
  bucket = aws_s3_bucket.web.id
  policy = data.aws_iam_policy_document.web.json
}

# ---------- CloudFront ----------

resource "aws_cloudfront_origin_access_control" "web" {
  name                              = "${local.name}-web"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# the app is a single page: any path without a file extension (e.g. /callback) is index.html
resource "aws_cloudfront_function" "spa" {
  name    = "${local.name}-spa"
  runtime = "cloudfront-js-2.0"
  publish = true
  code    = <<-JS
    function handler(event) {
      var r = event.request;
      if (r.uri.indexOf('.') === -1) r.uri = '/index.html';
      return r;
    }
  JS
}

# the services know nothing of /api or /signer: strip the prefix before the request leaves
resource "aws_cloudfront_function" "strip_prefix" {
  name    = "${local.name}-strip-prefix"
  runtime = "cloudfront-js-2.0"
  publish = true
  code    = <<-JS
    function handler(event) {
      var r = event.request;
      r.uri = r.uri.replace(/^\/(api|signer)/, '') || '/';
      return r;
    }
  JS
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

# sends every viewer header (Authorization, Idempotency-Key, X-Transaction-Token) but not Host:
# the ALB must see Host = origin.andrewnguyen.cloud to match its certificate and rule
data "aws_cloudfront_origin_request_policy" "all_but_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

resource "aws_cloudfront_distribution" "main" {
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2and3"
  aliases         = [local.bank]
  # Asia edge locations are in 200, not 100
  price_class = "PriceClass_200"
  comment     = "${local.name} web and api"

  origin {
    origin_id                = "web"
    domain_name              = aws_s3_bucket.web.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.web.id
  }

  origin {
    origin_id   = "api"
    domain_name = local.origin

    custom_origin_config {
      http_port                = 80
      https_port               = 443
      origin_protocol_policy   = "https-only"
      origin_ssl_protocols     = ["TLSv1.2"]
      origin_read_timeout      = 60 # Aurora wakes in ~15 s on the first call
      origin_keepalive_timeout = 5
    }
  }

  default_cache_behavior {
    target_origin_id       = "web"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
    compress               = true

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.spa.arn
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = ["/api/*", "/signer/*"]
    content {
      path_pattern             = ordered_cache_behavior.value
      target_origin_id         = "api"
      viewer_protocol_policy   = "https-only"
      allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
      cached_methods           = ["GET", "HEAD"]
      cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
      origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_but_host.id

      function_association {
        event_type   = "viewer-request"
        function_arn = aws_cloudfront_function.strip_prefix.arn
      }
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.bank.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }
}

resource "aws_route53_record" "bank" {
  for_each = toset(["A", "AAAA"])

  zone_id = local.zone_id
  name    = local.bank
  type    = each.key

  alias {
    name                   = aws_cloudfront_distribution.main.domain_name
    zone_id                = aws_cloudfront_distribution.main.hosted_zone_id
    evaluate_target_health = false
  }
}

# ---------- ALB security group ----------

data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

# The ALB (made in the cluster) only accepts CloudFront. The prefix list counts ~55 rules of
# this group's quota (60): add no other rule here. It lets in every CloudFront customer, so the
# services still check the customer's token themselves.
resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "ALB origin of CloudFront"
  vpc_id      = local.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "alb_from_cloudfront" {
  security_group_id = aws_security_group.alb.id
  description       = "CloudFront origin-facing"
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# to the pods: account 8080, signer 9000 (the nodes accept these from this group, `eks` stack)
resource "aws_vpc_security_group_egress_rule" "alb_to_pods" {
  for_each = toset(["8080", "9000"])

  security_group_id = aws_security_group.alb.id
  description       = "pods in the VPC, port ${each.key}"
  cidr_ipv4         = local.vpc_cidr
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}
