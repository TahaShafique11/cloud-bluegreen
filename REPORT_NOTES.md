# Report notes

Design decisions, the lab each comes from, and trade-offs. One line per decision while building; expanded in Phase 8.

## Design decisions log
- **IAM approach (Week 3):** the account is a personal AWS account (IAM user, not root, not Learner Lab), so we create our own least-privilege roles per service and a GitHub OIDC role for CI instead of using the Learner Lab `LabRole` fallback.
- **Repo hygiene (Week 3 / security):** `.gitignore` was created before the first commit so state files, `.tfvars`, `backend.hcl`, `.pem` and `.env` can never be committed.
- **Full-path routing, no prefix stripping (Week 6/9 ALB):** each service serves its own full path (`/api/users/...`, `/api/orders/...`) because ALB path rules forward the path unchanged; this keeps the ALB config simple and the services self-describing.
- **Per-service health endpoints (Week 6/9 ALB/HA):** `/health`, `/api/users/health`, `/api/orders/health` return `status`, `service`, `version` and `color`, so the same endpoint serves the ALB health check, the pipeline smoke test and the "which copy answered" demo box.
- **Version baked into the image (Week 8):** `APP_VERSION` is a Docker build arg (the git SHA), so the image itself is the versioned artifact; `COLOR` comes from the task definition so one image can run as either blue or green.
- **Hardened Dockerfiles (Week 8 / security):** `python:3.12-slim`, `apt-get upgrade` for OS fixes, pinned Python packages, non-root user (uid 10001), `HEALTHCHECK` via Python `urllib` (no curl installed = smaller attack surface). `APP_VERSION` is declared late so a new SHA does not rebuild the apt/pip layers.
- **One gunicorn worker, 4 threads:** the demo stores data in memory, so a single process per task keeps every request seeing the same data. Trade-off: in-memory data is lost on restart and is not shared between tasks; production would use a database (e.g. DynamoDB/RDS).
- **SQS only when `QUEUE_URL` is set (Week 7):** orders publishes each new order to SQS in the cloud and just logs locally, so the same image runs in both places with no code change; boto3 is imported lazily and gets credentials from the task role (no keys in the container).
- **`DEMO_BREAK_ORDERS` demo switch:** breaks only `GET /api/orders` and leaves `/api/orders/health` at 200, proving that health checks alone are not enough and that the canary stage (real-traffic probes + CloudWatch 5xx) is what catches a bad release.
- **Local nginx "ALB":** `docker-compose.yml` runs nginx on :8080 with the same path rules and the same `X-Target: blue|green` header routing as the real ALB, plus two orders copies (blue/green) from one image, so routing can be tested for free before touching AWS.
- **Frontend uses same-origin relative URLs and `textContent`:** no CORS configuration is needed behind one ALB, and user input is never inserted as HTML (no XSS).

## Lab-by-lab mapping
_(filled in Phase 8)_

## Checkov skips
_(filled in Phase 2)_

## Trade-offs
_(filled in Phase 8)_

## What production would add
_(filled in Phase 8)_
