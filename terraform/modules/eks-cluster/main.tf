module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.34"

  cluster_name    = var.cluster_name
  cluster_version = var.cluster_version

  # Public endpoint so kubectl/helm from the workstation can reach the API.
  cluster_endpoint_public_access = true

  # Grant the identity running Terraform cluster-admin via an access entry.
  enable_cluster_creator_admin_permissions = true
  authentication_mode                      = "API_AND_CONFIG_MAP"

  vpc_id                   = var.vpc_id
  subnet_ids               = var.subnet_ids
  control_plane_subnet_ids = var.subnet_ids

  cluster_addons = {
    coredns                = {}
    eks-pod-identity-agent = {}
    kube-proxy             = {}
    vpc-cni                = {}
  }

  # Bootstrap node group: hosts Karpenter, CoreDNS, and the ALB controller
  # until Karpenter provisions application capacity.
  eks_managed_node_groups = {
    bootstrap = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.bootstrap_instance_types
      capacity_type  = var.bootstrap_capacity_type # SPOT by default for cost

      min_size     = var.bootstrap_min_size
      max_size     = var.bootstrap_max_size
      desired_size = var.bootstrap_desired_size

      # IMDSv2 required org-wide.
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 2
      }

      labels = {
        role = "bootstrap"
      }
    }
  }

  # Tag the node security group so Karpenter's EC2NodeClass can discover it.
  node_security_group_tags = merge(var.tags, {
    "karpenter.sh/discovery" = var.cluster_name
  })

  tags = var.tags
}
