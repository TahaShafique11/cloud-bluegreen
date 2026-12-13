output "alb_dns_name" {
  description = "Public DNS name of the ALB."
  value       = aws_lb.main.dns_name
}

output "app_url" {
  description = "Open this in a browser."
  value       = "http://${aws_lb.main.dns_name}"
}

output "github_deploy_role_arn" {
  description = "Put this in the GitHub secret AWS_ROLE_ARN (personal account / OIDC mode)."
  value       = local.github_deploy_role_arn
}

output "ecr_repository_urls" {
  description = "ECR repository URL per service."
  value       = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}

output "cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "receipts_bucket" {
  value = aws_s3_bucket.receipts.bucket
}

output "orders_queue_url" {
  value = aws_sqs_queue.orders.url
}

output "ssm_prefix" {
  description = "Where the pipeline reads its parameters."
  value       = "/${local.name}/"
}
