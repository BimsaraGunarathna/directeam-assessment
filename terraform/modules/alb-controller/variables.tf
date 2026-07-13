variable "cluster_name" {
  description = "EKS cluster name."
  type        = string
}

variable "oidc_provider_arn" {
  description = "IRSA OIDC provider ARN from the EKS cluster."
  type        = string
}

variable "region" {
  description = "AWS region (passed to the controller chart)."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID the controller manages load balancers in."
  type        = string
}

variable "chart_version" {
  description = "aws-load-balancer-controller Helm chart version."
  type        = string
  default     = "1.10.1"
}

variable "namespace" {
  description = "Namespace for the controller."
  type        = string
  default     = "kube-system"
}

variable "service_account_name" {
  description = "Service account name for the controller."
  type        = string
  default     = "aws-load-balancer-controller"
}

variable "tags" {
  description = "Tags applied to the IRSA role."
  type        = map(string)
  default     = {}
}
