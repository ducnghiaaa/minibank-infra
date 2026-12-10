# ArgoCD + the one credential it needs + the root Application (app-of-apps). Everything else comes from Git.

locals {
  repo_url = "https://github.com/ducnghiaaa/minibank-gitops.git"
}

resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "10.20.0" # ArgoCD 3.6.3
  namespace        = "argocd"
  create_namespace = true
  timeout          = 600

  # one small node: leave out what is not used yet
  values = [yamlencode({
    dex           = { enabled = false }
    notifications = { enabled = false }
  })]
}

# created by hand in Secrets Manager: {"app_id", "installation_id", "private_key"}
ephemeral "aws_secretsmanager_secret_version" "github_app" {
  secret_id = "minibank/dev/argocd-github-app"
}

locals {
  github_app = jsondecode(ephemeral.aws_secretsmanager_secret_version.github_app.secret_string)
}

# chicken-and-egg (infra spec §8): ArgoCD needs this before anything like External Secrets exists.
# data_wo is write-only, so the private key is never stored in Terraform state or plan.
resource "kubernetes_secret_v1" "gitops_repo" {
  metadata {
    name      = "repo-minibank-gitops"
    namespace = helm_release.argocd.namespace
    labels    = { "argocd.argoproj.io/secret-type" = "repository" }
  }

  data_wo = {
    type                    = "git"
    url                     = local.repo_url
    githubAppID             = local.github_app.app_id
    githubAppInstallationID = local.github_app.installation_id
    githubAppPrivateKey     = local.github_app.private_key
  }
  data_wo_revision = 1 # raise after rotating the key
}

# a chart creates the Application, so plan does not need the ArgoCD CRDs to exist yet
resource "helm_release" "root_app" {
  name       = "root-app"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = "2.0.10"
  namespace  = helm_release.argocd.namespace

  values = [yamlencode({
    applications = {
      root = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = local.repo_url
          targetRevision = "main"
          path           = "apps"
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = "argocd"
        }
        syncPolicy = { automated = { prune = true, selfHeal = true } }
      }
    }
  })]

  depends_on = [kubernetes_secret_v1.gitops_repo]
}
