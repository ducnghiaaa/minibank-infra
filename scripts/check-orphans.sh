#!/usr/bin/env bash
# Read-only. Fails if anything billed per hour is left. The workload account holds only minibank,
# so no tag filter: this also catches what in-cluster controllers create (Karpenter, LB controller).
set -euo pipefail
export AWS_DEFAULT_REGION=ap-southeast-1

found=0

check() {
  local label=$1 out
  shift
  out=$(aws "$@" --output text)
  if [ -n "$out" ] && [ "$out" != None ]; then
    echo "LEFT: $label: $out"
    found=1
  fi
}

check "EKS cluster" eks list-clusters --query 'clusters[]'
check "EC2 instance" ec2 describe-instances \
  --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].InstanceId'
check "Elastic IP" ec2 describe-addresses --query 'Addresses[].AllocationId'
check "NAT gateway" ec2 describe-nat-gateways \
  --filter Name=state,Values=pending,available --query 'NatGateways[].NatGatewayId'
check "load balancer" elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
check "unattached volume" ec2 describe-volumes \
  --filters Name=status,Values=available --query 'Volumes[].VolumeId'

if [ "$found" -eq 0 ]; then echo "clean: nothing billed per hour"; fi
exit "$found"
