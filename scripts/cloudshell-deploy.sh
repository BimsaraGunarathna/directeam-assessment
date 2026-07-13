#!/usr/bin/env bash
#
# cloudshell-deploy.sh — one-shot deploy of the EKS + Karpenter + Nginx stack
# from AWS CloudShell (Amazon Linux 2023).
#
# Why CloudShell is easy here:
#   * It already carries the signed-in console user's AWS credentials, so there
#     is NO assume-role / access-key step.
#   * It is region-pinned by the console; we additionally force us-east-1.
#
# What it does NOT have and this script installs (into $HOME/bin, the only
# persistent path in CloudShell):
#   * terraform, kubectl
# Note: helm is NOT needed — Terraform's helm provider installs Karpenter and
# the ALB controller via its own SDK.
#
# Usage — from the repo root, after cloning this repo into CloudShell:
#   bash scripts/cloudshell-deploy.sh
#
# Runtime: ~20-25 min (EKS control plane + Karpenter node provisioning).
set -euo pipefail

########################################
# Config
########################################
export AWS_REGION="us-east-1"          # org restriction: everything in us-east-1
export AWS_DEFAULT_REGION="us-east-1"
TF_VERSION="1.10.5"                     # >=1.10 required for S3 native lockfile
KUBECTL_VERSION="v1.31.3"              # match cluster_version 1.31
BIN_DIR="$HOME/bin"
# Share one provider cache: the AWS provider is ~500 MB and CloudShell home is
# only 1 GB, so we download it once and reuse it across bootstrap + main.
export TF_PLUGIN_CACHE_DIR="$HOME/.terraform.d/plugin-cache"

mkdir -p "$BIN_DIR" "$TF_PLUGIN_CACHE_DIR"
export PATH="$BIN_DIR:$PATH"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
[ -d terraform ] && [ -d k8s ] || { echo "ERROR: run from the repo root (terraform/ and k8s/ not found)"; exit 1; }

log() { printf '\n\033[1;34m>> %s\033[0m\n' "$*"; }

case "$(uname -m)" in
  x86_64)          ARCH=amd64 ;;
  aarch64|arm64)   ARCH=arm64 ;;
  *) echo "unsupported arch $(uname -m)"; exit 1 ;;
esac

########################################
# 1. Identity + region check
########################################
log "Identity: $(aws sts get-caller-identity --query Arn --output text)  |  Region: $AWS_REGION"

########################################
# 2. Install terraform + kubectl (idempotent)
########################################
if ! command -v terraform >/dev/null 2>&1; then
  log "Installing terraform $TF_VERSION"
  command -v unzip >/dev/null 2>&1 || sudo dnf install -y unzip
  curl -fsSL "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_linux_${ARCH}.zip" -o /tmp/tf.zip
  unzip -o /tmp/tf.zip -d "$BIN_DIR" >/dev/null && rm -f /tmp/tf.zip
else
  log "terraform present: $(terraform version | head -1)"
fi

if ! command -v kubectl >/dev/null 2>&1; then
  log "Installing kubectl $KUBECTL_VERSION"
  curl -fsSL "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl" -o "$BIN_DIR/kubectl"
  chmod +x "$BIN_DIR/kubectl"
else
  log "kubectl present: $(kubectl version --client -o json 2>/dev/null | grep -o '"gitVersion":"[^"]*"' | head -1)"
fi

########################################
# 3. Bootstrap — IAM role (scoped) + S3 state bucket
########################################
log "Bootstrap: creating scoped IAM role + S3 state bucket"
terraform -chdir=bootstrap init -input=false
terraform -chdir=bootstrap apply -auto-approve
STATE_BUCKET="$(terraform -chdir=bootstrap output -raw state_bucket)"
log "State bucket: $STATE_BUCKET"

########################################
# 4. Main infra — VPC, EKS, bootstrap MNG, Karpenter + ALB controllers
########################################
log "Provisioning infra (EKS control plane is the long pole, ~15-20 min)"
terraform -chdir=terraform init -input=false \
  -backend-config="bucket=$STATE_BUCKET" \
  -backend-config="key=terraform.tfstate" \
  -backend-config="region=$AWS_REGION" \
  -backend-config="encrypt=true" \
  -backend-config="use_lockfile=true"
terraform -chdir=terraform apply -auto-approve

CLUSTER_NAME="$(terraform -chdir=terraform output -raw cluster_name)"
KARPENTER_NODE_ROLE="$(terraform -chdir=terraform output -raw karpenter_node_iam_role_name)"

########################################
# 5. kubeconfig
########################################
log "Configuring kubectl for $CLUSTER_NAME"
aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER_NAME"

########################################
# 6. Karpenter NodePool + EC2NodeClass (render ${...} placeholders via sed)
########################################
log "Applying Karpenter EC2NodeClass + NodePool"
sed -e "s|\${KARPENTER_NODE_ROLE}|${KARPENTER_NODE_ROLE}|g" \
    -e "s|\${CLUSTER_NAME}|${CLUSTER_NAME}|g" \
    k8s/karpenter-nodeclass.yaml | kubectl apply -f -
kubectl apply -f k8s/karpenter-nodepool.yaml

########################################
# 7. Nginx — namespace, THEN configmaps, THEN workload (correct order so pods
#    never wait on missing ConfigMap volumes)
########################################
log "Deploying Nginx (blue/red) + ALB Ingress"
kubectl create namespace nginx --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f k8s/nginx-configmap.yaml
kubectl apply -f k8s/nginx-deployment.yaml
kubectl apply -f k8s/nginx-service.yaml
kubectl apply -f k8s/nginx-ingress.yaml

########################################
# 8. Wait for Karpenter to provision nodes + pods to come up
########################################
log "Waiting for Karpenter nodes and Nginx rollout (forces node provisioning)"
kubectl -n nginx rollout status deploy/nginx --timeout=600s || true
echo; kubectl get nodeclaims 2>/dev/null || true
echo; kubectl get nodes -L role,karpenter.sh/nodepool

########################################
# 9. Wait for ALB DNS, then functional check (/blue, /red)
########################################
log "Waiting for ALB DNS to publish (~2-3 min)"
ALB=""
for _ in $(seq 1 40); do
  ALB="$(kubectl -n nginx get ingress nginx -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  [ -n "$ALB" ] && break
  sleep 15
done

if [ -z "$ALB" ]; then
  echo "ALB not ready yet. Check: kubectl -n nginx get ingress nginx"
  exit 0
fi

log "ALB: http://$ALB"
log "Waiting for ALB targets to become healthy, then curling /blue and /red"
for _ in $(seq 1 40); do
  if curl -fsS "http://$ALB/blue" >/dev/null 2>&1; then break; fi
  sleep 15
done

echo; echo "=== http://$ALB/blue ==="; curl -fsS "http://$ALB/blue" || true
echo; echo "=== http://$ALB/red  ==="; curl -fsS "http://$ALB/red"  || true
echo
log "Done. Blue: http://$ALB/blue   Red: http://$ALB/red"
echo "Tear down with: bash scripts/cloudshell-destroy.sh"
