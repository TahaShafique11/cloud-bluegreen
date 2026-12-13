# Week 3 (IAM): least privilege, one role per job, no "*:*" anywhere.
#
#   ecs-execution  -> ECS agent: pull our 3 images, write to our log group
#   task-frontend  -> the frontend app: no AWS permissions at all
#   task-users     -> the users app:    no AWS permissions at all
#   task-orders    -> the orders app:   sqs:SendMessage to our queue only (+ the KMS key it is encrypted with)
#   notify-lambda  -> the Lambda:       read our queue, WRITE-ONLY to receipts/ in our bucket
#   flow-logs      -> VPC Flow Logs:    write to the flow-log group only
#   github-deploy  -> GitHub Actions (OIDC, main branch of one repo only): push images, deploy, shift weights
#
# Learner Lab fallback: when var.lab_role_arn is set, none of this is created and LabRole is used.

locals {
  ecs_task_roles = local.create_iam ? toset(["frontend", "users", "orders"]) : toset([])

  execution_role_arn = local.create_iam ? aws_iam_role.ecs_execution[0].arn : var.lab_role_arn
  task_role_arns = {
    for r in ["frontend", "users", "orders"] : r => (local.create_iam ? aws_iam_role.ecs_task[r].arn : var.lab_role_arn)
  }
  lambda_role_arn        = local.create_iam ? aws_iam_role.notify_lambda[0].arn : var.lab_role_arn
  flow_logs_role_arn     = local.create_iam ? aws_iam_role.flow_logs[0].arn : var.lab_role_arn
  github_deploy_role_arn = local.create_iam ? aws_iam_role.github_deploy[0].arn : var.lab_role_arn

  # Immutable format (with numeric IDs) when given, otherwise the classic "repo:<owner>/<repo>".
  github_sub_prefix = var.github_oidc_subject_prefix != "" ? var.github_oidc_subject_prefix : "repo:${var.github_repo}"
}

# ---------------------------------------------------------------------------
# Trust policies (who may assume each role). aws:SourceAccount blocks the
# "confused deputy" problem: only services acting for THIS account.
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "trust_ecs_tasks" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

data "aws_iam_policy_document" "trust_lambda" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

data "aws_iam_policy_document" "trust_flow_logs" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

# ---------------------------------------------------------------------------
# ECS execution role (used by the ECS agent, not by the app)
# ---------------------------------------------------------------------------
resource "aws_iam_role" "ecs_execution" {
  count              = local.create_iam ? 1 : 0
  name               = "${local.name}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.trust_ecs_tasks.json
}

data "aws_iam_policy_document" "ecs_execution" {
  statement {
    sid       = "EcrAuthTokenNotResourceScopable"
    actions   = ["ecr:GetAuthorizationToken"] # this API does not support resource-level permissions
    resources = ["*"]
  }

  statement {
    sid       = "PullOurImagesOnly"
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = [for r in aws_ecr_repository.this : r.arn]
  }

  statement {
    sid       = "WriteOurLogGroupOnly"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.ecs.arn}:*"]
  }
}

resource "aws_iam_role_policy" "ecs_execution" {
  count  = local.create_iam ? 1 : 0
  name   = "pull-images-write-logs"
  role   = aws_iam_role.ecs_execution[0].id
  policy = data.aws_iam_policy_document.ecs_execution.json
}

# ---------------------------------------------------------------------------
# ECS task roles (what the application code may do). No credentials ever live
# in the image or the environment: the SDK gets short-lived ones from this role.
# ---------------------------------------------------------------------------
resource "aws_iam_role" "ecs_task" {
  for_each           = local.ecs_task_roles
  name               = "${local.name}-task-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.trust_ecs_tasks.json
}

data "aws_iam_policy_document" "task_orders" {
  statement {
    sid       = "SendToOrdersQueueOnly"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.orders.arn]
  }

  statement {
    sid       = "UseKeyForEncryptedQueue"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [aws_kms_key.main.arn]
  }
}

resource "aws_iam_role_policy" "task_orders" {
  count  = local.create_iam ? 1 : 0
  name   = "send-orders-to-sqs"
  role   = aws_iam_role.ecs_task["orders"].id
  policy = data.aws_iam_policy_document.task_orders.json
}

