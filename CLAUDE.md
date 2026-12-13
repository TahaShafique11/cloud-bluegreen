# Project brief: Microservices on AWS with a Blue/Green CI/CD pipeline

You are building my Cloud Computing Lab (CE408L) final project with me. Work in the phases below, **one phase at a time**. I must be able to stop after any phase and resume later, even in a new session.

---

## 0. Working rules (read first, follow always)

1. **One phase at a time.** At the end of each phase:
   - run that phase's checkpoint and show me the result,
   - update `PROGRESS.md` (see section 5),
   - give me a short summary: what was built, what I must do by hand (if anything), the next phase,
   - then **STOP and wait** until I type `continue` (or `continue phase N`). Never start the next phase on your own.
2. **Resuming.** At the start of every session, read `PROGRESS.md` first. Tell me which phase we are on and what is left, and wait for my go-ahead.
3. **Ask before any command that creates, changes, or deletes cloud resources or costs money.** That covers `terraform apply`, `terraform destroy`, `docker push`, and AWS CLI calls that create, update or delete anything. Show the `terraform plan` summary line ("X to add, Y to change, Z to destroy") before asking. Read-only commands (`describe`, `list`, `get`, `sts get-caller-identity`) are fine without asking.
4. **Never use or ask for the root account. Never create long-lived access keys.** Use the credentials my AWS CLI already has. Check them with `aws sts get-caller-identity` at the start of each session.
5. **Never commit secrets:** no `.pem`, `.tfstate`, `.tfvars` with personal values, `.env`, or credentials. Create `.gitignore` before the first commit and run `git status` before every commit.
6. **Cost awareness.** The NAT Gateway and the ALB bill every hour. At the end of every session, remind me to run `terraform destroy` unless I say I'm continuing soon.
7. **Explain as you go, briefly.** I have to defend this project in a viva. For each important design choice, add one line to `REPORT_NOTES.md` saying why we made it and which lab it comes from.
8. **Keep it simple.** The app is only the payload. Marks come from the cloud architecture, IAM, Terraform and the pipeline. Don't add features I didn't ask for.
9. If something fails twice, stop and explain the problem and the options. Don't keep retrying blindly.

---

## 1. What we're building

### Runtime architecture
```
Browser
  │
  ▼
ALB (internet-facing, alb-sg: port 80 from 0.0.0.0/0), public subnets in 2 AZs
  ├── /              → frontend service
  ├── /api/users*    → users service
  └── /api/orders*   → orders service, TWO copies: orders-blue + orders-green
                        weighted forward rule (starts at blue 100 / green 0)
                        test rules: header X-Target: blue|green → that copy directly
                          │
                          └── on new order → SQS queue → Lambda (notify) → receipt JSON in S3
All services: ECS Fargate tasks in PRIVATE subnets (2 AZs), services-sg allows traffic ONLY from alb-sg.
Outbound (ECR pulls, AWS APIs) through one NAT Gateway.
```

### CI/CD architecture (GitHub Actions)
```
Pull request → pr.yml:     unit tests (per service) → Checkov on infra/ → terraform fmt -check + validate
Push to main → deploy.yml: detect changed service → docker build → Trivy scan (fail on CRITICAL/HIGH, ignore unfixed)
                           → push to ECR (tag = short git SHA)
                           → frontend/users: rolling deploy
                           → orders: blue/green deploy with canary shift 10% → 50% → 100%, auto-rollback on failure
```

### Course labs this must visibly use (mention them in `REPORT_NOTES.md`)
- Week 3 (IAM): least-privilege roles per service and for the pipeline, no `*:*`
- Week 4 (EC2/S3): S3 bucket for the receipts, private, Block Public Access on
- Week 5 (VPC): custom VPC, public/private subnets, IGW, NAT, route tables
- Week 6/9 (ALB/HA): target groups, `/health` checks, path routing, SG-references-SG, two AZs
- Week 7 (serverless): the Lambda notifier, event-driven, narrow write-only role
- Week 8: the image is the artifact, no credentials on the compute, the same "server builds itself" idea done with containers
- Lab 10 (Terraform): all infrastructure is code, drift detection, `ignore_changes` reasoning

---

## 2. Technical decisions (already made, don't change them without asking)

