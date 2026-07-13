variable "region" {
  description = "AWS region for ALL resources. Org policy: must be us-east-1."
  type        = string
  default     = "us-east-1"

  # Hard guard: every resource inherits this via the aws provider, and anything
  # other than us-east-1 is rejected before any API call is made.
  validation {
    condition     = var.region == "us-east-1"
    error_message = "Org restriction: all resources must be in us-east-1."
  }
}

variable "single_nat_gateway" {
  description = "Use a single NAT gateway (cheaper) vs one per AZ (full HA)."
  type        = bool
  default     = true
}

variable "cluster_name" {
  description = "Name of the EKS cluster. Also used as the Karpenter/ALB discovery tag value."
  type        = string
  default     = "directeam-eks"
}

variable "cluster_version" {
  description = "Kubernetes control plane version."
  type        = string
  default     = "1.31"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "karpenter_namespace" {
  description = "Namespace where the Karpenter controller runs."
  type        = string
  default     = "kube-system"
}

variable "tags" {
  description = "Common tags applied to all resources."
  type        = map(string)
  default = {
    Project   = "directeam-eks-karpenter-nginx"
    ManagedBy = "terraform"
  }
}
