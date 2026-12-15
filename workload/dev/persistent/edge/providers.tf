terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.28"
    }
  }
}

locals {
  tags = {
    Project   = "minibank"
    ManagedBy = "terraform"
    Stack     = "persistent"
    env       = "dev"
    component = "edge"
  }
}

provider "aws" {
  region              = "ap-southeast-1"
  allowed_account_ids = ["701254204984"]

  default_tags {
    tags = local.tags
  }
}

# CloudFront only accepts certificates from us-east-1 (the SCP allows ACM there)
provider "aws" {
  alias               = "use1"
  region              = "us-east-1"
  allowed_account_ids = ["701254204984"]

  default_tags {
    tags = local.tags
  }
}