- **Language:** Python 3.12, Flask, gunicorn. Each service is a small Flask app.
- **Data:** in-memory storage is fine (state that this is a demo limitation in the README). Orders also go to SQS → Lambda → S3, which gives us durable receipts.
- **Paths:** the ALB does NOT strip prefixes, so each service serves its full path (`/api/users/...`, `/api/orders/...`). Health paths: `/health` (frontend), `/api/users/health`, `/api/orders/health`.
- **Health response** includes `{"status":"healthy","service":...,"version":APP_VERSION,"color":COLOR}`. `APP_VERSION` is baked in at build time (the git SHA). `COLOR` (blue/green) comes from the task definition's environment.
- **Demo switch in orders:** a constant `DEMO_BREAK_ORDERS = False` in the orders app. When it's `True`, `GET /api/orders` returns 500 while `/api/orders/health` still returns 200, so the canary stage (not the deploy stage) has to catch it.
- **Dockerfiles:** `python:3.12-slim`, `apt-get upgrade` for security fixes, non-root user, `HEALTHCHECK` using Python's urllib (no curl), pinned requirements.
- **Local dev:** `docker-compose.yml` with an **nginx** container acting as a local "ALB" on port 8080 with the same path routing.
- **Compute:** ECS on Fargate, `awsvpc` networking, target type `ip`. Enable the deployment circuit breaker with rollback. Target group deregistration delay is 30s.
- **ECS services** use `lifecycle { ignore_changes = [task_definition] }`, because the pipeline registers new task definition revisions.
- **Weighted orders listener rule** uses `lifecycle { ignore_changes = [action] }`, because the pipeline changes the weights. Explain this as the Lab 10 drift idea in `REPORT_NOTES.md`.
- **Pipeline ↔ infra hand-off:** Terraform writes the values the pipeline needs to **SSM Parameter Store** under `/<project>/...` (cluster name, service names, the orders rule ARN, blue/green target group ARNs and ARN suffixes, the ALB ARN suffix and DNS name, ECR repo URLs). The pipeline reads them with `aws ssm get-parameter`. The pipeline never runs `terraform apply`.
- **Infra is applied from my laptop**, not from the pipeline. The pipeline only runs Checkov + `terraform fmt -check` + `terraform validate` (`init -backend=false`). Reason, for the report: applying infra from CI would need a near-admin role, so keeping CI narrow follows least privilege.
- **Terraform state:** an S3 backend with `use_lockfile = true` (Terraform ≥ 1.10). The state bucket is created once by `scripts/bootstrap-state.sh` (versioning on, public access blocked). Bucket name and region go in `infra/backend.hcl` (gitignored; commit `backend.hcl.example`).
- **GitHub → AWS auth:** an OIDC provider plus a `<project>-github-deploy` role trusted only for `repo:<owner>/<repo>:ref:refs/heads/main`. Its permissions are narrow: ECR push to our repos, `ecr:GetAuthorizationToken`, `ecs:RegisterTaskDefinition`/`DescribeTaskDefinition`, `ecs:UpdateService`/`DescribeServices` on our services, `iam:PassRole` on our task roles only, `elasticloadbalancing:DescribeRules`/`DescribeTargetHealth`, `elasticloadbalancing:ModifyRule` on the orders rule only, `cloudwatch:GetMetricStatistics`, `ssm:GetParameter(s)` on `/<project>/*`.
- **AWS Academy Learner Lab fallback:** a Terraform variable `lab_role_arn` (default `""`). If it's set, skip creating IAM roles and the OIDC provider and use that role everywhere. In that case the workflows use the `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`/`AWS_SESSION_TOKEN` secrets instead of OIDC. Implement this with a job-level env such as `HAS_ROLE: ${{ secrets.AWS_ROLE_ARN != '' }}` and two conditional configure-credentials steps. Document that Learner Lab session credentials expire and must be re-pasted.
- **Checkov:** must pass with `soft_fail: false`. Fix cheap findings. For deliberate exceptions, add `#checkov:skip=<ID>:<reason>` inline. The main expected one is the ALB's port 80 from 0.0.0.0/0, which is intentional because the ALB is the public entry point. Every skip gets a line in `REPORT_NOTES.md`.
- **Naming:** every resource is prefixed with `var.project_name` (I'll choose it, for example `cc-taha`). Region is `var.region` (default `us-east-1`).

---

## 3. Repository layout

```
.
├── CLAUDE.md               (this file)
├── PROGRESS.md             (phase tracker, you keep it updated)
├── README.md               (architecture, setup, runbook)
├── DEMO.md                 (exact demo script)
├── REPORT_NOTES.md         (design decisions + lab mapping + trade-offs)
├── SCREENSHOTS.md          (checklist of evidence to capture)
├── docker-compose.yml
├── local/nginx.conf
├── services/
│   ├── frontend/  app.py, templates/, requirements.txt, Dockerfile, tests/
│   ├── users/     app.py, requirements.txt, Dockerfile, tests/
│   └── orders/    app.py, requirements.txt, Dockerfile, tests/
├── lambda/notify/handler.py
├── infra/          (Terraform: split into network.tf, security.tf, ecr.tf, alb.tf, ecs.tf, notify.tf, iam.tf, ssm.tf, variables.tf, outputs.tf, versions.tf)
├── scripts/
│   ├── bootstrap-state.sh
│   ├── push-images.sh        (first manual push)
│   ├── deploy-rolling.sh
│   ├── deploy-bluegreen.sh
│   ├── loadtest.sh / loadtest.ps1   (shows status code + color/version each second)
└── .github/workflows/
    ├── pr.yml
    └── deploy.yml
```

---

## 4. The phases

### Phase 0: Setup and checks
- Check the installed tools: git, docker, terraform (≥ 1.10), aws CLI v2, python, gh (GitHub CLI). Tell me what's missing and how to install it on my OS. Don't install system software without asking.
- Run `aws sts get-caller-identity`. Tell me whether this looks like a personal account or AWS Academy Learner Lab (Learner Lab role names usually contain `voclabs`/`LabRole`), and which IAM approach we'll use as a result.
- Ask me for: `project_name`, region, GitHub repo name, and whether the repo should be public or private.
- Create the repo skeleton, `.gitignore`, `PROGRESS.md`, and empty docs. `git init`, first commit.
- **Checkpoint:** tools listed, identity shown, skeleton committed. → STOP

### Phase 1: The app, locally (no cloud)
- Build the three services, the tests (pytest; aim for a few meaningful tests per service, including validation errors and the health endpoint), Dockerfiles, nginx config, and docker-compose.
- The frontend is one simple page: create a user, place an order, list orders, and a box that shows which orders version/color answered (by calling `/api/orders/health`). It calls the APIs with same-origin relative URLs, so no CORS is needed.
- Orders validates input (user, item, quantity > 0) and sends an SQS message only if `QUEUE_URL` is set. Locally it isn't, so it just logs.
- **Checkpoint:** `pytest` passes for every service, `docker compose up --build` works, and curl through `localhost:8080` reaches all three services. → STOP

### Phase 2: Terraform infrastructure (code only, nothing applied yet)
- Write all Terraform per section 2, plus `scripts/bootstrap-state.sh`, `backend.hcl.example` and `terraform.tfvars.example`.
- Run locally: `terraform fmt -check`, `terraform init -backend=false`, `terraform validate`, and `checkov -d infra/` (`pip install checkov` if needed). Fix the findings or add justified skips until Checkov passes.
- **Checkpoint:** validate passes and Checkov passes. Show me the resource list and the skips with their reasons. → STOP

### Phase 3: First deploy, by hand (costs money from here on)
- Ask before each step:
  1. Run `bootstrap-state.sh`, then create `backend.hcl` and `terraform.tfvars`, then `terraform init -backend-config=backend.hcl`.
  2. `terraform apply -target=aws_ecr_repository.this` (ECR first, so images exist before the services start).
  3. `scripts/push-images.sh`: build and push all three images with tag `initial`.
  4. Full `terraform plan` → show the summary → `terraform apply`.
- Wait for the services to be stable, then test through the ALB DNS name: every health path, create a user, place an order, check that the receipt appears in S3, and check that `X-Target: green` reaches the green copy.
- Prove the services are private: their tasks have no public IPs.
- **Checkpoint:** the app works through the ALB, and a receipt is in S3. Remind me to take the Phase 3 screenshots from `SCREENSHOTS.md`. → STOP

### Phase 4: GitHub repo + OIDC wiring
- Ask before using `gh`: create the GitHub repo, push the code, and set the secrets: `AWS_ROLE_ARN` (from the Terraform output) and `AWS_REGION`, or the Learner Lab key secrets. Also set `PROJECT_NAME` as a repo variable.
- Add a tiny `workflow_dispatch` workflow (or a step) that runs `aws sts get-caller-identity` to prove OIDC works. Remove it afterwards or keep it as `whoami.yml`.
- Turn on branch protection on `main` that requires the `pr.yml` checks. If `gh` can't do it on my plan or for a private repo, tell me the exact clicks instead.
- **Checkpoint:** the whoami run succeeds in GitHub Actions. → STOP

### Phase 5: PR pipeline (pr.yml)
- Jobs: `test` (matrix over the 3 services: install, pytest), `checkov` (`bridgecrewio/checkov-action`, `framework: terraform`, `soft_fail: false`), `terraform-validate` (`fmt -check`, `init -backend=false`, `validate`). Pin the action versions to release tags.
- Test it: open a PR with a harmless change and confirm it goes green. Then open a PR that adds an SSH ingress from `0.0.0.0/0` and confirm Checkov blocks it. Close that PR without merging.
- **Checkpoint:** one green PR merged, one red PR blocked. → STOP

### Phase 6: Deploy pipeline (deploy.yml + scripts)
- Trigger on push to `main` (paths `services/**`) and on `workflow_dispatch` (input: which service, or "all"). Use a path filter so only changed services build.
- For each changed service: `docker build --build-arg APP_VERSION=<short sha>` → Trivy (`aquasecurity/trivy-action`, `severity: CRITICAL,HIGH`, `ignore-unfixed: true`, `exit-code: 1`) → push to ECR → deploy.
- `deploy-rolling.sh` (frontend, users): copy the service's current task definition, swap in the new image, register it, `update-service`, `aws ecs wait services-stable`. Then confirm the primary deployment uses the new revision and its `rolloutState` is `COMPLETED` (the circuit breaker may have rolled back), and smoke-test the health path through the ALB.
- `deploy-bluegreen.sh` (orders):
  1. Read the SSM params, then read the rule's current weights to find which copy is **live** (weight 100) and which is **idle**.
  2. Register a new task definition from the idle service's current one with the new image, update the idle service, wait for it to be stable, and confirm the new revision is primary with rollout `COMPLETED`. If not, fail without touching traffic.
  3. Smoke-test the idle copy directly with the `X-Target: <idle color>` header: health returns 200 with the expected version, and `GET /api/orders` returns 200.
  4. Canary: for each step in `10 90`, `50 50`, `100 0` (idle/live): `modify-rule` with those weights, wait `STEP_WAIT` seconds (default 60), probe `GET /api/orders` 50 times through the normal path, and check the CloudWatch `HTTPCode_Target_5XX_Count` for the idle target group over the window. Any non-2xx or any 5xx → **rollback** (live 100 / idle 0) and `exit 1`.
  5. On success, print clearly: "<color> is now LIVE (version X). <other color> is standby."
- Run `shellcheck` on all the scripts.
- Test it: make a visible change (for example a version label in the frontend and orders) and push. Watch the rolling and blue/green deploys succeed.
- **Checkpoint:** a successful pipeline run where traffic moved 10 → 50 → 100, and the ALB now serves the new version. → STOP

### Phase 7: Demo rehearsal
- Write `DEMO.md` with exact commands and what the audience should see, for:
  1. **Security gate:** a PR with an insecure SG rule, blocked by Checkov.
  2. **Rollback:** start `loadtest.sh`, set `DEMO_BREAK_ORDERS = True`, push. The pipeline deploys to the idle copy and the smoke test (health only) passes, but the canary probes catch the 500s and roll back. The load test shows only a brief blip.
  3. **Good deploy:** revert the flag, push, and watch the full 10 → 50 → 100 shift and the version change in the load test output.
  4. **Optional extras:** drift detection (add an SG rule in the console, then `terraform plan` catches it) and the private-subnet proof.
- Actually run demo 2 and demo 3 once with me to make sure they behave as described.
- **Checkpoint:** both demos behaved as described. → STOP

### Phase 8: Documentation for submission
- `README.md`: overview, both architecture diagrams (Mermaid), the tech stack, setup from zero, the runbook, the cleanup, and known limitations (in-memory data, single NAT, HTTP not HTTPS, Learner Lab notes).
- `REPORT_NOTES.md`: lab-by-lab mapping; design decisions **with trade-offs** (blue/green vs rolling, canary weights, OIDC vs keys, CI not applying Terraform, the `ignore_changes` reasoning, the Checkov skips, Fargate vs EC2 vs EKS, one NAT vs one per AZ); what production would add (HTTPS + ACM, a WAF, a NAT per AZ, a real database, autoscaling, staging environment).
- `SCREENSHOTS.md`: the final checklist, with each item marked done or not done.
- **Checkpoint:** I've read the docs and they're correct. → STOP

### Phase 9: Cleanup
- Before destroying, confirm I have all my screenshots.
- Ask, then: scale nothing by hand, just run `terraform destroy`. Empty the receipts bucket first if needed (or set `force_destroy`). Then verify: no load balancers, no NAT gateways, no ECS services, no Elastic IPs left in the region.
- Optionally (ask me): delete the ECR images and the state bucket.
- **Checkpoint:** everything listed is empty. Update PROGRESS.md to "DONE". → STOP

---

## 5. PROGRESS.md format

Keep this file accurate. It's how we resume.

```
# Progress
Current phase: <N> - <name>
Status: not started | in progress | done (waiting for "continue")
Cloud resources currently running: yes/no (if yes: remind to destroy)

## Phase log
- [x] Phase 0 - Setup (date) - notes
- [ ] Phase 1 - ...

## Values I chose
project_name=..., region=..., repo=..., ALB DNS=... (when known)

## Open issues / things I must do by hand
- ...
```
