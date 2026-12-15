#!/usr/bin/env bash
# Demo load test: sign up a throwaway customer, then once a second call GET /api/orders through the
# ALB and print the status code and which copy answered (color + version). Both come from the same
# request (the X-Served-By header), so an error is always shown next to the copy that caused it.
# Ctrl+C prints a summary.
#
# Usage: scripts/loadtest.sh [alb-dns-name]
#        (no argument: reads /$PROJECT_NAME/alb/dns_name from SSM; PROJECT_NAME defaults to cc-taha)
# Needs: curl (7.84 or newer), jq, openssl.
set -uo pipefail

PROJECT_NAME="${PROJECT_NAME:-cc-taha}"
INTERVAL="${INTERVAL:-1}"
ALB="${1:-}"
if [[ -z "${ALB}" ]]; then
  ALB="$(aws ssm get-parameter --name "/${PROJECT_NAME}/alb/dns_name" --query Parameter.Value --output text)" || exit 1
fi

# shellcheck source=scripts/probe-login.sh
source "$(dirname "${BASH_SOURCE[0]}")/probe-login.sh"
COOKIES="$(mktemp)"
trap 'rm -f "${COOKIES}"' EXIT

if [[ -t 1 ]]; then RED=$'\e[31m'; GREEN=$'\e[32m'; BLUE=$'\e[34m'; RESET=$'\e[0m'; else RED=""; GREEN=""; BLUE=""; RESET=""; fi

ok=0; bad=0
summary() {
  echo
  echo "Summary: $((ok + bad)) requests, ${ok} OK, ${bad} errors"
  exit 0
}
trap summary INT TERM

echo "Load test on http://${ALB}   (Ctrl+C to stop)"
probe_login "http://${ALB}" "${COOKIES}" "Load test" || { echo "Could not sign up a test customer." >&2; exit 1; }
echo "time      GET /api/orders   answered by"
while true; do
  answer="$(curl -s -o /dev/null -w '%{http_code} %header{x-served-by}' --max-time 3 -b "${COOKIES}" "http://${ALB}/api/orders")" || true
  code="${answer%% *}"; who="${answer#* }"
  [[ -n "${code}" ]] || code=000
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
