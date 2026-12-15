locals {
  # repo uses immutable OIDC subjects: owner@id/repo@id
  repo         = "ducnghiaaa@129480468/minibank-infra@1459049748"
  state_bucket = "minibank-tfstate-701254204984"

  # role name => who may assume it, and what it may do
  roles = {
    tf-plan = {
      subjects   = ["repo:${local.repo}:pull_request", "repo:${local.repo}:ref:refs/heads/main"]
      policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
    }
    tf-apply = {
      # only jobs that use the "dev" environment, which needs manual approval
      subjects   = ["repo:${local.repo}:environment:dev"]
      policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
    }
  }
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "trust" {
  for_each = local.roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value.subjects
    }
  }
}

resource "aws_iam_role" "ci" {
  for_each = local.roles

  name                 = each.key
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "ci" {
  for_each = local.roles

  role       = aws_iam_role.ci[each.key].name
  policy_arn = each.value.policy_arn
}

# ReadOnlyAccess cannot write the state lock file
data "aws_iam_policy_document" "tf_plan_lock" {
  statement {
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${local.state_bucket}/*.tflock"]
  }
}

resource "aws_iam_role_policy" "tf_plan_lock" {
  name   = "state-lock"
  role   = aws_iam_role.ci["tf-plan"].name
  policy = data.aws_iam_policy_document.tf_plan_lock.json
}

# app-ci: minibank pushes images, nothing else
data "aws_iam_policy_document" "app_ci_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # the "release" environment only accepts the main branch (set in GitHub)
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:ducnghiaaa@129480468/minibank@1434585914:environment:release"]
    }
  }
}

resource "aws_iam_role" "app_ci" {
  name                 = "app-ci"
  assume_role_policy   = data.aws_iam_policy_document.app_ci_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "app_ci_ecr" {
  # the login token cannot be scoped to a repository
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = ["arn:aws:ecr:ap-southeast-1:701254204984:repository/minibank/*"]
  }
}

resource "aws_iam_role_policy" "app_ci_ecr" {
  name   = "ecr-push"
  role   = aws_iam_role.app_ci.name
  policy = data.aws_iam_policy_document.app_ci_ecr.json
}

# app-ci also publishes the web app: files into the web bucket. index.html is sent with
# no-cache, so no CloudFront invalidation is needed. The bucket is made by the `edge` stack;
# it is named here so the order of applies does not matter.
data "aws_iam_policy_document" "app_ci_web" {
  statement {
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::minibank-dev-web-701254204984"]
  }

  statement {
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::minibank-dev-web-701254204984/*"]
  }
}

resource "aws_iam_role_policy" "app_ci_web" {
  name   = "web-publish"
  role   = aws_iam_role.app_ci.name
  policy = data.aws_iam_policy_document.app_ci_web.json
}

# lifecycle: `up` / `down` build and delete the ephemeral stacks, from main only, no approval
data "aws_iam_policy_document" "lifecycle_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${local.repo}:ref:refs/heads/main"]
    }
  }

  # the nightly CodeBuild project (stack auto-down) runs as the same role
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = ["arn:aws:codebuild:ap-southeast-1:701254204984:project/minibank-dev-auto-down"]
    }
  }
}

resource "aws_iam_role" "lifecycle" {
  name                 = "lifecycle"
  assume_role_policy   = data.aws_iam_policy_document.lifecycle_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "lifecycle" {
  role       = aws_iam_role.lifecycle.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# a guard against mistakes in `down`, not against an attacker: nothing persistent gets deleted
data "aws_iam_policy_document" "lifecycle_deny" {
  statement {
    sid    = "KeepData"
    effect = "Deny"
    actions = [
      "cognito-idp:DeleteUserPool",
      "cognito-idp:DeleteUserPoolDomain",
      "ec2:DeleteSubnet",
      "ec2:DeleteVpc",
      "ecr:DeleteRepository",
      "kms:DisableKey",
      "kms:ScheduleKeyDeletion",
      "rds:Delete*",
      "rds:ModifyDBCluster",
      "route53:DeleteHostedZone",
      "secretsmanager:DeleteSecret",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "KeepStateBucket"
    effect = "Deny"
    # not s3:DeleteObject: releasing the state lock needs it
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:DeleteObjectVersion",
      "s3:PutBucketVersioning",
    ]
    resources = [
      "arn:aws:s3:::${local.state_bucket}",
      "arn:aws:s3:::${local.state_bucket}/*",
    ]
  }

  statement {
    sid    = "KeepCiRoles"
    effect = "Deny"
    actions = [
      "iam:AttachRolePolicy",
      "iam:DeleteRole",
      "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePolicy",
      "iam:UpdateAssumeRolePolicy",
      "iam:DeleteOpenIDConnectProvider",
      "iam:UpdateOpenIDConnectProviderThumbprint",
    ]
    resources = concat(
      [for name in ["lifecycle", "tf-plan", "tf-apply", "app-ci"] : "arn:aws:iam::701254204984:role/${name}"],
      [aws_iam_openid_connect_provider.github.arn],
    )
  }
}

resource "aws_iam_role_policy" "lifecycle_deny" {
  name   = "keep-persistent"
  role   = aws_iam_role.lifecycle.name
  policy = data.aws_iam_policy_document.lifecycle_deny.json
}

output "role_arns" {
  value = merge(
    { for name, role in aws_iam_role.ci : name => role.arn },
    { app-ci = aws_iam_role.app_ci.arn, lifecycle = aws_iam_role.lifecycle.arn },
  )
}
