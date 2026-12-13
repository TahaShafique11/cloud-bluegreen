# Pipeline <-> infra hand-off: Terraform publishes the values the pipeline needs to SSM
# Parameter Store under /<project>/... The pipeline reads them with `aws ssm get-parameter`
# and never runs `terraform apply` (so it never needs near-admin permissions).

locals {
  ssm_parameters = {
    "cluster_name"               = aws_ecs_cluster.main.name
    "services/frontend"          = aws_ecs_service.this["frontend"].name
    "services/users"             = aws_ecs_service.this["users"].name
    "services/orders-blue"       = aws_ecs_service.this["orders-blue"].name
    "services/orders-green"      = aws_ecs_service.this["orders-green"].name
    "orders/rule_arn"            = aws_lb_listener_rule.orders_weighted.arn
    "orders/blue_tg_arn"         = aws_lb_target_group.this["orders-blue"].arn
    "orders/green_tg_arn"        = aws_lb_target_group.this["orders-green"].arn
    "orders/blue_tg_arn_suffix"  = aws_lb_target_group.this["orders-blue"].arn_suffix
    "orders/green_tg_arn_suffix" = aws_lb_target_group.this["orders-green"].arn_suffix
    "alb/arn_suffix"             = aws_lb.main.arn_suffix
    "alb/dns_name"               = aws_lb.main.dns_name
    "ecr/frontend"               = aws_ecr_repository.this["frontend"].repository_url
    "ecr/users"                  = aws_ecr_repository.this["users"].repository_url
    "ecr/orders"                 = aws_ecr_repository.this["orders"].repository_url
  }
}

resource "aws_ssm_parameter" "pipeline" {
  #checkov:skip=CKV2_AWS_34:These are non-secret identifiers (names, ARNs, DNS names), so plain String is correct; nothing confidential is stored.
  for_each = local.ssm_parameters

  name  = "/${local.name}/${each.key}"
  type  = "String"
  value = each.value
}
