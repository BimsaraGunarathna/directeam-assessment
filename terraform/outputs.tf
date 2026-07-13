output "cluster_name" {
  description = "EKS cluster name."
  value       = module.eks_cluster.cluster_name
}

output "cluster_endpoint" {
  description = "EKS control plane endpoint."
  value       = module.eks_cluster.cluster_endpoint
}

output "region" {
  description = "AWS region (all resources)."
  value       = var.region
}

output "configure_kubectl" {
  description = "Command to update local kubeconfig."
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks_cluster.cluster_name}"
}

output "karpenter_node_iam_role_name" {
  description = "IAM role name used by Karpenter-provisioned nodes (referenced by EC2NodeClass)."
  value       = module.karpenter.node_iam_role_name
}

output "karpenter_namespace" {
  description = "Namespace running the Karpenter controller."
  value       = var.karpenter_namespace
}
