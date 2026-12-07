variables {
  gitops_repo_url   = "https://example.com/repo.git"
  api_allowed_cidrs = ["203.0.113.10/32"]
}

mock_provider "aws" {}
mock_provider "helm" {}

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
