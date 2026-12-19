#!/usr/bin/env bash
# Rolling deploy (every service except orders): new task definition revision with the new image,
# update the ECS service, wait until stable, then PROVE the new revision is what runs
# (the circuit breaker may have rolled back) and smoke-test the health path via the ALB.
#
# Usage: PROJECT_NAME=cc-taha scripts/deploy-rolling.sh <frontend|users|products|receipts> <image-uri> <expected-version>
# Reads everything else from SSM Parameter Store (/<project>/...), written by Terraform.
set -euo pipefail

SERVICE_KEY="${1:?service key: frontend, users, products or receipts}"
IMAGE="${2:?image uri, e.g. <repo-url>:<sha>}"
EXPECTED_VERSION="${3:?expected version, e.g. the short git sha}"
PROJECT_NAME="${PROJECT_NAME:?set PROJECT_NAME}"

case "${SERVICE_KEY}" in
  frontend) HEALTH_PATH="/health" ;;
  users | products | receipts) HEALTH_PATH="/api/${SERVICE_KEY}/health" ;;
  *) echo "deploy-rolling.sh handles frontend, users, products and receipts (orders uses deploy-bluegreen.sh)" >&2; exit 2 ;;
esac

param() { aws ssm get-parameter --name "/${PROJECT_NAME}/$1" --query Parameter.Value --output text; }
log() { echo "[$(date -u +%H:%M:%S)] $*"; }

CLUSTER="$(param cluster_name)"
SERVICE="$(param "services/${SERVICE_KEY}")"
ALB_DNS="$(param alb/dns_name)"
log "Rolling deploy of ${SERVICE} -> ${IMAGE}"

# 1. Copy the service's CURRENT task definition and swap in the new image.
CURRENT_TD="$(aws ecs describe-services --cluster "${CLUSTER}" --services "${SERVICE}" \
  --query 'services[0].taskDefinition' --output text)"
log "Current task definition: ${CURRENT_TD##*/}"

TD_JSON="$(mktemp)"
trap 'rm -f "${TD_JSON}"' EXIT
aws ecs describe-task-definition --task-definition "${CURRENT_TD}" --query taskDefinition --output json \
  | jq --arg img "${IMAGE}" '
      (.containerDefinitions[] | select(.name == "app") | .image) = $img
      | del(.taskDefinitionArn, .revision, .status, .requiresAttributes, .compatibilities,
            .registeredAt, .registeredBy, .deregisteredAt)' > "${TD_JSON}"

# 2. Register the new revision and point the service at it.
NEW_TD="$(aws ecs register-task-definition --cli-input-json "file://${TD_JSON}" \
  --query 'taskDefinition.taskDefinitionArn' --output text)"
log "Registered ${NEW_TD##*/}"

aws ecs update-service --cluster "${CLUSTER}" --service "${SERVICE}" --task-definition "${NEW_TD}" >/dev/null
log "Service updated, waiting for it to become stable (up to ~10 min)..."
aws ecs wait services-stable --cluster "${CLUSTER}" --services "${SERVICE}"

# 3. "Stable" is not enough: after a circuit-breaker rollback the service is stable on the OLD
#    revision, and rolloutState flips to COMPLETED a few seconds AFTER the waiter returns.
#    Poll until the PRIMARY deployment is the new revision with rollout COMPLETED.
for attempt in $(seq 1 30); do
  read -r PRIMARY_TD ROLLOUT < <(aws ecs describe-services --cluster "${CLUSTER}" --services "${SERVICE}" \
    --query "services[0].deployments[?status=='PRIMARY'] | [0].[taskDefinition, rolloutState]" --output text)
  if [[ "${PRIMARY_TD}" != "${NEW_TD}" || "${ROLLOUT}" == "FAILED" ]]; then
    log "FAILED: primary deployment is ${PRIMARY_TD##*/} (${ROLLOUT}), expected ${NEW_TD##*/} COMPLETED."
    log "The ECS circuit breaker most likely rolled back. Check the service events and task logs."
    exit 1
  fi
  [[ "${ROLLOUT}" == "COMPLETED" ]] && break
  log "Rollout of ${NEW_TD##*/} is ${ROLLOUT} (check ${attempt}/30), waiting..."
  sleep 10
done
if [[ "${ROLLOUT}" != "COMPLETED" ]]; then
  log "FAILED: rollout of ${NEW_TD##*/} did not reach COMPLETED within 5 minutes."
  exit 1
fi
log "Primary deployment = ${NEW_TD##*/}, rollout COMPLETED"

# 4. Smoke test through the public ALB: health is 200 and reports the new version.
for attempt in $(seq 1 12); do
  BODY="$(curl -sS --max-time 5 "http://${ALB_DNS}${HEALTH_PATH}" || true)"
  VERSION="$(jq -r '.version // empty' <<<"${BODY}" 2>/dev/null || true)"
  if [[ "${VERSION}" == "${EXPECTED_VERSION}" ]]; then
    log "Smoke test passed: ${HEALTH_PATH} -> ${BODY}"
    log "${SERVICE_KEY} is now running version ${EXPECTED_VERSION}."
    exit 0
  fi
  log "Smoke test attempt ${attempt}/12: got '${BODY}', waiting..."
  sleep 5
done
log "FAILED: ${HEALTH_PATH} never reported version ${EXPECTED_VERSION}."
exit 1
