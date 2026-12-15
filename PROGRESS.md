# Progress
Current phase: 7 - Demo rehearsal
Status: done (waiting for "continue")
Cloud resources currently running: NO - full stack destroyed 2026-12-13 ~21:20 PKT (91 destroyed; verified 0 ALBs, NATs, ECS clusters, EIPs, VPCs, ECR repos, Lambdas, SQS). Only the state bucket cc-taha-tfstate-742912970381 remains (pennies/month).

## Phase log
- [x] Phase 0 - Setup and checks (2026-12-13) - tools checked (terraform 1.17.3, aws-cli 2.38.5, gh 2.107, shellcheck 0.12, docker 29.9, python 3.12 + 3.15); identity = personal IAM user; skeleton committed
- [x] Phase 1 - The app, locally (2026-12-13) - 3 Flask services, 22 pytest tests pass (users 8, orders 10, frontend 4); docker compose (nginx 'ALB' on :8080, orders blue+green) healthy; curl through :8080 reaches all 3, X-Target header routing works; containers run as non-root appuser
- [x] Phase 2 - Terraform infrastructure (2026-12-13) - 57 resource blocks in 11 files; terraform fmt -check + init -backend=false + validate PASS; checkov 3.4.15: 285 passed, 0 failed, 38 skipped (21 rules, all justified inline + in REPORT_NOTES); AZs pinned to us-east-1a/b (use1-az1/az2)
- [x] Phase 3 - First deploy (2026-12-13) - state bucket + ECR first, 3 images pushed (tag initial), apply 87 added; 4 services stable/COMPLETED, all targets healthy; all health paths 200 via ALB, user+order created, X-Target green/blue routing OK, receipt receipts/e8aec9e2.json in S3, DLQ empty; tasks in private subnets 10.0.10/11.x with NO public IP
- [x] Phase 4 - GitHub + OIDC (2026-12-13) - public repo https://github.com/TahaShafique11/cloud-bluegreen pushed; secrets AWS_ROLE_ARN + AWS_REGION, variable PROJECT_NAME; whoami run 49104118953 SUCCESS (assumed-role/cc-taha-github-deploy, read SSM); first run failed: repo uses GitHub immutable OIDC sub -> trust policy updated (github_oidc_subject_prefix); branch protection on main: PR + 5 required checks, admins not enforced
- [x] Phase 5 - PR pipeline (2026-12-13) - pr.yml (test matrix, checkov-action v12.3151.0 = checkov 3.4.15, terraform fmt/init -backend=false/validate; actions pinned: checkout v7.0.1, setup-python v7.1.0, setup-terraform v4.0.1); PR #1 all 5 green -> merged; PR #2 SSH 0.0.0.0/0 -> checkov FAIL CKV_AWS_24, BLOCKED, closed unmerged
- [x] Phase 6 - Deploy pipeline (2026-12-13) - deploy.yml (paths-filter v4.0.3, ARM runner, Trivy v0.36.0, ECR push, rolling/bluegreen scripts); pip+setuptools removed from runtime images (Trivy HIGH CVE-2025-47273 in pip's vendored setuptools 70.3.0); run 49114244764 FAILED (script checked rolloutState 1s before COMPLETED; traffic untouched) -> PR #4 polls for COMPLETED; run 49116301596 SUCCESS: frontend+users rolling to c2eaaf1, orders green deployed, smoke OK, canary 10->50->100 with 0/50 failed probes and 0 CloudWatch 5xx per step; green LIVE (c2eaaf1), blue standby (initial)
- [x] Phase 7 - Demo rehearsal (2026-12-13) - DEMO.md (4 demos) + scripts/loadtest.sh (tested) / loadtest.ps1 (untested: PowerShell container returned empty responses); demo 2 run 49119342108: broken 80076c6 to blue, smoke passed, canary 10% saw 4/50 probe failures -> ROLLBACK to green; demo 3 run 49119941464: fix 6e2de0d to blue, 10->50->100 all clean, blue LIVE; load test 381 req / 2 errors; privacy-proof commands verified; drift demo written, not rehearsed
- [ ] Phase 8 - Documentation for submission
- [ ] Phase 9 - Cleanup

## Values I chose
project_name=cc-taha, region=us-east-1, repo=TahaShafique11/cloud-bluegreen (public), OIDC sub prefix=repo:TahaShafique11@191998595/cloud-bluegreen@1494940965, ALB DNS=cc-taha-alb-519921708.us-east-1.elb.amazonaws.com (changes after every destroy/rebuild)
AWS account=742912970381 (NEW personal account, 2026-12-13; IAM user Taha-ad1 with AdministratorAccess, CLI via `aws login --profile cc-taha` = temporary credentials, no access keys) -> full IAM approach: OIDC + per-service roles, lab_role_arn=""
Old account 661771927840 is NOT used (no active credits); nothing was ever created there by this project.
github_deploy_role_arn=arn:aws:iam::742912970381:role/cc-taha-github-deploy, receipts bucket=cc-taha-receipts-742912970381, state bucket=cc-taha-tfstate-742912970381
AZs in new account: us-east-1a=use1-az1, us-east-1b=use1-az2 (both support Fargate). Lambda concurrency limit 10.
git author (repo-local)=taha <TahaShafique11@users.noreply.github.com>

## App upgrade (agreed 2026-12-15, beyond the original brief)
Replaces the brief's "3 services, in-memory data". Work is on the branch `five-services`.
- [x] Step 1 - Local build (2026-12-15) - 5 services: frontend (new dark interface: Shop, Orders, Live system), users, products (new), orders (blue/green), receipts (new). Data in DynamoDB. docker compose runs everything with an AWS emulator (moto) and the real Lambda code; 48 tests pass (frontend 6, users 9, orders 20, products 5, receipts 8).
- [x] Step 1b - Logins and stock (2026-12-15) - customer sign-up/login, one fixed admin login, customers see only their own orders and receipts, admin panel (Orders, Stock, Customers, Live system), products sell out. 69 tests pass (frontend 6, users 16, orders 25, products 13, receipts 9). Admin login and session key are in `.env` (gitignored; see `.env.example`).
- [ ] Step 2 - Terraform + pipelines (code only), then a PR:
  - Login secrets: ADMIN_USERNAME, ADMIN_PASSWORD (users only) and SESSION_SECRET (users, orders, products, receipts) as SSM SecureStrings passed to ECS as `secrets`. Put them OUTSIDE `/<project>/*`, because the GitHub deploy role can read everything under that path
  - Canary probes, smoke test and load test call GET /api/orders, which now needs a login (401 without). The scripts must sign up a throwaway customer first and send its cookie, otherwise every deploy rolls back
  - Catalog rows in Terraform need `ignore_changes = [item]`: the app changes the stock, and an apply would reset it
  - DynamoDB tables users/orders/products + a free DynamoDB gateway endpoint; catalog rows from services/products/catalog.json (`aws_dynamodb_table_item`)
  - products and receipts: ECR repo, target group, ALB rule, ECS service, task role, SSM params, log group; env vars USERS_TABLE, ORDERS_TABLE, PRODUCTS_TABLE, BUCKET_NAME
  - IAM: each service only its own table; orders also GetItem + UpdateItem on products (it takes stock); receipts GetObject on receipts/* + ListBucket (without ListBucket S3 answers 403, not 404, for a receipt that isn't written yet) + KMS decrypt
  - deploy role, pr.yml matrix, deploy.yml filters, deploy-rolling.sh health paths, push-images.sh, required checks in branch protection
  - loadtest.sh/.ps1 can use the new X-Served-By header (status and color from ONE request)
- [ ] Step 3 - Rebuild AWS, deploy, screenshots. Do NOT merge to main while the stack is down: a push to main that touches services/** starts deploy.yml, which would fail.

## Open issues / things I must do by hand
- NEXT SESSION (planned 2026-12-14): Phase 8 docs. The user also wants to change the frontend interface and add a database later (new work beyond the brief; decide the design first, then it goes through PR + deploy).
- Screenshots still to take for Phases 3-7 that need the live stack (ECS, ALB rules, S3 receipt, shop page): need a rebuild (ECR apply -> push-images.sh, which re-uploads the images (slow upload) -> full apply; new ALB DNS; orders resets to blue 100). GitHub screenshots (Actions runs, PRs, logs) can be taken any time.
- Orders traffic is now blue 100 / green 0 (live = blue, 6e2de0d; green standby c2eaaf1). The next orders deploy goes to GREEN. After a destroy+rebuild Terraform resets it to blue 100.
- Every session: run `aws login --profile cc-taha` (sign in as Taha-ad1, account 742912970381); all commands use AWS_PROFILE=cc-taha.
- New account has no active credits: charges go to the card (~$0.14/h while the stack is up). Set a $5 AWS Budget alert in the console if not done.
- Old account 661771927840: consider deleting the unused access key of user u2023716-admin.
- Checkov lives in its own venv: run `.venv-checkov/bin/python -m checkov.main -d infra/ --framework terraform` (the space in the folder name breaks the `checkov` launcher script).
- Local stack may still be running: stop it with `docker compose down` when done looking at http://localhost:8080.
- Local tests use the project venv: `.venv/bin/python -m pytest` inside each services/<name>/ folder.
- Rebuild after destroy: `terraform apply -target=aws_ecr_repository.this` -> `scripts/push-images.sh` -> `terraform apply` (ECR repos are destroyed too, so images must be pushed again).
- Docker: ~/.docker/daemon.json has max-concurrent-uploads=1 (slow uplink fix); backup at ~/.docker/daemon.json.bak-20261213.
- gh is logged in as TahaShafique11 (keyring). Phase 5 job names MUST be exactly: test (frontend), test (users), test (orders), checkov, terraform-validate (they are the required checks).
