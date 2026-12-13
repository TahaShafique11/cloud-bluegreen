# Week 7 (serverless, event-driven): orders -> SQS -> Lambda (notify) -> receipt JSON in S3.
# Week 4 (S3): the receipts bucket is private, Block Public Access on, encrypted, versioned.

# ---------------------------------------------------------------------------
# SQS: the queue decouples orders from the notifier. Poison messages go to a DLQ.
# ---------------------------------------------------------------------------
resource "aws_sqs_queue" "orders_dlq" {
  name                      = "${local.name}-orders-dlq"
  message_retention_seconds = 1209600 # 14 days to inspect failures
  kms_master_key_id         = aws_kms_key.main.arn
}

resource "aws_sqs_queue" "orders" {
  name                       = "${local.name}-orders"
  visibility_timeout_seconds = 60 # 6x the Lambda timeout, as AWS recommends for SQS triggers
  kms_master_key_id          = aws_kms_key.main.arn

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.orders_dlq.arn
    maxReceiveCount     = 3
  })
}

# ---------------------------------------------------------------------------
# S3 receipts bucket
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "receipts" {
  #checkov:skip=CKV_AWS_18:Server access logging needs a second log bucket (which would itself need logging); not needed for demo receipts. Production would enable it.
  #checkov:skip=CKV_AWS_144:Cross-region replication doubles cost and is not needed for demo receipts.
  #checkov:skip=CKV2_AWS_62:No consumer needs S3 event notifications; receipts are the end of the flow.
  bucket        = "${local.name}-receipts-${local.account_id}" # account id keeps the global name unique
  force_destroy = true                                         # allow `terraform destroy` to remove receipts
}

resource "aws_s3_bucket_public_access_block" "receipts" {
  bucket                  = aws_s3_bucket.receipts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "receipts" {
  bucket = aws_s3_bucket.receipts.id
  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs disabled; access is IAM-only
  }
}

resource "aws_s3_bucket_versioning" "receipts" {
  bucket = aws_s3_bucket.receipts.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "receipts" {
  bucket = aws_s3_bucket.receipts.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.main.arn
    }
    bucket_key_enabled = true # fewer KMS calls = lower cost
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "receipts" {
  bucket = aws_s3_bucket.receipts.id

  rule {
    id     = "tidy-up"
    status = "Enabled"
    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  depends_on = [aws_s3_bucket_versioning.receipts]
}

# Refuse any request that is not over HTTPS.
resource "aws_s3_bucket_policy" "receipts" {
  bucket = aws_s3_bucket.receipts.id
  policy = data.aws_iam_policy_document.receipts_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.receipts]
}

data "aws_iam_policy_document" "receipts_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.receipts.arn, "${aws_s3_bucket.receipts.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

# ---------------------------------------------------------------------------
# Lambda notifier
# ---------------------------------------------------------------------------
data "archive_file" "notify" {
  type        = "zip"
  source_dir  = "${path.module}/../lambda/notify"
  output_path = "${path.module}/build/notify.zip"
}

resource "aws_cloudwatch_log_group" "notify" {
  name              = "/aws/lambda/${local.name}-notify"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.main.arn
}

resource "aws_lambda_function" "notify" {
  #checkov:skip=CKV_AWS_117:The function only calls SQS and S3 public endpoints and touches no VPC resources; putting it in the VPC would add NAT traffic and ENI cold starts for no security gain.
  #checkov:skip=CKV_AWS_116:A function-level DLQ only applies to asynchronous invokes; this function is invoked by an SQS event source mapping, so failures go to the queue's own DLQ (redrive_policy above).
  #checkov:skip=CKV_AWS_115:The account's total Lambda concurrency is 10 (new-account limit) and AWS requires 10 to stay unreserved, so reserved concurrency cannot be set.
  #checkov:skip=CKV_AWS_272:Code signing needs AWS Signer profiles; the zip is built from reviewed code in this repo by Terraform.
  #checkov:skip=CKV_AWS_50:X-Ray tracing is not needed for a single-step notifier; CloudWatch Logs are enough.
  function_name    = "${local.name}-notify"
  role             = local.lambda_role_arn
  runtime          = "python3.12"
  handler          = "handler.handler"
  architectures    = ["arm64"]
  timeout          = 10
  memory_size      = 128
  filename         = data.archive_file.notify.output_path
  source_code_hash = data.archive_file.notify.output_base64sha256

  kms_key_arn = aws_kms_key.main.arn # encrypt environment variables with our key

  environment {
    variables = {
      BUCKET_NAME = aws_s3_bucket.receipts.bucket
    }
  }

  depends_on = [aws_cloudwatch_log_group.notify]
}

resource "aws_lambda_event_source_mapping" "orders_to_notify" {
  event_source_arn        = aws_sqs_queue.orders.arn
  function_name           = aws_lambda_function.notify.arn
  batch_size              = 10
  function_response_types = ["ReportBatchItemFailures"] # retry only the failed messages
}
