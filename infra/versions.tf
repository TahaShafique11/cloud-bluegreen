# Lab 10 (Terraform): all infrastructure is code. State lives in S3 (see backend.hcl.example).
terraform {
  required_version = ">= 1.11" # 1.10: S3 lockfile (use_lockfile); 1.11: write-only arguments (secrets.tf)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.8"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }

  # Partial configuration: bucket, key, region, use_lockfile come from backend.hcl
  # (gitignored) via `terraform init -backend-config=backend.hcl`.
  # CI runs `terraform init -backend=false`, so it never touches state.
  backend "s3" {}
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.project_name
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Pin the AZs by name (Checkov CKV_AWS_394): a closed, deterministic set that cannot
# silently grow when AWS adds a zone. The data source also proves both names exist.
data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "zone-name"
    values = var.availability_zones
  }
}

locals {
  name       = var.project_name
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  azs        = sort(data.aws_availability_zones.available.names)

  # AWS Academy Learner Lab fallback: if lab_role_arn is set we cannot create IAM,
  # so every role below is replaced by that single pre-made role.
  create_iam = var.lab_role_arn == ""
}
