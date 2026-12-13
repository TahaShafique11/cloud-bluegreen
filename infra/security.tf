# Week 6/9 (ALB/HA): security groups that reference security groups.
#   alb-sg:      port 80 from the internet; can only talk to services-sg on 8000
#   services-sg: port 8000 ONLY from alb-sg; outbound HTTPS (ECR, SQS, CloudWatch) via the NAT

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb-sg"
  description = "Public entry point: HTTP from the internet to the ALB"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-alb-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  #checkov:skip=CKV_AWS_260:The ALB is the intended public entry point, so port 80 must be open to the internet. HTTPS needs a domain + ACM certificate, which this demo does not have.
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from anywhere (ALB is the public entry point)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_services" {
  security_group_id            = aws_security_group.alb.id
  description                  = "ALB forwards to the services and health-checks them on 8000"
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
  referenced_security_group_id = aws_security_group.services.id
}

resource "aws_security_group" "services" {
  name        = "${local.name}-services-sg"
  description = "ECS tasks: reachable only from the ALB security group"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-services-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "services_from_alb" {
  security_group_id            = aws_security_group.services.id
  description                  = "App port, only from the ALB security group"
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_egress_rule" "services_https_out" {
  security_group_id = aws_security_group.services.id
  description       = "HTTPS out through the NAT: ECR image pulls, SQS, CloudWatch Logs"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# One customer-managed KMS key (rotation on) encrypts the receipts bucket, the SQS queues,
# the ECR repositories, the Lambda environment and every CloudWatch log group.
resource "aws_kms_key" "main" {
  description             = "${local.name} encryption key (S3, SQS, ECR, CloudWatch Logs, Lambda env)"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = data.aws_iam_policy_document.kms.json
}

resource "aws_kms_alias" "main" {
  name          = "alias/${local.name}"
  target_key_id = aws_kms_key.main.key_id
}

data "aws_iam_policy_document" "kms" {
  #checkov:skip=CKV_AWS_109:This is a KMS key policy, not an IAM policy: Resource "*" means "this key only". The root statement is the AWS-documented default that delegates access control to IAM.
  #checkov:skip=CKV_AWS_111:Same as CKV_AWS_109: in a key policy, Resource "*" is scoped to the key itself.
  #checkov:skip=CKV_AWS_356:Same as CKV_AWS_109: key policies must use Resource "*" (it refers to the key the policy is attached to).
  # Standard first statement: lets IAM policies in this account grant use of the key.
  # In a key policy, Resource "*" means "this key" only.
  statement {
    sid       = "EnableIamPolicies"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }

  # CloudWatch Logs encrypts our log groups with this key, and only our log groups.
  statement {
    sid       = "AllowCloudWatchLogsForProjectLogGroups"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values = [
        "arn:aws:logs:${local.region}:${local.account_id}:log-group:/ecs/${local.name}",
        "arn:aws:logs:${local.region}:${local.account_id}:log-group:/aws/lambda/${local.name}-*",
        "arn:aws:logs:${local.region}:${local.account_id}:log-group:/vpc/${local.name}/*",
      ]
    }
  }
}

# DEMO ONLY (Phase 5 security gate): an insecure rule that Checkov must block.
resource "aws_vpc_security_group_ingress_rule" "services_ssh_anywhere" {
  security_group_id = aws_security_group.services.id
  description       = "SSH from anywhere (insecure, should be blocked)"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = "0.0.0.0/0"
}
