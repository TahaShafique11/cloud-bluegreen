# ECS on Fargate: one cluster, four services (frontend, users, orders-blue, orders-green),
# all in PRIVATE subnets with no public IPs, reachable only through the ALB.

resource "aws_ecs_cluster" "main" {
  #checkov:skip=CKV_AWS_65:Container Insights adds per-metric CloudWatch charges; the canary relies on ALB target-group metrics, which are free. Production would enable it.
  name = "${local.name}-cluster"
}

resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${local.name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.main.arn
}

locals {
  ecs_services = {
    frontend = {
      repository = "frontend"
      task_role  = "frontend"
      env        = {}
    }
    users = {
      repository = "users"
      task_role  = "users"
      env        = {}
    }
    orders-blue = {
      repository = "orders"
      task_role  = "orders"
      env        = { COLOR = "blue", QUEUE_URL = aws_sqs_queue.orders.url }
    }
    orders-green = {
      repository = "orders"
      task_role  = "orders"
      env        = { COLOR = "green", QUEUE_URL = aws_sqs_queue.orders.url }
    }
  }
}

resource "aws_ecs_task_definition" "this" {
  for_each = local.ecs_services

  family                   = "${local.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory

  # Two roles (Week 3 least privilege): the execution role lets ECS pull the image and write
  # logs; the task role is what the app itself may do (nothing, except orders -> SQS).
  execution_role_arn = local.execution_role_arn
  task_role_arn      = local.task_role_arns[each.value.task_role]

  # Graviton: ~20% cheaper than x86, and images build natively on an Apple Silicon Mac.
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = "app" # same container name in every service; the deploy scripts rely on it
    image     = "${aws_ecr_repository.this[each.value.repository].repository_url}:${var.image_tag}"
    essential = true

    portMappings = [{ containerPort = 8000, protocol = "tcp" }]

    environment = [for k, v in each.value.env : { name = k, value = v }]

    readonlyRootFilesystem = true # gunicorn writes only to /dev/shm (see the Dockerfiles)

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.ecs.name
        awslogs-region        = local.region
        awslogs-stream-prefix = each.key
      }
    }
  }])
}

resource "aws_ecs_service" "this" {
  for_each = local.ecs_services

  name             = "${local.name}-${each.key}"
  cluster          = aws_ecs_cluster.main.id
  task_definition  = aws_ecs_task_definition.this[each.key].arn
  desired_count    = var.desired_count
  launch_type      = "FARGATE"
  platform_version = "LATEST"

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.services.id]
    assign_public_ip = false # private subnets; outbound goes through the NAT
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.this[each.key].arn
    container_name   = "app"
    container_port   = 8000
  }

  # Roll back automatically if new tasks keep failing to start or to pass health checks.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = 30

  enable_ecs_managed_tags = true
  propagate_tags          = "SERVICE"

  # The pipeline registers new task definition revisions (new image tags). Without this,
  # the next `terraform apply` would roll every service back to the `initial` image.
  lifecycle {
    ignore_changes = [task_definition]
  }

  # A target group must be attached to the ALB (via a listener or rule) before a service can use it.
  depends_on = [
    aws_lb_listener.http,
    aws_lb_listener_rule.orders_test,
    aws_lb_listener_rule.orders_weighted,
    aws_lb_listener_rule.users,
  ]
}