# ---------------------------------------------------------------------------
# Lambda notifier role (Week 7): consume the queue, write receipts, nothing else.
# Write-only on S3: it cannot read, list or delete receipts.
# ---------------------------------------------------------------------------
resource "aws_iam_role" "notify_lambda" {
  count              = local.create_iam ? 1 : 0
  name               = "${local.name}-notify-lambda"
  assume_role_policy = data.aws_iam_policy_document.trust_lambda.json
}

data "aws_iam_policy_document" "notify_lambda" {
  statement {
    sid       = "ConsumeOrdersQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.orders.arn]
  }

  statement {
    sid       = "WriteReceiptsOnly"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.receipts.arn}/receipts/*"]
  }

  statement {
    sid       = "UseKeyForQueueBucketAndEnv"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.main.arn]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.notify.arn}:*"]
  }
}

resource "aws_iam_role_policy" "notify_lambda" {
  count  = local.create_iam ? 1 : 0
  name   = "queue-to-receipts"
  role   = aws_iam_role.notify_lambda[0].id
  policy = data.aws_iam_policy_document.notify_lambda.json
}

# ---------------------------------------------------------------------------
# VPC Flow Logs role
# ---------------------------------------------------------------------------
resource "aws_iam_role" "flow_logs" {
  count              = local.create_iam ? 1 : 0
  name               = "${local.name}-flow-logs"
  assume_role_policy = data.aws_iam_policy_document.trust_flow_logs.json
}

data "aws_iam_policy_document" "flow_logs" {
  statement {
    actions = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams", "logs:DescribeLogGroups"]
    resources = [
      aws_cloudwatch_log_group.flow_logs.arn,
      "${aws_cloudwatch_log_group.flow_logs.arn}:*",
    ]
  }
}

resource "aws_iam_role_policy" "flow_logs" {
  count  = local.create_iam ? 1 : 0
  name   = "write-flow-logs"
  role   = aws_iam_role.flow_logs[0].id
  policy = data.aws_iam_policy_document.flow_logs.json
}

# ---------------------------------------------------------------------------
# GitHub Actions -> AWS via OIDC: no long-lived access keys stored in GitHub.
# Trusted ONLY for pushes to main of one repository.
# ---------------------------------------------------------------------------
resource "aws_iam_openid_connect_provider" "github" {
  count          = local.create_iam ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "trust_github" {
  count = local.create_iam ? 1 : 0

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github[0].arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${local.github_sub_prefix}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "github_deploy" {
  count                = local.create_iam ? 1 : 0
  name                 = "${local.name}-github-deploy"
  assume_role_policy   = data.aws_iam_policy_document.trust_github[0].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "github_deploy" {
  # --- APIs that AWS does not allow to be scoped to a resource ARN ---
  statement {
    sid = "NotResourceScopableApis"
    actions = [
      "ecr:GetAuthorizationToken",
      "ecs:RegisterTaskDefinition",
      "ecs:DescribeTaskDefinition",
      "elasticloadbalancing:DescribeRules",
      "elasticloadbalancing:DescribeTargetHealth",
      "cloudwatch:GetMetricStatistics",
    ]
    resources = ["*"]
  }

  # --- Everything else is pinned to our own resources ---
  statement {
    sid = "PushToOurRepositories"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:DescribeImages",
    ]
    resources = [for r in aws_ecr_repository.this : r.arn]
  }

  statement {
    sid       = "DeployOurServices"
    actions   = ["ecs:UpdateService", "ecs:DescribeServices"]
    resources = [for s in aws_ecs_service.this : s.id] # service ARNs
  }

  statement {
    sid       = "PassOnlyOurTaskRolesToEcs"
    actions   = ["iam:PassRole"]
    resources = distinct(concat([local.execution_role_arn], values(local.task_role_arns)))

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid       = "ShiftWeightsOnTheOrdersRuleOnly"
    actions   = ["elasticloadbalancing:ModifyRule"]
    resources = [aws_lb_listener_rule.orders_weighted.arn]
  }

  statement {
    sid       = "ReadPipelineParameters"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["arn:aws:ssm:${local.region}:${local.account_id}:parameter/${local.name}/*"]
  }
}

resource "aws_iam_role_policy" "github_deploy" {
  count  = local.create_iam ? 1 : 0
  name   = "deploy-pipeline"
  role   = aws_iam_role.github_deploy[0].id
  policy = data.aws_iam_policy_document.github_deploy.json
}
