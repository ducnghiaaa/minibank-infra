# Safety net for the cluster bill: at 02:00 AWS runs the same `down` as GitHub's 01:00 schedule,
# which GitHub may delay, skip or disable after 60 quiet days.

locals {
  name = "minibank-dev-auto-down"
  # created by the ci-oidc stack; referenced by ARN so this plan does not depend on its state
  lifecycle_role_arn = "arn:aws:iam::701254204984:role/lifecycle"
}

resource "aws_cloudwatch_log_group" "build" {
  name              = "/aws/codebuild/${local.name}"
  retention_in_days = 14
}

resource "aws_codebuild_project" "auto_down" {
  name                   = local.name
  description            = "destroy the ephemeral stacks if anything is still billing"
  service_role           = local.lifecycle_role_arn
  build_timeout          = 60
  concurrent_build_limit = 1

  source {
    type            = "GITHUB" # public repo, no credentials
    location        = "https://github.com/ducnghiaaa/minibank-infra.git"
    git_clone_depth = 1
    buildspec       = "scripts/buildspec.yml"
  }
  source_version = "main"

  environment {
    type         = "LINUX_CONTAINER"
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = "aws/codebuild/amazonlinux-x86_64-standard:5.0"
  }

  artifacts {
    type = "NO_ARTIFACTS"
  }

  logs_config {
    cloudwatch_logs {
      group_name = aws_cloudwatch_log_group.build.name
    }
  }
}

data "aws_iam_policy_document" "scheduler_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = ["701254204984"]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_trust.json
}

data "aws_iam_policy_document" "start_build" {
  statement {
    actions   = ["codebuild:StartBuild"]
    resources = [aws_codebuild_project.auto_down.arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "start-build"
  role   = aws_iam_role.scheduler.name
  policy = data.aws_iam_policy_document.start_build.json
}

resource "aws_scheduler_schedule" "nightly" {
  name                         = local.name
  schedule_expression          = "cron(0 2 * * ? *)"
  schedule_expression_timezone = "Asia/Ho_Chi_Minh"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_codebuild_project.auto_down.arn
    role_arn = aws_iam_role.scheduler.arn
  }
}
