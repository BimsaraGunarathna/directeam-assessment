locals {
  # Three AZs for control-plane HA and node spread.
  azs = slice(data.aws_availability_zones.available.names, 0, 3)
}

module "network" {
  source = "./modules/network"

  name               = var.cluster_name
  cluster_name       = var.cluster_name
  vpc_cidr           = var.vpc_cidr
  azs                = local.azs
  single_nat_gateway = var.single_nat_gateway
  tags               = var.tags
}

module "eks_cluster" {
  source = "./modules/eks-cluster"

  cluster_name    = var.cluster_name
  cluster_version = var.cluster_version
  vpc_id          = module.network.vpc_id
  subnet_ids      = module.network.private_subnets
  tags            = var.tags
}

module "karpenter" {
  source = "./modules/karpenter"

  cluster_name     = module.eks_cluster.cluster_name
  cluster_endpoint = module.eks_cluster.cluster_endpoint
  namespace        = var.karpenter_namespace
  tags             = var.tags
}

module "alb_controller" {
  source = "./modules/alb-controller"

  cluster_name      = module.eks_cluster.cluster_name
  oidc_provider_arn = module.eks_cluster.oidc_provider_arn
  region            = var.region
  vpc_id            = module.network.vpc_id
  tags              = var.tags
}
