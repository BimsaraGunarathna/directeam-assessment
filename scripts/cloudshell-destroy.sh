#!/usr/bin/env bash
#
# cloudshell-destroy.sh — tear the stack back down from AWS CloudShell.
#
# Order matters: delete the Ingress/Service first so the ALB controller removes
# the ALB, drop the NodePool so Karpenter drains its nodes, THEN destroy infra.
# Otherwise the ALB / Karpenter-launched ENIs orphan and block VPC deletion.
set -euo pipefail

export AWS_REGION="us-east-1"
export AWS_DEFAULT_REGION="us-east-1"
export PATH="$HOME/bin:$PATH"
export TF_PLUGIN_CACHE_DIR="$HOME/.terraform.d/plugin-cache"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
log() { printf '\n\033[1;31m>> %s\033[0m\n' "$*"; }

log "Removing app + Ingress (lets the ALB controller delete the ALB)"
kubectl delete -f k8s/nginx-ingress.yaml --ignore-not-found
kubectl delete -f k8s/nginx-service.yaml --ignore-not-found
kubectl delete -f k8s/nginx-deployment.yaml --ignore-not-found
kubectl delete -f k8s/nginx-configmap.yaml --ignore-not-found

log "Deprovisioning Karpenter nodes (delete NodePool, wait for NodeClaims to clear)"
kubectl delete -f k8s/karpenter-nodepool.yaml --ignore-not-found || true
for _ in $(seq 1 40); do
  [ -z "$(kubectl get nodeclaims -o name 2>/dev/null)" ] && break
  sleep 15
done

log "terraform destroy (main infra)"
terraform -chdir=terraform destroy -auto-approve

log "terraform destroy (bootstrap: IAM role + state bucket)"
# The state bucket may need emptying first if versioned objects remain.
terraform -chdir=bootstrap destroy -auto-approve

log "Done."
