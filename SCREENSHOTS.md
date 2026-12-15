# Screenshot checklist

_Evidence to capture for the report. Items are added per phase and marked done in Phase 8._

## Phase 1 (local, optional)
- [ ] `pytest` output for the five services (all green)
- [ ] `docker compose ps` showing all containers healthy
- [ ] The shop page at http://localhost:8080 with a user, an order and the "orders blue" box

## Phase 2 (Terraform, local)
- [ ] `terraform validate` -> Success
- [ ] `checkov -d infra/` summary: 285 passed, 0 failed, 38 skipped

## Phase 3 (first deploy) - take these before any destroy
- [ ] Terminal: `terraform apply` ending with "Apply complete! Resources: 87 added"
- [ ] Browser: the shop at the ALB URL with a user, an order and the "orders blue" box
- [ ] Terminal: `curl -H "X-Target: green" <ALB>/api/orders/health` returning color green
- [ ] ECS console: cluster `cc-taha-cluster` with 4 services, each 1/1 running
- [ ] EC2 > Target groups: the 4 target groups, each target "healthy"
- [ ] EC2 > Load balancers > cc-taha-alb > Listeners > rules: weighted rule (blue 100 / green 0) + X-Target test rules + /api/users*
- [ ] VPC console: "Resource map" of cc-taha-vpc (public/private subnets, IGW, NAT)
- [ ] ECS task > Networking: private IP only, no public IP (privacy proof)
- [ ] Security groups: services-sg inbound = port 8000 from alb-sg only
- [ ] S3: receipts bucket with `receipts/<order-id>.json`, + Permissions tab showing Block Public Access on
- [ ] Lambda cc-taha-notify > Monitor: invocations graph (SQS trigger)
- [ ] IAM > Roles: cc-taha-task-orders policy (its own table, products stock, sqs:SendMessage, KMS), cc-taha-task-receipts (read-only), cc-taha-task-frontend (no policies)
- [ ] Systems Manager > Parameter Store: the /cc-taha/... parameters

## Phase 4 (GitHub + OIDC)
- [ ] GitHub Actions: the successful `whoami` run, showing `assumed-role/cc-taha-github-deploy/...`
- [ ] (Optional, good for the viva) the first failed run with "Not authorized to perform sts:AssumeRoleWithWebIdentity" - shows the trust policy really restricts who can log in
- [ ] IAM > Roles > cc-taha-github-deploy > Trust relationships (the `sub` condition, main branch only)
- [ ] GitHub repo > Settings > Secrets and variables > Actions (names only, values hidden)
- [ ] GitHub repo > Settings > Branches: the protection rule for main with the 5 required checks

## Phase 5 (PR pipeline)
- [x] PR #2: checks box with `checkov` failing and "Merging is blocked" (taken before closing)
- [x] PR #2: failed checkov log showing CKV_AWS_24 on security.tf
- [ ] PR #1: all 5 checks green + "Merged" (https://github.com/TahaShafique11/cloud-bluegreen/pull/1)
- [ ] Actions tab: the `pr` workflow runs (one green, one red)

## Phase 6 (deploy pipeline)
- [ ] Actions: successful `deploy` run 49116301596 with all 4 jobs green (changes + 3 deploys)
- [ ] `deploy (orders)` log: the canary lines (Traffic now 10% / 50% / 100%, Probes 0 non-2xx, CloudWatch 0, "green is now LIVE (version c2eaaf1)")
- [ ] `deploy (orders)` log: Trivy step passed (no fixable CRITICAL/HIGH)
- [ ] EC2 -> Load Balancers -> cc-taha-alb -> listener rules: the orders rule now green 100 / blue 0
- [ ] ECS -> cc-taha-orders-green -> deployments: revision 3 COMPLETED; blue still on revision 1 (standby)
- [ ] Browser: the shop page subtitle "Deployed by the GitHub Actions pipeline (version c2eaaf1)"
- [ ] Optional: the failed first run 49114244764 (shows that a failed check stops the deploy before traffic moves)

## Phase 7 (demo rehearsal)
- [ ] Actions: demo 2 run 49119342108 (red), `deploy (orders)` log showing `Traffic now: blue 10%`, `Probes ... 4 non-2xx`, `ROLLBACK`
- [ ] Actions: demo 3 run 49119941464 (green), log showing 10% -> 50% -> 100% and `blue is now LIVE (version 6e2de0d)`
- [ ] Terminal: `loadtest.sh` output during a demo (red `!! 500` lines, then the color/version switch) and the Ctrl+C summary. Capture it live during the real demo.
- [ ] Actions tab overview: the list of runs (green PR runs, red demo 2, green demo 3)
