variable "cluster_name" {
  description = "EKS cluster name Karpenter manages."
  type        = string
}

variable "cluster_endpoint" {
  description = "EKS API endpoint (passed to the Karpenter chart)."
  type        = string
}

variable "namespace" {
  description = "Namespace the Karpenter controller runs in."
  type        = string
  default     = "kube-system"
}

variable "chart_version" {
  description = "Karpenter Helm chart version."
  type        = string
  default     = "1.1.1"
}

variable "node_selector" {
  description = "nodeSelector for the Karpenter controller pods (keeps it on the bootstrap group)."
  type        = map(string)
  default     = { role = "bootstrap" }
}

variable "tags" {
  description = "Tags applied to Karpenter IAM resources."
  type        = map(string)
  default     = {}
}
