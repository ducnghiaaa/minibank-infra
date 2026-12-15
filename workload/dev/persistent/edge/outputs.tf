output "bank_url" {
  value = "https://${local.bank}"
}

output "web_bucket" {
  value = aws_s3_bucket.web.bucket
}

output "distribution_id" {
  value = aws_cloudfront_distribution.main.id
}

# typed into the Ingress in minibank-gitops until the GitOps Bridge exists (spec §9.2)
output "origin_certificate_arn" {
  value = aws_acm_certificate_validation.origin.certificate_arn
}

output "alb_security_group_id" {
  value = aws_security_group.alb.id
}
