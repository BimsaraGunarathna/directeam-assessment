variable "name" {
  description = "Name prefix for the VPC and related resources."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "azs" {
  description = "Availability Zones to spread subnets across."
  type        = list(string)
}

variable "cluster_name" {
  description = "Cluster name used as the karpenter.sh/discovery tag value on private subnets."
  type        = string
}

variable "single_nat_gateway" {
  description = "Use a single NAT gateway (cheaper) instead of one per AZ."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags applied to all network resources."
  type        = map(string)
  default     = {}
}
