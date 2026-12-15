# Week 6/9 (ALB/HA): internet-facing ALB in 2 public subnets, one target group per service
# copy, /health checks, and path routing. The ALB does NOT strip prefixes.
#
#   priority 10  /api/orders* + header X-Target: blue  -> orders-blue   (test rule)
#   priority 11  /api/orders* + header X-Target: green -> orders-green  (test rule)
#   priority 20  /api/orders*                          -> weighted: blue 100 / green 0
#   priority 30  /api/users*                           -> users
#   priority 40  /api/products*                        -> products
#   priority 50  /api/receipts*                        -> receipts
#   default                                            -> frontend

resource "aws_lb" "main" {
  #checkov:skip=CKV_AWS_91:ALB access logs need a separate log bucket (SSE-S3 only); the canary uses CloudWatch ALB metrics instead. Production would enable them.
  #checkov:skip=CKV_AWS_150:Deletion protection is off on purpose so `terraform destroy` can remove the demo stack and stop the hourly cost.
  #checkov:skip=CKV2_AWS_28:A WAF costs extra and is out of scope for the demo; listed under "what production would add".
  #checkov:skip=CKV2_AWS_20:Redirecting HTTP to HTTPS needs an HTTPS listener and an ACM certificate (no domain in this demo). Production would add both.
  name               = "${local.name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  drop_invalid_header_fields = true
}

locals {
  # One target group per service copy. Orders has two copies (blue/green) behind the same path.
  target_groups = {
    frontend     = "/health"
    users        = "/api/users/health"
    products     = "/api/products/health"
    receipts     = "/api/receipts/health"
    orders-blue  = "/api/orders/health"
    orders-green = "/api/orders/health"
  }
}

resource "aws_lb_target_group" "this" {
  #checkov:skip=CKV_AWS_378:ALB-to-task traffic never leaves the private subnets; once HTTPS is added, TLS would terminate at the ALB. End-to-end TLS is a production option.
  for_each = local.target_groups

  name        = "${local.name}-${each.key}"
  port        = 8000
  protocol    = "HTTP"
  target_type = "ip" # Fargate awsvpc tasks register by IP
  vpc_id      = aws_vpc.main.id

  deregistration_delay = 30 # drain old tasks quickly during deploys

  health_check {
    path                = each.value
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  #checkov:skip=CKV_AWS_2:HTTP only: there is no domain or ACM certificate in this demo. Production would add an HTTPS listener with ACM.
  #checkov:skip=CKV_AWS_103:TLS policy only applies to HTTPS listeners; see CKV_AWS_2.
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this["frontend"].arn
  }
}

# Test rules: reach one orders copy directly (used by the pipeline's smoke test of the idle copy).
resource "aws_lb_listener_rule" "orders_test" {
  for_each = { blue = 10, green = 11 }

  listener_arn = aws_lb_listener.http.arn
  priority     = each.value

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this["orders-${each.key}"].arn
  }

  condition {
    path_pattern {
      values = ["/api/orders*"]
    }
  }

  condition {
    http_header {
      http_header_name = "X-Target"
      values           = [each.key]
    }
  }
}

# The weighted rule the pipeline shifts during a canary (10 -> 50 -> 100).
resource "aws_lb_listener_rule" "orders_weighted" {
  listener_arn = aws_lb_listener.http.arn
  priority     = 20

  action {
    type = "forward"

    forward {
      target_group {
        arn    = aws_lb_target_group.this["orders-blue"].arn
        weight = 100
      }

      target_group {
        arn    = aws_lb_target_group.this["orders-green"].arn
        weight = 0
      }

      stickiness {
        enabled  = false
        duration = 1
      }
    }
  }

  condition {
    path_pattern {
      values = ["/api/orders*"]
    }
  }

  # Lab 10 (drift): the pipeline owns the weights after the first apply. Without this,
  # every `terraform plan` would try to put traffic back to blue 100 / green 0.
  lifecycle {
    ignore_changes = [action]
  }
}

# Services with one copy: a plain path rule each.
resource "aws_lb_listener_rule" "service" {
  for_each = { users = 30, products = 40, receipts = 50 }

  listener_arn = aws_lb_listener.http.arn
  priority     = each.value

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this[each.key].arn
  }

  condition {
    path_pattern {
      values = ["/api/${each.key}*"]
    }
  }
}
