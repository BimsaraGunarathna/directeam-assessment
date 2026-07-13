output "node_iam_role_name" {
  description = "IAM role name for Karpenter-provisioned nodes (referenced by the EC2NodeClass)."
  value       = module.karpenter.node_iam_role_name
}

output "queue_name" {
  description = "SQS interruption queue name."
  value       = module.karpenter.queue_name
}

output "service_account" {
  description = "Karpenter controller service account name."
  value       = module.karpenter.service_account
}
