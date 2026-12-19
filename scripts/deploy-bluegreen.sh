#!/usr/bin/env bash
# Blue/green deploy with a canary traffic shift for the orders service.
#
#   1. Read SSM params; read the weighted rule to find the LIVE copy (weight 100) and the IDLE one.
#      Sign up a throwaway customer, because the canary probes need a login.
#   2. Deploy the new image to the IDLE copy only; wait until stable; confirm the new revision is
#      PRIMARY with rollout COMPLETED. If not: fail WITHOUT touching traffic.
#   3. Smoke-test the idle copy directly (header X-Target: <idle>): health 200 + expected version.
#      (Health only, on purpose: a release that is healthy but functionally broken must be caught
#      by the canary below, which uses real requests.)
#   4. Canary: idle/live = 10/90 -> 50/50 -> 100/0. At each step wait STEP_WAIT seconds, probe
#      GET /api/orders PROBES times through the normal path, and read the idle target group's
#      HTTPCode_Target_5XX_Count from CloudWatch. Any non-2xx or any 5xx -> ROLLBACK (live 100 /
#      idle 0) and exit 1.
#   5. Success: "<idle> is now LIVE (version X). <live> is standby."
#
# Usage: PROJECT_NAME=cc-taha scripts/deploy-bluegreen.sh <image-uri> <expected-version>
# Tunables: STEP_WAIT (default 60), PROBES (default 50), CANARY_STEPS (default "10 50 100").
set -euo pipefail

IMAGE="${1:?image uri, e.g. <repo-url>:<sha>}"
EXPECTED_VERSION="${2:?expected version, e.g. the short git sha}"
PROJECT_NAME="${PROJECT_NAME:?set PROJECT_NAME}"
STEP_WAIT="${STEP_WAIT:-60}"
PROBES="${PROBES:-50}"
CANARY_STEPS="${CANARY_STEPS:-10 50 100}"

param() { aws ssm get-parameter --name "/${PROJECT_NAME}/$1" --query Parameter.Value --output text; }
log() { echo "[$(date -u +%H:%M:%S)] $*"; }
# shellcheck source=scripts/probe-login.sh
source "$(dirname "${BASH_SOURCE[0]}")/probe-login.sh"

# ---------------------------------------------------------------- 1. inputs + who is live
CLUSTER="$(param cluster_name)"
RULE_ARN="$(param orders/rule_arn)"
ALB_DNS="$(param alb/dns_name)"
ALB_SUFFIX="$(param alb/arn_suffix)"
# Plain variables (no associative arrays) so this also runs on macOS's bash 3.2.
SVC_BLUE="$(param services/orders-blue)";   SVC_GREEN="$(param services/orders-green)"
TG_BLUE="$(param orders/blue_tg_arn)";      TG_GREEN="$(param orders/green_tg_arn)"
TGS_BLUE="$(param orders/blue_tg_arn_suffix)"; TGS_GREEN="$(param orders/green_tg_arn_suffix)"

weight_of() {
  aws elbv2 describe-rules --rule-arns "${RULE_ARN}" \
    --query "Rules[0].Actions[?Type=='forward'] | [0].ForwardConfig.TargetGroups[?TargetGroupArn=='$1'] | [0].Weight" \
    --output text
}
BLUE_W="$(weight_of "${TG_BLUE}")"
GREEN_W="$(weight_of "${TG_GREEN}")"
if (( BLUE_W >= GREEN_W )); then
  LIVE=blue;  IDLE=green; IDLE_SVC="${SVC_GREEN}"; IDLE_TGS="${TGS_GREEN}"
else
  LIVE=green; IDLE=blue;  IDLE_SVC="${SVC_BLUE}";  IDLE_TGS="${TGS_BLUE}"
fi
log "Current weights: blue ${BLUE_W} / green ${GREEN_W}  ->  LIVE=${LIVE}, IDLE=${IDLE}"

