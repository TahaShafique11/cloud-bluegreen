variable "project_name" {
  description = "Prefix for every resource name, e.g. cc-taha. Short, because ALB/target group names max out at 32 characters."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,14}$", var.project_name))
    error_message = "project_name must be 2-15 characters: lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "us-east-1"
}

variable "github_repo" {
  description = "GitHub repository allowed to assume the deploy role, as owner/name (e.g. someone/cloud-bluegreen)."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repo))
    error_message = "github_repo must look like owner/name."
  }
}

variable "github_oidc_subject_prefix" {
  description = <<-EOT
    The `sub` prefix GitHub puts in this repo's OIDC tokens. Leave empty for the classic format
    "repo:<owner>/<repo>". Newer repos use GitHub's immutable format, which adds the permanent
    numeric owner/repo IDs ("repo:<owner>@<owner_id>/<repo>@<repo_id>"); read it with
    `gh api repos/<owner>/<repo>/actions/oidc/customization/sub` (field sub_claim_prefix).
  EOT
  type        = string
  default     = ""

  validation {
    condition     = var.github_oidc_subject_prefix == "" || can(regex("^repo:[^:*]+$", var.github_oidc_subject_prefix))
    error_message = "github_oidc_subject_prefix must look like repo:<owner>[@id]/<repo>[@id] with no wildcards."
  }
}

variable "lab_role_arn" {
  description = "AWS Academy Learner Lab only: ARN of the pre-made LabRole. When set, no IAM roles or OIDC provider are created and this role is used everywhere."
  type        = string
  default     = ""
}

variable "admin_username" {
  description = "Username of the shop's one admin. Set it in terraform.tfvars (gitignored). Never saved to the state."
  type        = string
  ephemeral   = true
  sensitive   = true

  validation {
    condition     = length(var.admin_username) >= 3
    error_message = "admin_username must have at least 3 characters."
  }
}

variable "admin_password" {
  description = "Password of the shop's one admin. Set it in terraform.tfvars (gitignored). Never saved to the state."
  type        = string
  ephemeral   = true
  sensitive   = true

  validation {
    condition     = length(var.admin_password) >= 8
    error_message = "admin_password must have at least 8 characters."
  }
}

variable "login_secrets_version" {
  description = "Terraform can't see changes to write-only values. After changing the admin login, raise this by 1, apply, and restart the services. It also renews the session key, which logs everyone out."
  type        = number
  default     = 1
}

variable "availability_zones" {
  description = "Exactly two AZ names. Defaults are us-east-1a/b (use1-az1/az2 in this account), both of which support Fargate. Change these if you change region."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]

  validation {
    condition     = length(var.availability_zones) == 2
    error_message = "Provide exactly two availability zones."
  }
}

variable "vpc_cidr" {
  description = "CIDR block of the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "image_tag" {
  description = "Image tag used by the task definitions Terraform creates. After the first deploy the pipeline registers new revisions (ECS services ignore task_definition changes)."
  type        = string
  default     = "initial"
}

variable "desired_count" {
  description = "Tasks per ECS service. 1 keeps the demo cheap; the data is in DynamoDB, so more tasks would work too."
  type        = number
  default     = 1
}

variable "task_cpu" {
  description = "Fargate task CPU units (256 = 0.25 vCPU)."
  type        = number
  default     = 256
}

variable "task_memory" {
  description = "Fargate task memory in MiB."
  type        = number
  default     = 512
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention. 365 days satisfies Checkov CKV_AWS_338; the cost is negligible because the stack is destroyed after the demo."
  type        = number
  default     = 365
}
