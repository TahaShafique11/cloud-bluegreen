#!/usr/bin/env bash
# Demo load test: once a second, call the orders API through the ALB and print
#   - the status code of GET /api/orders   (what a real user would get)
#   - which copy answered a health call    (color + version: shows the traffic split)
# The two are separate requests, so over many lines they show the split, not a per-line match.
# Ctrl+C prints a summary.
#
# Usage: scripts/loadtest.sh [alb-dns-name]
#        (no argument: reads /$PROJECT_NAME/alb/dns_name from SSM; PROJECT_NAME defaults to cc-taha)
# Needs: curl, jq.
set -uo pipefail

PROJECT_NAME="${PROJECT_NAME:-cc-taha}"
INTERVAL="${INTERVAL:-1}"
ALB="${1:-}"
if [[ -z "${ALB}" ]]; then
  ALB="$(aws ssm get-parameter --name "/${PROJECT_NAME}/alb/dns_name" --query Parameter.Value --output text)" || exit 1
fi

if [[ -t 1 ]]; then RED=$'\e[31m'; GREEN=$'\e[32m'; BLUE=$'\e[34m'; RESET=$'\e[0m'; else RED=""; GREEN=""; BLUE=""; RESET=""; fi

ok=0; bad=0
summary() {
  echo
  echo "Summary: $((ok + bad)) requests, ${ok} OK, ${bad} errors"
  exit 0
}
trap summary INT TERM

echo "Load test on http://${ALB}   (Ctrl+C to stop)"
echo "time      GET /api/orders   health answered by"
while true; do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://${ALB}/api/orders")" || true
  [[ -n "${code}" ]] || code=000
  who="$(curl -s --max-time 3 "http://${ALB}/api/orders/health" | jq -r '"\(.color) \(.version)"' 2>/dev/null)" || true
  [[ -n "${who}" ]] || who="(no answer)"

  case "${who}" in
    green*) who="${GREEN}${who}${RESET}" ;;
    blue*)  who="${BLUE}${who}${RESET}" ;;
  esac
  if [[ "${code}" =~ ^2[0-9][0-9]$ ]]; then
    ok=$((ok + 1)); shown="   ${code}"
  else
    bad=$((bad + 1)); shown="${RED}!! ${code}${RESET}"
  fi
  printf '%s  %s            %s\n' "$(date +%H:%M:%S)" "${shown}" "${who}"
  sleep "${INTERVAL}"
done
