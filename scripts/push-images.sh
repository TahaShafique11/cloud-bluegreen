#!/usr/bin/env bash
# First manual push (Phase 3): build all five images for linux/arm64 (Fargate Graviton)
# and push them to ECR with tag TAG (default "initial"). After this, the pipeline pushes
# images tagged with the short git SHA.
#
# Usage: PROJECT_NAME=cc-taha AWS_REGION=us-east-1 scripts/push-images.sh
# ECR tags are IMMUTABLE, so a tag that already exists is skipped, not overwritten.
set -euo pipefail

PROJECT_NAME="${PROJECT_NAME:?set PROJECT_NAME, e.g. cc-taha}"
AWS_REGION="${AWS_REGION:-us-east-1}"
TAG="${TAG:-initial}"
SERVICES=(frontend users products orders receipts)

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "Logging in to ${REGISTRY} (short-lived token, no stored keys)..."
aws ecr get-login-password --region "${AWS_REGION}" \
  | docker login --username AWS --password-stdin "${REGISTRY}"

for svc in "${SERVICES[@]}"; do
  repo_name="${PROJECT_NAME}/${svc}"
  image="${REGISTRY}/${repo_name}:${TAG}"

  if aws ecr describe-images --region "${AWS_REGION}" --repository-name "${repo_name}" \
       --image-ids imageTag="${TAG}" >/dev/null 2>&1; then
    echo "== ${svc}: ${TAG} already in ECR (immutable tags), skipping."
    continue
  fi

  echo "== ${svc}: building ${image}"
  docker build \
    --platform linux/arm64 \
    --provenance=false \
    --build-arg APP_VERSION="${TAG}" \
    -t "${image}" \
    "${ROOT}/services/${svc}"

  echo "== ${svc}: pushing"
  docker push "${image}"
done

echo "Done. Images in ECR:"
for svc in "${SERVICES[@]}"; do
  # shellcheck disable=SC2016  # backticks are JMESPath literals, not shell substitution
  aws ecr describe-images --region "${AWS_REGION}" --repository-name "${PROJECT_NAME}/${svc}" \
    --query 'imageDetails[].[repositoryName, join(`,`, imageTags || `[]`), imageSizeInBytes]' --output text
done
