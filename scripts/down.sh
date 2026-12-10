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

# this stack talks to the cluster API, so it only works while the cluster exists
if aws eks describe-cluster --name minibank-dev --region ap-southeast-1 >/dev/null 2>&1; then
  destroy argocd-bootstrap
else
  echo "no cluster, skip argocd-bootstrap"
fi
destroy eks
destroy nat

scripts/check-orphans.sh || failed=1
exit "$failed"
