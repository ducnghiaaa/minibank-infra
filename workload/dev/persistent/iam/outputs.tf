output "account_role_arn" {
  value = aws_iam_role.account.arn
}

output "lb_controller_role_arn" {
  value = aws_iam_role.lb_controller.arn
}

output "external_dns_role_arn" {
  value = aws_iam_role.external_dns.arn
}

output "security_role_arn" {
  value = aws_iam_role.security.arn
}
