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
