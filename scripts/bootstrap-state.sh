#!/usr/bin/env bash
# Creates the S3 bucket that holds Terraform state. Run ONCE, before the first `terraform init`.
#   - versioning on (recover an older state if something goes wrong)
#   - Block Public Access on, ACLs disabled, default encryption, HTTPS-only bucket policy
# Locking uses Terraform's native S3 lockfile (use_lockfile = true), so no DynamoDB table is needed.
#
# Usage: PROJECT_NAME=cc-taha AWS_REGION=us-east-1 scripts/bootstrap-state.sh
# Safe to re-run: it skips creation if the bucket already exists and re-applies the settings.
set -euo pipefail

PROJECT_NAME="${PROJECT_NAME:?set PROJECT_NAME, e.g. cc-taha}"
AWS_REGION="${AWS_REGION:-us-east-1}"
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
BUCKET="${STATE_BUCKET:-${PROJECT_NAME}-tfstate-${ACCOUNT_ID}}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_FILE="${SCRIPT_DIR}/../infra/backend.hcl"

echo "Account: ${ACCOUNT_ID}  Region: ${AWS_REGION}  Bucket: ${BUCKET}"

if aws s3api head-bucket --bucket "${BUCKET}" 2>/dev/null; then
  echo "Bucket already exists, re-applying settings."
else
  echo "Creating bucket..."
  if [ "${AWS_REGION}" = "us-east-1" ]; then
    # us-east-1 is the one region that must NOT be given a LocationConstraint
    aws s3api create-bucket --bucket "${BUCKET}" --region "${AWS_REGION}" >/dev/null
  else
    aws s3api create-bucket --bucket "${BUCKET}" --region "${AWS_REGION}" \
      --create-bucket-configuration "LocationConstraint=${AWS_REGION}" >/dev/null
  fi
  aws s3api wait bucket-exists --bucket "${BUCKET}"
fi

aws s3api put-public-access-block --bucket "${BUCKET}" --public-access-block-configuration \
  "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"

aws s3api put-bucket-ownership-controls --bucket "${BUCKET}" \
  --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'

aws s3api put-bucket-versioning --bucket "${BUCKET}" --versioning-configuration Status=Enabled

aws s3api put-bucket-encryption --bucket "${BUCKET}" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'

aws s3api put-bucket-policy --bucket "${BUCKET}" --policy "$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Sid": "DenyInsecureTransport",
    "Effect": "Deny",
    "Principal": "*",
    "Action": "s3:*",
    "Resource": ["arn:aws:s3:::${BUCKET}", "arn:aws:s3:::${BUCKET}/*"],
    "Condition": {"Bool": {"aws:SecureTransport": "false"}}
  }]
}
EOF
)"

if [ -f "${BACKEND_FILE}" ]; then
  echo "infra/backend.hcl already exists, leaving it unchanged."
else
  cat > "${BACKEND_FILE}" <<EOF
bucket       = "${BUCKET}"
key          = "${PROJECT_NAME}/terraform.tfstate"
region       = "${AWS_REGION}"
encrypt      = true
use_lockfile = true
EOF
  echo "Wrote infra/backend.hcl (gitignored)."
fi

echo "Done. Next: cd infra && terraform init -backend-config=backend.hcl"
