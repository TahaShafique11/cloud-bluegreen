# Progress
Current phase: App upgrade done; next: Phase 8 docs (stack destroyed)
Status: waiting - screenshots of the AWS console need a rebuild; Phase 8 docs not started
Cloud resources currently running: NO - full stack destroyed 2026-12-19 ~21:35 PKT (127 destroyed; verified 0 ALBs, NATs, EIPs, ECS clusters, VPCs, EC2, DynamoDB tables, ECR repos, Lambdas, SQS, SSM params). KMS key pending deletion until 2026-12-26 (no charge). Only the state bucket cc-taha-tfstate-742912970381 remains (pennies/month).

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
project_name=cc-taha, region=us-east-1, repo=TahaShafique11/cloud-bluegreen (public), OIDC sub prefix=repo:TahaShafique11@191998595/cloud-bluegreen@1494940965, ALB DNS=cc-taha-alb-1091781731.us-east-1.elb.amazonaws.com (changes after every destroy/rebuild)
AWS account=742912970381 (NEW personal account, 2026-12-13; IAM user Taha-ad1 with AdministratorAccess, CLI via `aws login --profile cc-taha` = temporary credentials, no access keys) -> full IAM approach: OIDC + per-service roles, lab_role_arn=""
Old account 661771927840 is NOT used (no active credits); nothing was ever created there by this project.
github_deploy_role_arn=arn:aws:iam::742912970381:role/cc-taha-github-deploy, receipts bucket=cc-taha-receipts-742912970381, state bucket=cc-taha-tfstate-742912970381
AZs in new account: us-east-1a=use1-az1, us-east-1b=use1-az2 (both support Fargate). Lambda concurrency limit 10.
git author (repo-local)=taha <TahaShafique11@users.noreply.github.com>

## App upgrade (agreed 2026-12-15, beyond the original brief)
Replaces the brief's "3 services, in-memory data". Work is on the branch `five-services`.
- [x] Step 1 - Local build (2026-12-15) - 5 services: frontend (new dark interface: Shop, Orders, Live system), users, products (new), orders (blue/green), receipts (new). Data in DynamoDB. docker compose runs everything with an AWS emulator (moto) and the real Lambda code; 48 tests pass (frontend 6, users 9, orders 20, products 5, receipts 8).
- [x] Step 1b - Logins and stock (2026-12-15) - customer sign-up/login, one fixed admin login, customers see only their own orders and receipts, admin panel (Orders, Stock, Customers, Live system), products sell out. 69 tests pass (frontend 6, users 16, orders 25, products 13, receipts 9). Admin login and session key are in `.env` (gitignored; see `.env.example`).
- [x] Step 2 - Terraform + pipelines, code only (2026-12-15) - new database.tf and secrets.tf; products + receipts services; per-service IAM; scripts and workflows for 5 services; canary probes sign up a throwaway customer. validate OK, Checkov 358 passed / 0 failed, read-only plan `127 to add, 0 to change, 0 to destroy`, shellcheck OK, 71 tests pass (frontend 6, users 18, products 13, orders 25, receipts 9). The real deploy-bluegreen.sh was rehearsed locally with a stand-in `aws`: rollback and full shift both work. NOT verified on AWS yet: IAM policies, secrets injection, DynamoDB with our KMS key.
- [x] Step 3 - Rebuild AWS, deploy, demos (2026-12-19) - ECR apply (6 added) -> push-images.sh (5 images, tag initial) -> full apply (121 added); all 6 services COMPLETED; live test 25/26 OK (the 1 miss was test data: cap restocked by the first run). Required checks on main now 7. PR #5 merged (1feb5c1) -> deploy run 50494130144 SUCCESS: 4 rolling + orders canary to green 10/50/100, 0 errors, load test 262/262 OK. Demo 2: db17ea8 (DEMO_BREAK_ORDERS=True) run 50495159260 -> blue, smoke passed, 10%: 2 x blue 500 -> ROLLBACK to green. Demo 3: 9bc6b76 run 50495682695 -> blue 10/50/100 clean, blue LIVE (9bc6b76). Load test through both demos: 479 requests, 1 error. Next orders deploy goes to GREEN.
  - User's own demo run on 2026-12-19 ~21:10 PKT: rollback run 50509191112 (da9a1e0 -> green, 10%: 4 x green 500 -> ROLLBACK, blue LIVE) and good deploy run 50510185948 (df12126 -> green 10/50/100, green LIVE). After that, green was live.
  - Destroyed 2026-12-19 ~21:35 PKT (127). Rebuild for the viva: ECR apply -> push-images.sh -> full apply (~30-40 min, new ALB DNS; orders starts at blue 100). AWS console screenshots still need a rebuild unless taken before the destroy.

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
- gh is logged in as TahaShafique11 (keyring). pr.yml job names MUST stay exactly: test (<service>), checkov, terraform-validate (they are the required checks).
