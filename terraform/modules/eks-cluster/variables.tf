variable "cluster_name" {
  description = "Name of the EKS cluster (also the Karpenter/ALB discovery tag value)."
  type        = string
}

variable "cluster_version" {
  description = "Kubernetes control plane version."
  type        = string
  default     = "1.31"
}

variable "vpc_id" {
  description = "VPC the cluster is deployed into."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnet IDs for nodes and the control plane ENIs."
  type        = list(string)
}

variable "bootstrap_instance_types" {
  description = "Instance types for the bootstrap managed node group."
  type        = list(string)
  default     = ["t3.medium"]
}

variable "bootstrap_capacity_type" {
  description = "Capacity type for the bootstrap node group. SPOT is the cheapest default; the managed ASG self-heals reclaims. Set ON_DEMAND for production stability."
  type        = string
  default     = "SPOT"

  validation {
    condition     = contains(["SPOT", "ON_DEMAND"], var.bootstrap_capacity_type)
    error_message = "bootstrap_capacity_type must be SPOT or ON_DEMAND."
  }
}

variable "bootstrap_min_size" {
  description = "Minimum size of the bootstrap node group."
  type        = number
  default     = 2
}

variable "bootstrap_desired_size" {
  description = "Desired size of the bootstrap node group."
  type        = number
  default     = 2
}

variable "bootstrap_max_size" {
  description = "Maximum size of the bootstrap node group."
  type        = number
  default     = 3
}

variable "tags" {
  description = "Tags applied to cluster resources."
  type        = map(string)
  default     = {}
}
