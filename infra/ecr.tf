# Week 8: the container image is the deploy artifact. One private ECR repository per service.
# Phase 3 applies these first (`terraform apply -target=aws_ecr_repository.this`) so the
# images exist before the ECS services start.

locals {
  repositories = toset(["frontend", "users", "products", "orders", "receipts"])
}

resource "aws_ecr_repository" "this" {
  for_each = local.repositories

  name = "${local.name}/${each.key}"

  # Tags can never be overwritten: a given tag (the git SHA) always means the same image.
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true # let `terraform destroy` remove repos that still contain images

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.main.arn
  }
}

# Keep storage (and cost) bounded: only the 15 most recent images per repository.
resource "aws_ecr_lifecycle_policy" "this" {
  for_each   = aws_ecr_repository.this
  repository = each.value.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the 15 most recent images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 15
      }
      action = { type = "expire" }
    }]
  })
}
