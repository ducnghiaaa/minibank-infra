# IAM roles for workloads live here (persistent): KMS and queue policies store role IDs,
# so a role deleted and re-created on every `up` would lose its access (infra spec §4).

locals {
  name = "minibank-dev"
}

data "aws_caller_identity" "current" {}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/data/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

# EKS Pod Identity: the pods.eks.amazonaws.com service assumes the role for a pod
data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# account service: connect to Aurora as DB user `account` with an IAM token, nothing else
resource "aws_iam_role" "account" {
  name               = "${local.name}-account"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

data "aws_iam_policy_document" "account_db" {
  statement {
    actions   = ["rds-db:connect"]
    resources = ["arn:aws:rds-db:ap-southeast-1:${data.aws_caller_identity.current.account_id}:dbuser:${data.terraform_remote_state.data.outputs.cluster_resource_id}/account"]
  }
}

resource "aws_iam_role_policy" "account_db" {
  name   = "aurora-connect"
  role   = aws_iam_role.account.id
  policy = data.aws_iam_policy_document.account_db.json
}

# security service: its own DB user, the pepper key (GenerateMac) and the signing key (Sign and
# GetPublicKey for the JWKS). No key admin rights: new keys come from Terraform (app spec §6.4).
resource "aws_iam_role" "security" {
  name               = "${local.name}-security"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

data "aws_iam_policy_document" "security" {
  statement {
    actions   = ["rds-db:connect"]
    resources = ["arn:aws:rds-db:ap-southeast-1:${data.aws_caller_identity.current.account_id}:dbuser:${data.terraform_remote_state.data.outputs.cluster_resource_id}/security"]
  }
  statement {
    actions   = ["kms:GenerateMac"]
    resources = [data.terraform_remote_state.data.outputs.pin_pepper_key_arn]
  }
  statement {
    actions   = ["kms:Sign", "kms:GetPublicKey"]
    resources = [data.terraform_remote_state.data.outputs.txn_signing_key_arn]
  }
}

resource "aws_iam_role_policy" "security" {
  name   = "db-and-kms"
  role   = aws_iam_role.security.id
  policy = data.aws_iam_policy_document.security.json
}

# AWS Load Balancer Controller: makes the ALB from an Ingress. The policy is AWS's own, v3.7.1
# (docs/install/iam_policy.json), unedited. Keep it in step with the chart version in minibank-gitops.
resource "aws_iam_role" "lb_controller" {
  name               = "${local.name}-lb-controller"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy" "lb_controller" {
  name   = "load-balancer-controller"
  role   = aws_iam_role.lb_controller.id
  policy = file("${path.module}/lb-controller-policy.json")
}

# external-dns: keeps origin.andrewnguyen.cloud pointing at the current ALB. It may change that
# record and its ownership TXT records, in this zone, and nothing else.
data "terraform_remote_state" "dns" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/dns/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

resource "aws_iam_role" "external_dns" {
  name               = "${local.name}-external-dns"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

data "aws_iam_policy_document" "external_dns" {
  statement {
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = ["arn:aws:route53:::hostedzone/${data.terraform_remote_state.dns.outputs.zone_id}"]
    condition {
      test     = "ForAllValues:StringLike"
      variable = "route53:ChangeResourceRecordSetsNormalizedRecordNames"
      # TXT names carry the prefix set in the chart (extdns-) and the record type
      values = ["origin.andrewnguyen.cloud", "extdns-*origin.andrewnguyen.cloud"]
    }
  }

  statement {
    actions   = ["route53:ListHostedZones", "route53:ListResourceRecordSets", "route53:ListTagsForResource"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "external_dns" {
  name   = "route53-origin-record"
  role   = aws_iam_role.external_dns.id
  policy = data.aws_iam_policy_document.external_dns.json
}
