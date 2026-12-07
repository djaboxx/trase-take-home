variables {
  gitops_repo_url   = "https://example.com/repo.git"
  api_allowed_cidrs = ["203.0.113.10/32"]
}

# Only the variable validation rules are under test, so the community modules are stubbed out
# instead of being planned against mocked AWS data sources.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-west-2a", "us-west-2b", "us-west-2c"]
    }
  }
}
mock_provider "helm" {}

override_module {
  target = module.vpc
  outputs = {
    vpc_id          = "vpc-00000000"
    private_subnets = ["subnet-00000001", "subnet-00000002"]
    public_subnets  = ["subnet-00000003", "subnet-00000004"]
  }
}

override_module {
  target = module.eks
  outputs = {
    cluster_name                       = "test"
    cluster_endpoint                   = "https://example.com"
    cluster_certificate_authority_data = "dGVzdA=="
  }
}

run "rejects_open_api_cidr" {
  command = plan
  variables {
    api_allowed_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.api_allowed_cidrs]
}

run "rejects_single_az" {
  command = plan
  variables {
    az_count = 1
  }
  expect_failures = [var.az_count]
}

run "rejects_bad_cluster_name" {
  command = plan
  variables {
    cluster_name = "Bad_Name"
  }
  expect_failures = [var.cluster_name]
}

run "rejects_bad_capacity_type" {
  command = plan
  variables {
    node_capacity_type = "RESERVED"
  }
  expect_failures = [var.node_capacity_type]
}
