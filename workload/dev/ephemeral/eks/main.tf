# EKS cluster + one system node (infra spec §6). Billed per hour: `down` after use. Apply after `nat`, destroy before it.

locals {
  name = "minibank-dev"
}

# ephemeral reads persistent: network and the Aurora "badge" security group
data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/network/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/data/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

# the SSO role people log in with; its name ends in a random suffix
data "aws_iam_roles" "sso_admin" {
  name_regex  = "AWSReservedSSO_AdministratorAccess_.*"
  path_prefix = "/aws-reserved/sso.amazonaws.com/"
}

data "aws_caller_identity" "current" {}

locals {
  # named explicitly: the cluster may be created by CI, and people still need kubectl
  cluster_admins = {
    sso       = one(data.aws_iam_roles.sso_admin.arns)
    lifecycle = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/lifecycle"
  }
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = local.name
  kubernetes_version = "1.37"

  vpc_id     = data.terraform_remote_state.network.outputs.vpc_id
  subnet_ids = data.terraform_remote_state.network.outputs.private_subnet_ids

  # public API endpoint, protected by IAM + access entries only (spec §6)
  endpoint_public_access = true

  # access entries only, no aws-auth ConfigMap
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false

  access_entries = {
    for name, arn in local.cluster_admins : name => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  # no own KMS key (it would clash on every re-create); etcd is still encrypted by AWS
  create_kms_key    = false
  encryption_config = null

  # control plane logs and the log group cost money; turn on with observability
  enabled_log_types           = []
  create_cloudwatch_log_group = false

  # Pod Identity instead of IRSA
  enable_irsa = false

  addons = {
    # these two must exist before the node joins
    vpc-cni = {
      before_compute = true
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    eks-pod-identity-agent = { before_compute = true }
    coredns                = {}
    kube-proxy             = {}
  }

  eks_managed_node_groups = {
    system = {
      ami_type       = "AL2023_ARM_64_STANDARD"
      instance_types = ["t4g.medium"]
      capacity_type  = "ON_DEMAND"

      min_size     = 1
      max_size     = 1
      desired_size = 1

      # same AZ as the NAT instance (1a): no cross-AZ traffic
      subnet_ids = [data.terraform_remote_state.network.outputs.private_subnet_ids[0]]

      # lets the node (and later pods on it) reach Aurora
      vpc_security_group_ids = [data.terraform_remote_state.data.outputs.db_clients_security_group_id]

      labels = { role = "system" }
    }
  }

  # reaches the nodes' EC2 instances too, so orphans can be found by tag
  tags = {
    Project   = "minibank"
    ManagedBy = "terraform"
    Stack     = "ephemeral"
    env       = "dev"
    component = "eks"
  }
}

# gives pods of ServiceAccount minibank/account the persistent role from the `iam` stack
# (role referenced by name, so this plan does not depend on that stack's state)
resource "aws_eks_pod_identity_association" "account" {
  cluster_name    = module.eks.cluster_name
  namespace       = "minibank"
  service_account = "account"
  role_arn        = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${local.name}-account"
}

# ServiceAccount minibank/security gets the persistent `security` role (DB user, KMS keys)
resource "aws_eks_pod_identity_association" "security" {
  cluster_name    = module.eks.cluster_name
  namespace       = "minibank"
  service_account = "security"
  role_arn        = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${local.name}-security"
}

# Roles for the two add-ons that make the front door. The roles live in the persistent `iam` stack.
resource "aws_eks_pod_identity_association" "lb_controller" {
  cluster_name    = module.eks.cluster_name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${local.name}-lb-controller"
}

resource "aws_eks_pod_identity_association" "external_dns" {
  cluster_name    = module.eks.cluster_name
  namespace       = "kube-system"
  service_account = "external-dns"
  role_arn        = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${local.name}-external-dns"
}

# The ALB sends traffic straight to pod IPs (target type ip). Let its security group reach the
# account (8080) and signer (9000) pods on the node.
data "terraform_remote_state" "edge" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/edge/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb_to_pods" {
  for_each = toset(["8080", "9000"])

  security_group_id            = module.eks.node_security_group_id
  referenced_security_group_id = data.terraform_remote_state.edge.outputs.alb_security_group_id
  description                  = "ALB to pods, port ${each.key}"
  ip_protocol                  = "tcp"
  from_port                    = tonumber(each.key)
  to_port                      = tonumber(each.key)
}