# Point the weighted rule at <idle weight>; live gets the rest. Blue is always listed first.
set_idle_weight() {
  local idle_w="$1" live_w=$((100 - $1)) bw gw
  if [[ "${IDLE}" == blue ]]; then bw="${idle_w}"; gw="${live_w}"; else bw="${live_w}"; gw="${idle_w}"; fi
  aws elbv2 modify-rule --rule-arn "${RULE_ARN}" --actions "$(printf \
    '[{"Type":"forward","ForwardConfig":{"TargetGroups":[{"TargetGroupArn":"%s","Weight":%d},{"TargetGroupArn":"%s","Weight":%d}],"TargetGroupStickinessConfig":{"Enabled":false}}}]' \
    "${TG_BLUE}" "${bw}" "${TG_GREEN}" "${gw}")" >/dev/null
  log "Traffic now: ${IDLE} ${idle_w}% / ${LIVE} ${live_w}%"
}

if (( BLUE_W + GREEN_W != 100 )) || { (( BLUE_W != 100 )) && (( GREEN_W != 100 )); }; then
  log "WARNING: rule was not clean (an earlier deploy was interrupted). Resetting to ${LIVE} 100 first."
  set_idle_weight 0
fi

# If anything fails or the job is cancelled during the canary, put all traffic back on LIVE.
IN_CANARY=0
TD_JSON="$(mktemp)"
COOKIES="$(mktemp)"
on_exit() {
  local rc=$?
  rm -f "${TD_JSON}" "${COOKIES}"
  if (( rc != 0 && IN_CANARY == 1 )); then
    log "Unexpected failure during the canary: ROLLBACK to ${LIVE} 100 / ${IDLE} 0"
    set_idle_weight 0 || true
  fi
}
trap on_exit EXIT
trap 'exit 130' INT TERM

if ! probe_login "http://${ALB_DNS}" "${COOKIES}" "Deploy check"; then
  log "FAILED: could not sign up a test customer, so the canary could not be checked. Nothing was deployed."
  exit 1
fi
log "Signed up a throwaway customer for the canary probes"

# ---------------------------------------------------------------- 2. deploy to the IDLE copy
log "Deploying ${IMAGE} to the IDLE copy (${IDLE_SVC}); live traffic is untouched."
CURRENT_TD="$(aws ecs describe-services --cluster "${CLUSTER}" --services "${IDLE_SVC}" \
  --query 'services[0].taskDefinition' --output text)"
aws ecs describe-task-definition --task-definition "${CURRENT_TD}" --query taskDefinition --output json \
  | jq --arg img "${IMAGE}" '
      (.containerDefinitions[] | select(.name == "app") | .image) = $img
      | del(.taskDefinitionArn, .revision, .status, .requiresAttributes, .compatibilities,
            .registeredAt, .registeredBy, .deregisteredAt)' > "${TD_JSON}"
NEW_TD="$(aws ecs register-task-definition --cli-input-json "file://${TD_JSON}" \
  --query 'taskDefinition.taskDefinitionArn' --output text)"
log "Registered ${NEW_TD##*/} (was ${CURRENT_TD##*/})"

aws ecs update-service --cluster "${CLUSTER}" --service "${IDLE_SVC}" --task-definition "${NEW_TD}" >/dev/null
log "Waiting for ${IDLE_SVC} to become stable (up to ~10 min)..."
aws ecs wait services-stable --cluster "${CLUSTER}" --services "${IDLE_SVC}"

# rolloutState flips to COMPLETED a few seconds after the waiter returns, so poll for it.
# A different PRIMARY revision means the circuit breaker rolled back.
for attempt in $(seq 1 30); do
  read -r PRIMARY_TD ROLLOUT < <(aws ecs describe-services --cluster "${CLUSTER}" --services "${IDLE_SVC}" \
    --query "services[0].deployments[?status=='PRIMARY'] | [0].[taskDefinition, rolloutState]" --output text)
  if [[ "${PRIMARY_TD}" != "${NEW_TD}" || "${ROLLOUT}" == "FAILED" ]]; then
    log "FAILED: ${IDLE} primary deployment is ${PRIMARY_TD##*/} (${ROLLOUT}), expected ${NEW_TD##*/} COMPLETED."
    log "Circuit breaker probably rolled back. Traffic was never shifted: ${LIVE} is still 100% live."
    exit 1
  fi
  [[ "${ROLLOUT}" == "COMPLETED" ]] && break
  log "Rollout of ${NEW_TD##*/} on ${IDLE} is ${ROLLOUT} (check ${attempt}/30), waiting..."
  sleep 10
