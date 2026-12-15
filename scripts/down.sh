#!/usr/bin/env bash
# Destroy the ephemeral stacks in reverse order, then check nothing is left billing.
# A failed step does not stop the next one: stopping early would leave the cluster running.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

failed=0

destroy() {
  echo "=== destroy $1"
  local dir=workload/dev/ephemeral/$1
  if ! { terraform -chdir="$dir" init -input=false -no-color >/dev/null &&
    terraform -chdir="$dir" destroy -input=false -no-color -auto-approve -lock-timeout=5m; }; then
    echo "!!! destroy $1 failed"
    failed=1
  fi
}

# The ALB is made by a controller inside the cluster, not by Terraform: destroying the cluster
# first would leave it (and its security group) behind, billed. So remove it while the controller lives.
remove_load_balancer() {
  echo "=== remove the ALB"
  local kubeconfig
  kubeconfig=$(mktemp)
  export KUBECONFIG=$kubeconfig
  aws eks update-kubeconfig --name minibank-dev --region ap-southeast-1 >/dev/null || return 1
  # ArgoCD would put the Ingress back (self-heal)
  kubectl -n argocd scale statefulset argocd-application-controller --replicas=0 || true
  kubectl delete ingress --all --all-namespaces --wait=true --timeout=5m || return 1
  for _ in $(seq 1 30); do
    [ -z "$(aws elbv2 describe-load-balancers --region ap-southeast-1 --query 'LoadBalancers[].LoadBalancerArn' --output text)" ] && break
    sleep 10
  done
  rm -f "$kubeconfig"
  unset KUBECONFIG
}

# this stack talks to the cluster API, so it only works while the cluster exists
if aws eks describe-cluster --name minibank-dev --region ap-southeast-1 >/dev/null 2>&1; then
  remove_load_balancer || { echo "!!! could not remove the ALB"; failed=1; }
  destroy argocd-bootstrap
else
  echo "no cluster, skip argocd-bootstrap"
fi
destroy eks
destroy nat

scripts/check-orphans.sh || failed=1
exit "$failed"
