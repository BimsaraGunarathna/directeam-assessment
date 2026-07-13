#!/usr/bin/env bash
# Renders and applies all Kubernetes manifests. Run AFTER `terraform apply`.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$HERE/../terraform"

# Pull values Terraform generated.
export CLUSTER_NAME="$(terraform -chdir="$TF_DIR" output -raw cluster_name)"
export KARPENTER_NODE_ROLE="$(terraform -chdir="$TF_DIR" output -raw karpenter_node_iam_role_name)"
REGION="$(terraform -chdir="$TF_DIR" output -raw region)"

echo ">> Updating kubeconfig for $CLUSTER_NAME ($REGION)"
aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER_NAME"

echo ">> Applying Karpenter EC2NodeClass + NodePool"
envsubst < "$HERE/karpenter-nodeclass.yaml" | kubectl apply -f -
kubectl apply -f "$HERE/karpenter-nodepool.yaml"

echo ">> Deploying nginx (namespace, configmaps, deployment, service, ingress)"
kubectl apply -f "$HERE/nginx-deployment.yaml"   # creates the namespace first
kubectl apply -f "$HERE/nginx-configmap.yaml"
kubectl apply -f "$HERE/nginx-service.yaml"
kubectl apply -f "$HERE/nginx-ingress.yaml"

echo
echo ">> Waiting for the ALB address to be assigned (can take ~2-3 min)..."
for i in $(seq 1 40); do
  ADDR="$(kubectl -n nginx get ingress nginx -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  [ -n "$ADDR" ] && break
  sleep 15
done

if [ -n "${ADDR:-}" ]; then
  echo
  echo "ALB DNS: $ADDR"
  echo "  http://$ADDR/blue"
  echo "  http://$ADDR/red"
else
  echo "ALB not ready yet. Check: kubectl -n nginx get ingress nginx"
fi
