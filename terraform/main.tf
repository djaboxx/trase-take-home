data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  # /20 private subnets (nodes + pods) and /24 public subnets (NAT, load balancers).
  private_subnets = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, 200 + i)]

  tags = merge(var.tags, {
    Project   = "trase-take-home"
    Cluster   = var.cluster_name
    ManagedBy = "terraform"
  })
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.16"

  name = var.cluster_name
  cidr = var.vpc_cidr

  azs             = local.azs
  private_subnets = local.private_subnets
  public_subnets  = local.public_subnets

  # One shared NAT keeps the sandbox cheap; production would use one per AZ.
  enable_nat_gateway = true
  single_nat_gateway = true

  enable_dns_hostnames = true
  enable_dns_support   = true

  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = { "kubernetes.io/role/internal-elb" = 1 }

  tags = local.tags
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.31"

  cluster_name    = var.cluster_name
  cluster_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # API reachable only from the caller-supplied CIDRs; nodes use the private path.
  cluster_endpoint_public_access       = true
  cluster_endpoint_public_access_cidrs = var.api_allowed_cidrs
  cluster_endpoint_private_access      = true

  # Access entries (not aws-auth ConfigMap). The identity running Terraform becomes
  # cluster admin; add further principals via access_entries when needed.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

  cluster_enabled_log_types = ["api", "audit", "authenticator"]

  # The EKS metrics-server add-on listens on 10251, which the module's recommended node
  # security group rules do not open (they cover 4443). Without it the control plane cannot
  # reach the metrics API and the HPA reports FailedGetResourceMetric.
  node_security_group_additional_rules = {
    ingress_cluster_10251_metrics_server = {
      description                   = "Cluster API to metrics-server add-on 10251/tcp"
      protocol                      = "tcp"
      from_port                     = 10251
      to_port                       = 10251
      type                          = "ingress"
      source_cluster_security_group = true
    }
  }

  cluster_addons = {
    coredns    = {}
    kube-proxy = {}
    vpc-cni = {
      before_compute = true
      # Turns on the VPC CNI network policy agent so NetworkPolicy objects are enforced.
      configuration_values = jsonencode({
        enableNetworkPolicy = "true"
      })
    }
    # Provides the metrics.k8s.io API that the HorizontalPodAutoscaler reads.
    metrics-server = {}
  }

  eks_managed_node_groups = {
    default = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.node_instance_types
      capacity_type  = var.node_capacity_type

      min_size     = var.node_min_size
      max_size     = var.node_max_size
      desired_size = var.node_desired_size

      # IMDSv2 only, with hop limit 1 so pods cannot reach the node role credentials.
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }
    }
  }

  tags = local.tags
}

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version

  # Wait for the CRDs/controllers so the Application release below can install.
  wait    = true
  timeout = 600

  values = [yamlencode({
    global = { domain = "argocd.local" }
    configs = {
      params = { "server.insecure" = true } # UI is reached via port-forward only
    }
    server = { service = { type = "ClusterIP" } }
  })]

  depends_on = [module.eks]
}

# Registers the demo app as an Argo CD Application tracking ./gitops/workloads/demo-app.
# Everything after this point is reconciled from Git.
resource "helm_release" "argocd_apps" {
  name       = "argocd-apps"
  namespace  = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version

  values = [yamlencode({
    applications = {
      demo-app = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = var.gitops_repo_url
          targetRevision = var.gitops_revision
          path           = "gitops/workloads/demo-app"
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = "demo"
        }
        syncPolicy = {
          automated   = { prune = true, selfHeal = true }
          syncOptions = ["CreateNamespace=true"]
        }
      }
    }
  })]

  depends_on = [helm_release.argocd]
}
