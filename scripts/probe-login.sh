# shellcheck shell=bash
# Sourced by deploy-bluegreen.sh and loadtest.sh. GET /api/orders needs a login, so they sign up a
# throwaway customer first, like a real visitor would. No stored password is needed that way, and
# the pipeline never gets the admin login.

# probe_login <base-url> <cookie-file> <name>: returns 0 once the cookie file holds a session.
probe_login() {
  local base="$1" jar="$2" name="$3" code attempt
  for attempt in 1 2 3 4 5; do
    code="$(jq -n --arg name "${name}" --arg email "probe-$(openssl rand -hex 6)@example.com" \
        --arg password "$(openssl rand -hex 16)" '{name: $name, email: $email, password: $password}' \
      | curl -s -o /dev/null -w '%{http_code}' --max-time 10 -c "${jar}" \
          -H 'Content-Type: application/json' -d @- "${base}/api/users/signup")" || true
    [[ "${code}" == 201 ]] && return 0
    echo "Signing up the test customer: HTTP ${code} (attempt ${attempt}/5)" >&2
    sleep 3
  done
  return 1
}
