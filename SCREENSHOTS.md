# Screenshot checklist

_Evidence to capture for the report. Items are added per phase and marked done in Phase 8._

## Phase 1 (local, optional)
- [ ] `pytest` output for the three services (all green)
- [ ] `docker compose ps` showing all containers healthy
- [ ] The shop page at http://localhost:8080 with a user, an order and the "orders blue" box

## Phase 2 (Terraform, local)
- [ ] `terraform validate` -> Success
- [ ] `checkov -d infra/` summary: 285 passed, 0 failed, 38 skipped

## Phase 3 (first deploy)
- [ ] (to be listed)
