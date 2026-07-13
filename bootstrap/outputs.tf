output "state_bucket" {
  description = "S3 bucket for Terraform remote state."
  value       = aws_s3_bucket.state.bucket
}

output "backend_config_command" {
  description = "Command to initialize the main Terraform with the S3 backend and native locking."
  value       = "terraform init -backend-config=\"bucket=${aws_s3_bucket.state.bucket}\" -backend-config=\"key=terraform.tfstate\" -backend-config=\"region=${var.region}\" -backend-config=\"encrypt=true\" -backend-config=\"use_lockfile=true\""
}

output "next_steps" {
  description = "What to do after bootstrap."
  value       = <<EOT
1. Change to ../terraform/ and run the backend init command from outputs.
2. Run terraform apply.
3. Change to ../k8s/ and run: bash apply.sh
EOT
}
