terraform {
  required_version = ">= 1.11" # write-only arguments

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.28"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region              = "ap-southeast-1"
  allowed_account_ids = ["701254204984"]

  default_tags {
    tags = {
      Project   = "minibank"
      ManagedBy = "terraform"
      Stack     = "ephemeral"
      env       = "dev"
      component = "argocd-bootstrap"
    }
  }
}

# the cluster must exist: apply after `eks`, destroy before it
data "aws_eks_cluster" "main" {
  name = "minibank-dev"
}

locals {
  cluster_host = data.aws_eks_cluster.main.endpoint
  cluster_ca   = base64decode(data.aws_eks_cluster.main.certificate_authority[0].data)
  # short-lived token from the caller's IAM identity, no kubeconfig and nothing stored
  cluster_exec_args = ["eks", "get-token", "--cluster-name", "minibank-dev", "--region", "ap-southeast-1"]
}

provider "kubernetes" {
  host                   = local.cluster_host
  cluster_ca_certificate = local.cluster_ca
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = local.cluster_exec_args
  }
}

provider "helm" {
  kubernetes = {
    host                   = local.cluster_host
    cluster_ca_certificate = local.cluster_ca
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = local.cluster_exec_args
    }
  }
}
