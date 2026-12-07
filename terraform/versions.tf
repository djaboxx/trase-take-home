terraform {
  required_version = ">= 1.7.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.95"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.17"
    }
  }

  # State is intentionally not stored in Git (see .gitignore). Local state is fine
  # for a throwaway sandbox. For shared use, enable a remote backend:
  #   backend "s3" {}
  # and pass bucket/key/region with `terraform init -backend-config=...`.
}