done
if [[ "${ROLLOUT}" != "COMPLETED" ]]; then
  log "FAILED: rollout on ${IDLE} did not reach COMPLETED within 5 minutes. No traffic was shifted."
  exit 1
fi
log "${IDLE}: primary = ${NEW_TD##*/}, rollout COMPLETED"

# ---------------------------------------------------------------- 3. smoke test the idle copy directly
SMOKE_OK=0
for attempt in $(seq 1 12); do
  BODY="$(curl -sS --max-time 5 -H "X-Target: ${IDLE}" "http://${ALB_DNS}/api/orders/health" || true)"
  if [[ "$(jq -r '.version // empty' <<<"${BODY}" 2>/dev/null || true)" == "${EXPECTED_VERSION}" ]]; then
    SMOKE_OK=1; break
  fi
  log "Smoke attempt ${attempt}/12 on ${IDLE}: '${BODY}'"
  sleep 5
done
if (( SMOKE_OK == 0 )); then
  log "FAILED: smoke test of ${IDLE} never reported version ${EXPECTED_VERSION}. No traffic was shifted."
  exit 1
fi
log "Smoke test passed on ${IDLE} (X-Target header): ${BODY}"

# ---------------------------------------------------------------- 4. canary
rollback() {
  log "ROLLBACK: $1"
  set_idle_weight 0
  IN_CANARY=0
  log "Rolled back. ${LIVE} is LIVE (100%). ${IDLE} keeps the bad version but gets no traffic."
  exit 1
}

for IDLE_W in ${CANARY_STEPS}; do
  IN_CANARY=1
  set_idle_weight "${IDLE_W}"
  WINDOW_START="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  log "Holding for ${STEP_WAIT}s at ${IDLE_W}%..."
  sleep "${STEP_WAIT}"

  # Real requests through the normal path (no X-Target header): the ALB splits them by weight.
  # X-Served-By says which copy answered, so every status code can be tied to a copy.
  ANSWERS="$(for _ in $(seq 1 "${PROBES}"); do
    curl -s -o /dev/null -w '%{http_code} %header{x-served-by}\n' --max-time 5 -b "${COOKIES}" "http://${ALB_DNS}/api/orders" || true
  done)"
  FAILS="$(grep -cvE '^2[0-9][0-9] ' <<<"${ANSWERS}" || true)"
  SPLIT="$(awk '{ print ($2 == "" ? "nobody" : $2), $1 }' <<<"${ANSWERS}" | sort | uniq -c | awk '{ printf "%s%s x %s %s", (NR > 1 ? ", " : ""), $1, $2, $3 }')"
  log "Probes: ${PROBES} x GET /api/orders -> ${FAILS} non-2xx (${SPLIT})"
  if (( FAILS > 0 )); then
    rollback "${FAILS}/${PROBES} probes failed at ${IDLE_W}% on ${IDLE}"
  fi

  WINDOW_END="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  ERRORS_5XX="$(aws cloudwatch get-metric-statistics --namespace AWS/ApplicationELB \
    --metric-name HTTPCode_Target_5XX_Count \
    --dimensions "Name=TargetGroup,Value=${IDLE_TGS}" "Name=LoadBalancer,Value=${ALB_SUFFIX}" \
    --start-time "${WINDOW_START}" --end-time "${WINDOW_END}" --period 60 --statistics Sum \
    --query 'sum(Datapoints[].Sum)' --output text)"
  ERRORS_5XX="${ERRORS_5XX%.*}"; [[ "${ERRORS_5XX}" =~ ^[0-9]+$ ]] || ERRORS_5XX=0
  log "CloudWatch HTTPCode_Target_5XX_Count for ${IDLE} in this window: ${ERRORS_5XX}"
  if (( ERRORS_5XX > 0 )); then
    rollback "CloudWatch reports ${ERRORS_5XX} target 5xx on ${IDLE} at ${IDLE_W}%"
  fi
  log "Step ${IDLE_W}% OK"
done
IN_CANARY=0

# ---------------------------------------------------------------- 5. done
echo
echo "============================================================"
echo "  ${IDLE} is now LIVE (version ${EXPECTED_VERSION}). ${LIVE} is standby."
echo "============================================================"
