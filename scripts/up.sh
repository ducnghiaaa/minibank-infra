#!/usr/bin/env bash
# Build the ephemeral stacks and wait until the app is healthy. Cluster is billed per hour (~$0.16).
set -euo pipefail
cd "$(dirname "$0")/.."

start=$SECONDS

for stack in nat eks argocd-bootstrap; do
  echo "=== apply $stack"
  dir=workload/dev/ephemeral/$stack
  terraform -chdir="$dir" init -input=false -no-color >/dev/null
  terraform -chdir="$dir" apply -input=false -no-color -auto-approve -lock-timeout=5m
done

# own kubeconfig: leave the caller's contexts alone
KUBECONFIG=$(mktemp)
export KUBECONFIG
trap 'rm -f "$KUBECONFIG"' EXIT
aws eks update-kubeconfig --name minibank-dev --region ap-southeast-1 >/dev/null

echo "=== wait for ArgoCD"
for app in root account; do
  kubectl -n argocd wait --for=create "application/$app" --timeout=5m
  kubectl -n argocd wait --for=jsonpath='{.status.sync.status}'=Synced "application/$app" --timeout=10m
  kubectl -n argocd wait --for=jsonpath='{.status.health.status}'=Healthy "application/$app" --timeout=10m
done

took=$((SECONDS - start))
image=$(kubectl -n minibank get deployment account -o jsonpath='{.spec.template.spec.containers[0].image}')
summary="up in $((took / 60))m $((took % 60))s, account image ${image##*:}"
echo "$summary"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$summary" >>"$GITHUB_STEP_SUMMARY"; fi
