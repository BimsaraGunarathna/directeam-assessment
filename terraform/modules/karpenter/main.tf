################################################################################
# Karpenter IAM (controller role + node role), interruption queue, access entry
################################################################################
module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 20.34"

  cluster_name = var.cluster_name

  # Karpenter v1.x permission set (Create/Delete EC2, PassRole, etc.).
  enable_v1_permissions = true
  namespace             = var.namespace

  # Hand the controller its IAM role via EKS Pod Identity.
  enable_pod_identity             = true
  create_pod_identity_association = true

  # Allow SSM onto Karpenter-managed nodes for troubleshooting.
  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }

  tags = var.tags
}

################################################################################
# Karpenter controller (Helm) — runs on the bootstrap node group
################################################################################
resource "helm_release" "karpenter" {
  namespace        = var.namespace
  create_namespace = false

  name       = "karpenter"
  repository = "oci://public.ecr.aws/karpenter"
  chart      = "karpenter"
  version    = var.chart_version
  wait       = true

  values = [yamlencode({
    serviceAccount = {
      name = module.karpenter.service_account
    }
    settings = {
      clusterName       = var.cluster_name
      clusterEndpoint   = var.cluster_endpoint
      interruptionQueue = module.karpenter.queue_name
    }
    nodeSelector = var.node_selector
  })]
}
