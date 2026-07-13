output "irsa_role_arn" {
  description = "ARN of the IRSA role assumed by the ALB controller."
  value       = module.irsa.iam_role_arn
}
