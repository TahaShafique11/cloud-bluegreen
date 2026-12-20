# cloud-bluegreen

[![pr](https://github.com/TahaShafique11/cloud-bluegreen/actions/workflows/pr.yml/badge.svg)](https://github.com/TahaShafique11/cloud-bluegreen/actions/workflows/pr.yml)
[![deploy](https://github.com/TahaShafique11/cloud-bluegreen/actions/workflows/deploy.yml/badge.svg)](https://github.com/TahaShafique11/cloud-bluegreen/actions/workflows/deploy.yml)

**CE408L Cloud Computing Lab, final project.** A small online shop built as five Python microservices. They run as containers on **AWS ECS Fargate** in private subnets behind an **Application Load Balancer**, store data in **DynamoDB**, and send receipts through **SQS → Lambda → S3**. All infrastructure is **Terraform**. **GitHub Actions** tests and security-scans every pull request, and deploys every change to `main`. The orders service is released with **blue/green deployment and a canary traffic shift (10% → 50% → 100%)** that rolls back automatically when errors appear.

The shop is only the payload. The point of the project is the cloud architecture, least-privilege IAM, infrastructure as code and the deployment pipeline.

---

## Contents
1. [Architecture](#1-architecture)
2. [Tech stack](#2-tech-stack)
3. [The application](#3-the-application)
4. [Repository layout](#4-repository-layout)
5. [Run it locally (free)](#5-run-it-locally-free)
6. [Deploy to AWS from zero](#6-deploy-to-aws-from-zero)
7. [CI/CD pipeline](#7-cicd-pipeline)
8. [Runbook](#8-runbook)
9. [Cleanup](#9-cleanup)
10. [Security](#10-security)
11. [Known limitations](#11-known-limitations)

---

## 1. Architecture

### Runtime (AWS, us-east-1)

```mermaid
flowchart TB
    user([Browser]) -->|HTTP :80| alb

    subgraph vpc["VPC 10.0.0.0/16 (2 Availability Zones)"]
        subgraph pub["Public subnets"]
            alb["Application Load Balancer<br/>alb-sg: port 80 from anywhere"]
            nat["NAT Gateway"]
        end
        subgraph priv["Private subnets (no public IPs)<br/>services-sg: port 8000 only from alb-sg"]
            fe["frontend"]
            us["users"]
            pr["products"]
            rc["receipts"]
            ob["orders-blue"]
            og["orders-green"]
        end
    end

    alb -->|"default"| fe
    alb -->|"/api/users*"| us
    alb -->|"/api/products*"| pr
    alb -->|"/api/receipts*"| rc
    alb -->|"/api/orders* weighted<br/>(pipeline sets the weights)"| ob
    alb -->|"/api/orders* weighted<br/>X-Target header = direct"| og

    us & pr & ob & og -->|gateway endpoint| ddb[("DynamoDB<br/>users · orders · products")]
    ob & og -->|new order| sqs["SQS queue<br/>(+ dead-letter queue)"]
    sqs --> lam["Lambda notify"]
    lam -->|write-only| s3[("S3 receipts bucket<br/>private, encrypted")]
    rc -->|read-only| s3
    priv -.->|"image pulls, logs, AWS APIs"| nat
```

### CI/CD (GitHub Actions)

```mermaid
flowchart LR
    dev([Developer]) -->|pull request| pr
    subgraph pr["pr.yml (no AWS access)"]
        t["pytest x 5 services"]
        c["Checkov scan of infra/"]
        v["terraform fmt + validate"]
    end
    pr -->|"all 7 checks green<br/>(branch protection)"| merge["merge to main"]
    merge --> dep
    subgraph dep["deploy.yml (OIDC role, main only)"]
        f["detect changed services"] --> b["docker build<br/>APP_VERSION = git SHA"]
        b --> tv["Trivy scan<br/>fail on fixable CRITICAL/HIGH"]
        tv --> ecr["push to ECR"]
        ecr --> roll["frontend, users, products, receipts:<br/>rolling deploy"]
        ecr --> bg["orders: blue/green<br/>canary 10% → 50% → 100%"]
    end
    bg -->|"errors at any step"| rb["automatic rollback"]
```

The pipeline never runs `terraform apply`. Infrastructure is applied from the laptop; Terraform publishes the values the pipeline needs (cluster name, rule ARN, target groups, ECR URLs) to **SSM Parameter Store** under `/cc-taha/...`.

---

## 2. Tech stack

| Layer | Choice |
|---|---|
| Services | Python 3.12, Flask 3.1, gunicorn, boto3 |
| Containers | Docker (`python:3.12-slim`, non-root, read-only filesystem), ARM64 |
| Compute | ECS on Fargate (Graviton/ARM64), `awsvpc` networking |
| Networking | Custom VPC, 2 public + 2 private subnets in 2 AZs, Internet Gateway, one NAT Gateway, DynamoDB gateway endpoint |
| Load balancing | Application Load Balancer: path rules, header test rules, weighted blue/green rule |
| Data | DynamoDB (on-demand), S3 (receipts) |
| Events | SQS (+ DLQ) → Lambda (Python 3.12) → S3 |
| Secrets | SSM Parameter Store SecureString, KMS customer-managed key |
| IaC | Terraform 1.17 (≥ 1.11 required), AWS provider 6.75, S3 backend with lock file |
| CI/CD | GitHub Actions, OIDC to AWS (no stored keys) |
| Security scans | Checkov (Terraform), Trivy (images), pytest (71 tests) |
| Local dev | docker compose: nginx as a local "ALB", moto as a local AWS |

---

## 3. The application

A dark-themed online shop with a login page.

- **Customers** create an account, browse 8 products, order several at once and see **only their own orders**, each with a tracker (placed → queue → receipt written → ready) and its receipt.
- **Stock is real:** each order lowers it in one DynamoDB transaction, so items can't be oversold and can **sell out**. The shop shows "Only N left" and "Sold out".
- **Admin** (one fixed account, credentials supplied from outside the code): all orders and total sales, stock management, the customer list, and a **Live system** view that shows which orders copy (blue or green) answers each request, with errors in red.

| Service | Paths | Data |
|---|---|---|
| frontend | `/`, `/static/*`, `/health` | none |
| users | `/api/users/...` (signup, login, admin-login, logout, me, list) | DynamoDB `users` |
| products | `/api/products/...` (list, get, admin `PATCH` stock) | DynamoDB `products` |
| orders | `/api/orders/...` (place, list, get) — **two copies: blue and green** | DynamoDB `orders`, `products` |
| receipts | `/api/receipts/<order id>` | S3 (read-only) |

Every service has a health path returning `{"status":"healthy","service":…,"version":<git SHA>,"color":<blue|green>}`. Every orders response carries `X-Served-By: <color> <version>`.

**Demo switch:** `DEMO_BREAK_ORDERS` in `services/orders/app.py`. When `True`, listing orders returns 500 while the health check still returns 200, so only the canary can catch it.

---

## 4. Repository layout

```
services/<name>/      app.py, Dockerfile, requirements.txt, tests/ (+ shared auth.py, db.py)
lambda/notify/        the receipt Lambda
infra/                Terraform: network, security, alb, ecs, ecr, database, secrets, notify, iam, ssm
scripts/              bootstrap-state, push-images, deploy-rolling, deploy-bluegreen, probe-login, loadtest
.github/workflows/    pr.yml, deploy.yml, whoami.yml
docker-compose.yml    local stack (local/ has the nginx config and local AWS setup)
DEMO.md               exact demo script
REPORT_NOTES.md       design decisions, lab mapping, trade-offs, Checkov skips
SCREENSHOTS.md        evidence checklist
```

Never committed (gitignored): `.env`, `infra/terraform.tfvars`, `infra/backend.hcl`, Terraform state, keys.

---

## 5. Run it locally (free)

Needs Docker Desktop.

```bash
cp .env.example .env      # then set ADMIN_USERNAME, ADMIN_PASSWORD and a random SESSION_SECRET (32+ chars)
docker compose up -d --build
open http://localhost:8080
```

This runs the five services (orders twice, blue and green), an **nginx container acting as the ALB** with the same path and `X-Target` routing, **moto** pretending to be DynamoDB/SQS/S3, and a worker running the real Lambda code. Local data is lost when the containers stop. Stop with `docker compose down`.

Tests (per service):

```bash
python3.12 -m venv .venv && .venv/bin/pip install -r services/orders/requirements.txt -r services/orders/requirements-dev.txt
(cd services/orders && ../../.venv/bin/python -m pytest -q)
```

---

## 6. Deploy to AWS from zero

Needs: AWS CLI v2 signed in as an IAM user (not root; `aws login`), Terraform ≥ 1.11, Docker, `jq`.

```bash
aws login --profile cc-taha && export AWS_PROFILE=cc-taha

# 1. Once: the Terraform state bucket (versioned, private)
scripts/bootstrap-state.sh
cp infra/backend.hcl.example infra/backend.hcl              # set bucket + region
cp infra/terraform.tfvars.example infra/terraform.tfvars    # set project_name, github repo, admin login

# 2. Image repositories first, so images exist before the services start
cd infra
terraform init -backend-config=backend.hcl
terraform apply -target=aws_ecr_repository.this

# 3. Build and push the five images (tag "initial")
cd .. && PROJECT_NAME=cc-taha scripts/push-images.sh

# 4. Everything else (about 121 resources, 10-15 minutes)
cd infra && terraform plan && terraform apply
terraform output app_url
```

Then set the GitHub secrets `AWS_ROLE_ARN` (from `terraform output`) and `AWS_REGION`, and the repo variable `PROJECT_NAME`. Run the **whoami** workflow once to prove the OIDC login works.

**AWS Academy Learner Lab:** set `lab_role_arn` in `terraform.tfvars`. Terraform then creates no IAM roles or OIDC provider and uses that role everywhere, and the workflows use the `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_SESSION_TOKEN` secrets instead of OIDC. Those session keys expire with the lab session and must be pasted again.

**Cost while running:** about **$0.16/hour** (NAT Gateway, ALB, 6 small Fargate tasks). DynamoDB, SQS, Lambda and S3 cost almost nothing at demo volume.

---

## 7. CI/CD pipeline

### Pull requests — `pr.yml`
| Check | What it does |
|---|---|
| `test (frontend/users/products/orders/receipts)` | pytest per service (71 tests; AWS faked with moto) |
| `checkov` | IaC security scan of `infra/`, `soft_fail: false` (358 passed, 0 failed, 26 justified skips) |
| `terraform-validate` | `terraform fmt -check`, `init -backend=false`, `validate` |

Branch protection on `main` requires all seven. The PR workflow has **no AWS credentials**.

### Deploys — `deploy.yml` (push to `main` touching `services/**`, or run by hand)
1. Detect which services changed; only those are built.
2. `docker build --build-arg APP_VERSION=<short SHA>` on an ARM runner.
3. **Trivy**: fails on fixable CRITICAL/HIGH vulnerabilities.
4. Push to ECR with the SHA as an immutable tag.
5. **frontend, users, products, receipts** → `scripts/deploy-rolling.sh`: new task definition revision, `update-service`, wait until stable, confirm the new revision is primary with rollout `COMPLETED` (the ECS circuit breaker may have rolled back), smoke-test the health path.
6. **orders** → `scripts/deploy-bluegreen.sh`:
   1. Read the weighted rule: the copy at weight 100 is **live**, the other is **idle**.
   2. Deploy the new image to the **idle** copy only. If it doesn't become healthy, stop without touching traffic.
   3. Smoke-test the idle copy directly with the header `X-Target: <idle>`.
   4. **Canary:** idle/live weights **10/90 → 50/50 → 100/0**. At each step, wait 60 s, send 50 real `GET /api/orders` requests, and read CloudWatch `HTTPCode_Target_5XX_Count` for the idle target group. **Any error → rollback** (live 100 / idle 0) and the job fails.
   5. On success: "`<idle>` is now LIVE (version X). `<live>` is standby." The next release goes to the other copy.

AWS access uses **GitHub OIDC**: a role trusted only for this repository's `main` branch, with permissions limited to our repositories, services, the one orders rule and `/cc-taha/*` parameters.

---

## 8. Runbook

| Task | How |
|---|---|
| Release a change | Open a PR → checks pass → merge. The deploy runs on its own. |
| Watch a release | Actions → deploy run → `deploy (orders)` → step "Deploy (blue/green + canary)". Or log in as admin → **Live system**. |
| Which orders copy is live? | `curl -s http://<ALB>/api/orders/health` → `color`, `version` |
| Test the idle copy | `curl -s -H "X-Target: green" http://<ALB>/api/orders/health` |
| Manual rollback | Re-run the previous successful deploy, or `aws elbv2 modify-rule` to set the old copy back to weight 100 |
| Watch traffic during a demo | `scripts/loadtest.sh <ALB DNS>` (status and copy of every request, summary on Ctrl+C) |
| Change the admin password | Edit `infra/terraform.tfvars`, bump `login_secrets_version`, `terraform apply`, then force a new deployment of the users service |
| Check for drift | `cd infra && terraform plan` should report no changes |
| Demos | See [DEMO.md](DEMO.md): security gate, automatic rollback, good deploy, drift, private subnets |

---

## 9. Cleanup

```bash
cd infra && terraform destroy
```

Destroys everything (127 resources), including the image repositories, the receipts bucket and the tables (`force_delete` / `force_destroy` are set). The KMS key enters a 7-day deletion wait. Only the state bucket is left (pennies a month); delete it with `aws s3 rb s3://<bucket> --force` after emptying its versions if the project is finished for good.

Check that nothing billable is left:

```bash
aws elbv2 describe-load-balancers --query 'length(LoadBalancers)'
aws ec2 describe-nat-gateways --filter Name=state,Values=available --query 'length(NatGateways)'
aws ec2 describe-addresses --query 'length(Addresses)'
aws ecs list-clusters --query 'length(clusterArns)'
```

---

## 10. Security

- **No root account and no long-lived access keys:** the laptop uses `aws login` (temporary credentials); GitHub uses OIDC.
- **One IAM role per service**, limited to its own table, queue or bucket path. The frontend has no permissions; the receipt Lambda can only write, the receipts service can only read. No `*:*` anywhere.
- **Private subnets**, no public IPs, and a security group that only accepts traffic from the load balancer's security group.
- **Encryption** with one customer-managed KMS key (rotation on) for DynamoDB, S3, SQS, ECR, logs, Lambda and secrets.
- **Secrets** are never in the code, the images or the Terraform state (ephemeral variables + write-only SSM arguments).
- **Application:** salted scrypt password hashes, signed `HttpOnly` / `SameSite=Strict` cookies, access checks in every service, prices and stock checked on the server.
- **Pipeline gates:** Checkov, Trivy, unit tests, branch protection, non-root read-only containers.

---

## 11. Known limitations

| Limitation | Why | Production fix |
|---|---|---|
| HTTP only, no HTTPS | No domain or certificate in a student account | Domain + ACM certificate, HTTPS listener, `Secure` cookies |
| No login rate limit or WAF | Cost | AWS WAF rate rule, or Cognito |
| One NAT Gateway, one task per service | Cost | NAT per AZ, 2+ tasks with autoscaling |
| Sessions can't be revoked early | Signed cookies, no session store | Server-side sessions or short tokens |
| Owner can push straight to `main` | Needed for the live rollback demo | Enforce branch protection for admins too |
| Table scans for order lists | Fine at demo size | A DynamoDB index per customer |
| Single environment | Cost | Separate staging environment |
| Learner Lab credentials expire | AWS Academy limitation | Personal account with OIDC (what this project uses) |
