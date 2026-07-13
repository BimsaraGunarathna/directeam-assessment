output "vpc_id" {
  description = "ID of the VPC."
  value       = module.vpc.vpc_id
}

output "private_subnets" {
  description = "Private subnet IDs (worker nodes)."
  value       = module.vpc.private_subnets
}

output "public_subnets" {
  description = "Public subnet IDs (internet-facing ALB)."
  value       = module.vpc.public_subnets
}
