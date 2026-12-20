# Report notes

Design decisions, the lab each comes from, and trade-offs. One line per decision, written while building; the lab mapping, trade-offs and production list are at the end.

## Design decisions log
- **No root, no access keys on the laptop (Week 3):** root is used only for account setup (with MFA); daily work uses an IAM admin user signed in with `aws login`, which gives the CLI and Terraform short-lived credentials instead of a stored access key.
- **IAM approach (Week 3):** the account is a personal AWS account (IAM user, not root, not Learner Lab), so we create our own least-privilege roles per service and a GitHub OIDC role for CI instead of using the Learner Lab `LabRole` fallback.
- **Repo hygiene (Week 3 / security):** `.gitignore` was created before the first commit so state files, `.tfvars`, `backend.hcl`, `.pem` and `.env` can never be committed.
- **Full-path routing, no prefix stripping (Week 6/9 ALB):** each service serves its own full path (`/api/users/...`, `/api/orders/...`) because ALB path rules forward the path unchanged; this keeps the ALB config simple and the services self-describing.
- **Per-service health endpoints (Week 6/9 ALB/HA):** `/health`, `/api/users/health`, `/api/orders/health` return `status`, `service`, `version` and `color`, so the same endpoint serves the ALB health check, the pipeline smoke test and the "which copy answered" demo box.
- **Version baked into the image (Week 8):** `APP_VERSION` is a Docker build arg (the git SHA), so the image itself is the versioned artifact; `COLOR` comes from the task definition so one image can run as either blue or green.
- **Hardened Dockerfiles (Week 8 / security):** `python:3.12-slim`, `apt-get upgrade` for OS fixes, pinned Python packages, non-root user (uid 10001), `HEALTHCHECK` via Python `urllib` (no curl installed = smaller attack surface). `APP_VERSION` is declared late so a new SHA does not rebuild the apt/pip layers.
- **One gunicorn worker, 4 threads:** enough for a demo on 0.25 vCPU, and cheap. The services keep nothing in memory (data is in DynamoDB), so more workers or more tasks would work without code changes.
- **SQS only when `QUEUE_URL` is set (Week 7):** orders publishes each new order to SQS in the cloud and just logs locally, so the same image runs in both places with no code change; boto3 is imported lazily and gets credentials from the task role (no keys in the container).
- **`DEMO_BREAK_ORDERS` demo switch:** breaks only `GET /api/orders` and leaves `/api/orders/health` at 200, proving that health checks alone are not enough and that the canary stage (real-traffic probes + CloudWatch 5xx) is what catches a bad release.
- **Local nginx "ALB":** `docker-compose.yml` runs nginx on :8080 with the same path rules and the same `X-Target: blue|green` header routing as the real ALB, plus two orders copies (blue/green) from one image, so routing can be tested for free before touching AWS.
- **Frontend uses same-origin relative URLs and `textContent`:** no CORS configuration is needed behind one ALB, and user input is never inserted as HTML (no XSS).

### Phase 2 (Terraform)
- **Custom VPC, 2 public + 2 private subnets in 2 AZs, IGW, route tables (Week 5):** ALB and NAT live in public subnets; Fargate tasks live in private subnets with no route from the internet.
- **One NAT Gateway, not one per AZ (Week 5):** saves ~$1/day. Trade-off: if that AZ fails, private tasks lose outbound access (ECR pulls, SQS). Production would use one NAT per AZ.
- **`map_public_ip_on_launch = false` and `assign_public_ip = false` (Week 5):** nothing gets a public IP by accident; tasks are reachable only through the ALB.
- **Default security group locked down + VPC Flow Logs (Week 5):** the default SG has no rules so it cannot be used by mistake; flow logs record accepted/rejected traffic as audit evidence.
- **SG-references-SG (Week 6/9):** `services-sg` allows port 8000 only from `alb-sg` (not from a CIDR), and `alb-sg` may only send to `services-sg` on 8000. Services egress is HTTPS only (ECR, SQS, CloudWatch via the NAT).
- **Target type `ip`, deregistration delay 30 s, per-service health checks (Week 6/9):** Fargate `awsvpc` tasks register by IP; 30 s draining keeps deploys fast; each target group checks that service's own `/health` path.
- **Path routing + header test rules + weighted rule (Week 6/9):** `/api/users*` -> users, `/api/orders*` -> weighted blue/green, `X-Target: blue|green` reaches one copy directly (used to smoke-test the idle copy before it gets real traffic), default -> frontend.
- **`ignore_changes = [action]` on the weighted rule (Lab 10, drift):** after the first apply the pipeline owns the weights. Without this, `terraform plan` would report the pipeline's weight change as drift and try to reset traffic to blue 100 / green 0, possibly sending users back to an old version.
- **`ignore_changes = [task_definition]` on ECS services (Lab 10):** the pipeline registers new task definition revisions; without this, `terraform apply` would roll every service back to the `initial` image. Terraform owns the *shape* of the infra, the pipeline owns *which version* runs.
- **ECS circuit breaker with rollback:** if new tasks fail to start or fail health checks, ECS rolls back to the last working revision by itself; the deploy scripts also check `rolloutState`.
- **Fargate ARM64 (Graviton):** ~20% cheaper than x86 Fargate, and images build natively on the Apple Silicon laptop (no slow emulation). CI will use GitHub's free ARM runners for public repos.
- **Read-only root filesystem on every task (Week 8 / security):** a compromised app cannot modify its own code or drop files; gunicorn writes its heartbeat to `/dev/shm`. Tested locally with `read_only: true` in docker-compose.
- **Separate execution role and task roles (Week 3):** the execution role (ECS agent) can only pull our images, read the login secrets and write our log group; the task role (app code) is per service: the frontend gets **no AWS permissions at all**, and each other service gets only its own table, queue or bucket path (details in the upgrade section below).
- **No `*` resources except APIs that cannot be scoped (Week 3):** `ecr:GetAuthorizationToken`, `ecs:RegisterTaskDefinition`/`DescribeTaskDefinition`, ELB `Describe*`, `cloudwatch:GetMetricStatistics` do not support resource-level permissions in AWS, so they are grouped in one clearly labelled statement; everything else is pinned to our ARNs.
- **`aws:SourceAccount` in every service trust policy (Week 3):** prevents the "confused deputy" problem (another account tricking an AWS service into using our role).
- **`iam:PassRole` limited to our roles and to `ecs-tasks.amazonaws.com` (Week 3):** the pipeline cannot hand a more powerful role to a task.
- **GitHub OIDC role trusted only for `repo:<owner>/<repo>:ref:refs/heads/main` (Week 3):** no long-lived keys in GitHub; a fork, a PR branch or another repo cannot assume the role.
- **Lambda role is write-only on S3 (Week 7):** `s3:PutObject` on `receipts/*` only; it cannot read, list or delete receipts.
- **One customer-managed KMS key, rotation on:** encrypts S3, SQS (+DLQ), ECR, CloudWatch log groups and the Lambda environment. The key policy lets CloudWatch Logs use it only for this project's log groups. Costs ~$1/month prorated.
- **Receipts bucket (Week 4):** private, Block Public Access on, ACLs disabled (BucketOwnerEnforced), versioned, KMS-encrypted, HTTPS-only bucket policy, lifecycle rule to expire old versions. `force_destroy = true` so the demo stack can be destroyed.
- **SQS with a dead-letter queue + partial batch responses (Week 7):** a bad message is retried 3 times then parked in the DLQ instead of blocking the queue; only failed messages in a batch are retried. Visibility timeout = 6x the Lambda timeout (AWS guidance).
- **ECR: immutable tags, scan on push, lifecycle policy (Week 8):** a tag (git SHA) always means the same image; images are scanned when pushed; only the newest 15 are kept. `force_delete` lets `terraform destroy` clean up.
- **SSM Parameter Store hand-off:** Terraform writes cluster/service names, rule and target group ARNs, ALB suffix/DNS and ECR URLs under `/<project>/`; the pipeline only reads them, so CI never needs Terraform state or apply rights.
- **S3 backend with `use_lockfile = true` (Lab 10):** state is stored remotely, versioned and encrypted; Terraform ≥ 1.10 locks it with a lock file in S3, so no DynamoDB table is needed. `bootstrap-state.sh` creates the bucket once (chicken-and-egg: Terraform cannot store its state in a bucket it has not created yet).
- **`project_name` validated to ≤ 15 characters:** ALB and target group names are limited to 32 characters (`cc-taha-orders-green` = 20).
- **`desired_count = 1` per service:** to keep the demo cheap. The data is in DynamoDB and the subnets span 2 AZs, so raising it to 2 gives real high availability (Week 6/9) with no code change.

### Phase 4 (GitHub + OIDC)
- **OIDC instead of access keys (Week 3):** GitHub Actions gets a short-lived token from GitHub, AWS STS checks it against the OIDC provider and the role's trust policy, and returns 1-hour credentials. Nothing secret is stored in GitHub: `AWS_ROLE_ARN` is only an identifier and is useless outside this repo's `main` branch.
- **GitHub's immutable OIDC subject (Week 3):** this repo's tokens carry `repo:TahaShafique11@191998595/cloud-bluegreen@1494940965:ref:refs/heads/main` (permanent numeric owner and repo IDs). The first `whoami` run failed with "Not authorized to perform sts:AssumeRoleWithWebIdentity" because the role trusted the old name-only format; we matched the trust policy to the new format (`github_oidc_subject_prefix`). Benefit: if the repo were renamed or deleted and someone re-created the same name, their workflows still could not assume our role.
- **`whoami.yml` kept as evidence:** a manual workflow that runs `sts get-caller-identity` and reads one SSM parameter, proving both the OIDC login and the narrow pipeline permissions. It already contains the Learner Lab fallback (`HAS_ROLE` job env + two conditional credential steps).
- **Branch protection on `main`:** changes go through a pull request, and the seven `pr.yml` checks (`test (frontend|users|products|orders|receipts)`, `checkov`, `terraform-validate`; five when there were three services) must pass before merging; force pushes and branch deletion are blocked. Trade-off: "include administrators" is off so the owner can push directly for the deploy demos; for other contributors the security gate is mandatory.
- **Actions pinned to release tags:** e.g. `aws-actions/configure-aws-credentials@v6.3.2`, so a new major version cannot change pipeline behaviour unexpectedly (a full commit SHA would be stricter still).

### Phase 5 (PR pipeline)
- **Three independent jobs, all required by branch protection:** `test` (matrix over the 5 services, pytest on Python 3.12), `checkov` (IaC security scan of `infra/`, `soft_fail: false`) and `terraform-validate` (`fmt -check`, `init -backend=false`, `validate`). A PR can only merge when all seven checks are green.
- **Shift-left security (Week 3 / Lab 10):** an insecure change is caught at review time, before anything reaches AWS. Demo: PR #2 added SSH (port 22) from 0.0.0.0/0 to the services SG; Checkov failed it with CKV_AWS_24 and GitHub marked the PR `BLOCKED`. It was closed without merging. PR #1 (the pipeline itself) passed all five checks and merged cleanly.
- **The PR pipeline has no cloud credentials:** `permissions: contents: read`, no AWS login, `terraform init -backend=false`. A malicious PR cannot reach AWS or the state file. Only `deploy.yml` on `main` can assume the deploy role (OIDC trust is `main`-only).
- **Checkov version pinned to match local (3.4.15):** `checkov-action@v12.3151.0`. Unpinned, a new Checkov release could add rules and suddenly fail unrelated PRs (this happened locally with CKV_AWS_394 in Phase 2); upgrading is a deliberate change.
- **`fail-fast: false` and `concurrency` with `cancel-in-progress`:** every service's test result is visible even if one fails, and pushing a new commit to a PR cancels the outdated run (saves runner minutes).

### Phase 6 (deploy pipeline)
- **The image is the artifact (Week 8):** built once per commit, tagged with the short git SHA (also baked in as `APP_VERSION`), pushed to immutable ECR tags; the same image moves through smoke test, canary and live. Health responses show the SHA, so we can prove which build answers.
- **Pipeline reads infra from SSM, never runs Terraform (Lab 10 + Week 3):** the deploy role can only register task definitions, update our services, modify the one orders rule and read `/cc-taha/*`, which is far less than `terraform apply` would need.
- **Rolling for frontend/users, blue/green for orders:** rolling is cheap (one copy) and ECS + the circuit breaker already replace tasks safely. Orders is the service we treat as risky, so it gets two full copies and a gradual weighted shift with an instant rollback (flip the weights back, no redeploy). Trade-off: blue/green doubles the orders compute cost.
- **"Stable" is not proof:** after `services-stable`, the scripts check that the PRIMARY deployment is OUR new revision with `rolloutState` COMPLETED, because a circuit-breaker rollback also ends stable (on the old revision). The first real run showed `rolloutState` flips to COMPLETED about 1 s after the waiter returns, so the scripts poll for it (up to 5 min).
- **Smoke test is health-only, on purpose:** the idle copy is checked with `X-Target: <idle>` for 200 + the expected version. Functional errors (a healthy task that returns 500 on real requests) are left to the canary, which is the point of Phase 7's rollback demo. Production would also smoke-test real endpoints before sending any user traffic.
- **Canary 10 -> 50 -> 100 with two signals (Week 6/9 ALB):** per step, 50 real `GET /api/orders` requests through the normal path (client view) plus CloudWatch `HTTPCode_Target_5XX_Count` for the idle target group (server view). Any failure sets live 100 / idle 0 and fails the job; a `trap` also rolls back if the job dies mid-canary. Trade-off: about 1 minute per step is fast for a demo; production would hold longer and watch latency too.
- **Weights changed by the pipeline, ignored by Terraform (Lab 10 drift):** `ignore_changes = [action]` on the weighted rule means `terraform plan` doesn't try to put blue back to 100 after every deploy.
- **Trivy gate:** fixable CRITICAL/HIGH fail the build before anything reaches ECR (`ignore-unfixed` so we're not blocked by CVEs that have no fix yet). It found CVE-2025-47273 in the setuptools copy that pip vendors; we removed pip and setuptools from the runtime image (the container needs no package manager), which also shrinks the attack surface.
- **One deploy at a time:** `concurrency: deploy-main` with `cancel-in-progress: false`, so a new push queues instead of killing a canary halfway. ARM runners build natively for the ARM64 Fargate tasks (no QEMU emulation).

### Phase 7 (demo rehearsal)
- **Why the rollback demo works:** the broken release is healthy (`/health` 200) but `GET /api/orders` returns 500. ECS, the ALB health check and our health-only smoke test all pass it; only the canary's real requests catch it. That shows why "healthy" is not "working", and why a canary with real traffic is worth having. In the rehearsal, 4 of 50 probes failed at 10% and traffic went back to the old copy within about a minute; the load test saw 2 errors in 381 requests.
- **Blast radius:** at 10% for about 70 s, roughly 1 in 10 users saw the bug briefly. Rolling back is only an ALB weight change (no redeploy), so it takes about a second. The bad copy keeps running with no traffic, which is useful for debugging.
- **Pushing straight to main for the demo:** the owner can bypass branch protection (admins not enforced). Through a PR, the orders unit test `test_create_and_list_order` fails with the flag set, so the PR would be blocked. The demo deliberately shows the last line of defense when a bug gets past the earlier gates.
- **Drift detection limit (Lab 10):** our SG rules are separate `aws_vpc_security_group_*_rule` resources, so `terraform plan` notices a managed rule being changed or deleted, but not a brand-new rule added by hand. Inline `ingress` blocks (which own the whole rule set) or AWS Config would catch those. We kept separate resources because inline and separate rules can't be mixed, and separate rules give clearer per-rule plans and Checkov findings.

### App upgrade (5 services + DynamoDB)
- **Two new services, each with a cloud reason:** products is the catalog; receipts reads what the Lambda wrote, so the event-driven flow (SQS -> Lambda -> S3, Week 7) is visible in the page.
- **DynamoDB instead of memory:** data survives restarts and deploys, and the blue and green orders copies share one table, so a traffic switch no longer changes which orders a user sees. On-demand billing costs almost nothing here; a typical RDS instance bills by the hour. Trade-off: lists use a full table scan, which is fine for a demo but would need an index at scale.
- **Blue and green share the data:** a new version must be able to read what the old one wrote, and the other way round, or a rollback breaks. Schema changes therefore have to be backward compatible.
- **Prices are looked up on the server:** orders reads the product from the catalog and ignores any price the browser sends, so it can't be faked. Trade-off: orders reads the products table directly, and updates the stock in it. Calling the products service instead would be cleaner ownership, but needs service-to-service networking that our "only from the ALB" security group rules out.
- **Writer and reader are separate roles (Week 3):** the Lambda can only write receipts, the receipts service can only read them.
- **Health checks don't touch the database:** otherwise a short DynamoDB problem would make ECS restart every healthy task.
- **`X-Served-By` header on orders responses:** ties each status code to the copy that produced it. The Live system tab uses it to show the canary split and errors as they happen.
- **Signed session cookie instead of a session store:** the users service checks the password and signs {id, name, role}; the other services only verify the signature. No service calls another, and a traffic switch between blue and green doesn't log anyone out, because both share the key. Trade-off: a stolen cookie can't be revoked before it expires (8 hours).
- **Every service checks access itself:** hiding a tab in the page is not security. Customers get only their own orders and receipts (404 for someone else's, so IDs can't be probed); only the admin can list customers or change stock.
- **The admin login is fixed but not in the code:** the repository is public, so it comes from the environment (private `.env` locally, encrypted SSM parameter on AWS). Same idea as "no credentials in the image" (Week 8).
- **Passwords are stored as salted scrypt hashes**, never as text.
- **Stock can't be oversold:** saving the order and lowering the stock is one DynamoDB transaction with the condition "stock >= quantity". Tested with 12 simultaneous orders for 4 plants through both copies: exactly 4 succeeded. Trade-off: the admin sets an absolute number, so a sale made while the admin is typing is overwritten.
- **Known limits of the login:** plain HTTP on the load balancer means passwords travel unencrypted (production: HTTPS + ACM and `Secure` cookies), and there is no limit on login attempts (production: WAF rate rule or Cognito).
- **Same code locally and in the cloud:** docker compose points boto3 at an emulator with `AWS_ENDPOINT_URL`, so there is no special local code path to go wrong.

Infrastructure and pipeline for the upgrade:
- **Login secrets never reach the Terraform state (Lab 10):** normally every value Terraform sets is saved in the state as plain text. `ephemeral` values plus the write-only `value_wo` argument send them to SSM without storing them, so reading the state bucket doesn't reveal the admin password. Needs Terraform 1.11.
- **ECS injects the secrets at task start (Week 8):** the task definition holds only the parameter's ARN, not its value, so `describe-task-definition` shows nothing secret.
- **Secrets live outside the pipeline's path (Week 3):** the deploy role may read `/<project>/*`; the secrets are under `/<project>-secrets/*`. Honest limit: the pipeline can register task definitions and pass the execution role, so someone who controls `main` could still start a container that receives them. Branch protection is what guards that.
- **One role per service, checked against the code (Week 3):** users can add but not change accounts, products can change stock but not add or delete products, orders can read products and take stock, receipts is read-only. No service can delete anything.
- **`s3:ListBucket` for the receipts service:** without it S3 answers 403 instead of 404 for a missing file, and the page couldn't tell "not written yet" from "not allowed".
- **DynamoDB gateway endpoint (Week 5):** database traffic stays inside AWS instead of going through the NAT, it's free, and its policy only lets our three tables through.
- **`ignore_changes = [item]` on the catalog rows (Lab 10 drift):** orders change the stock, so without this the next `terraform apply` would refill the shop. Trade-off: a price changed in `catalog.json` isn't applied to an existing table either.
- **Canary probes log in as a throwaway customer:** the orders list now needs a login. Signing up a new customer for each run means no stored password and no admin rights in the pipeline. Trade-off: each deploy leaves one "Deploy check" customer behind.
- **The canary log names the copy behind each answer:** for example `49 x blue 200, 1 x green 500`, from the `X-Served-By` header, so the log itself proves which version failed.

## Lab-by-lab mapping
| Lab | What it taught | Where it is in this project |
|---|---|---|
| **Week 3: IAM** | Users, roles, policies, least privilege | No root, no access keys (`aws login`, GitHub OIDC). One task role per service limited to its own table/queue/bucket path; frontend has none. Separate ECS execution role. Write-only Lambda role. Pipeline role trusted only for `main`, `iam:PassRole` only for our roles. `aws:SourceAccount` on every trust policy. No `*:*`. (`infra/iam.tf`) |
| **Week 4: EC2 / S3** | Buckets, access control, encryption | Receipts bucket: private, Block Public Access, ACLs disabled, versioning, KMS, HTTPS-only policy, lifecycle rule. Terraform state bucket: versioned, private. (`infra/notify.tf`, `scripts/bootstrap-state.sh`) |
| **Week 5: VPC** | Subnets, IGW, NAT, route tables | Custom VPC `10.0.0.0/16`, 2 public + 2 private subnets in 2 AZs, IGW, one NAT, route tables, DynamoDB gateway endpoint, Flow Logs, locked default SG, no public IPs. (`infra/network.tf`) |
| **Week 6/9: ALB and high availability** | Target groups, health checks, routing, SGs | ALB in 2 AZs, 6 target groups with per-service `/health` checks, path rules, `X-Target` header rules, weighted blue/green rule, `services-sg` accepts only `alb-sg`, 30 s deregistration, ECS circuit breaker. (`infra/alb.tf`, `infra/security.tf`, `infra/ecs.tf`) |
| **Week 7: Serverless** | Lambda, event-driven design | Orders → SQS (+DLQ) → Lambda `notify` → S3 receipt; partial batch failures; receipts service reads the result. (`infra/notify.tf`, `lambda/notify/handler.py`) |
| **Week 8: "the server builds itself"** | Immutable artifacts, no credentials on compute | The Docker image is the artifact, tagged with the git SHA in immutable ECR tags; containers get credentials only from their task role and secrets from SSM at start-up; non-root, read-only filesystem. (`services/*/Dockerfile`, `.github/workflows/deploy.yml`) |
| **Lab 10: Terraform** | Infrastructure as code, state, drift | All 127 resources are Terraform; remote S3 state with lock file; `terraform plan` detects drift; `ignore_changes` where the pipeline or the app owns a value (weights, task definitions, stock); secrets kept out of state with ephemeral + write-only values; Checkov and `validate` on every PR. (`infra/`) |

## Checkov skips
Checkov runs with `soft_fail: false`: **358 passed, 0 failed, 26 skipped** (26 skipped instances of 21 rules). Each skip is written inline as `#checkov:skip=<ID>:<reason>` next to the resource. They fall into four groups:

**1. No domain / HTTPS (intentional for the demo; production adds HTTPS + ACM)**
| Check | Resource | Why it is skipped |
|---|---|---|
| CKV_AWS_260 | `alb_http` SG rule | The ALB is the public entry point, so port 80 from 0.0.0.0/0 is intended. |
| CKV_AWS_2 | HTTP listener | No domain or ACM certificate, so no HTTPS listener. |
| CKV_AWS_103 | HTTP listener | TLS policy only applies to HTTPS listeners. |
| CKV2_AWS_20 | ALB | HTTP->HTTPS redirect needs an HTTPS listener. |
| CKV_AWS_378 | target groups | ALB->task traffic stays in private subnets; TLS would terminate at the ALB. |

**2. Cost / complexity not justified for a short-lived demo (listed under "what production would add")**
| Check | Resource | Why it is skipped |
|---|---|---|
| CKV2_AWS_28 | ALB | A WAF costs extra. |
| CKV_AWS_91 | ALB | Access logs need a separate SSE-S3 log bucket; the canary uses CloudWatch metrics. |
| CKV_AWS_65 | ECS cluster | Container Insights adds per-metric charges; ALB metrics (free) drive the canary. |
| CKV_AWS_18 | receipts bucket | Access logging needs a second log bucket. |
| CKV_AWS_144 | receipts bucket | Cross-region replication doubles cost. |
| CKV2_AWS_62 | receipts bucket | No consumer needs S3 event notifications. |
| CKV_AWS_272 | Lambda | Code signing needs AWS Signer profiles. |
| CKV_AWS_50 | Lambda | X-Ray not needed for a single-step notifier. |

**3. The check does not fit how this resource is used**
| Check | Resource | Why it is skipped |
|---|---|---|
| CKV_AWS_150 | ALB | Deletion protection off so `terraform destroy` can stop the hourly cost. |
| CKV_AWS_117 | Lambda | It only calls SQS/S3 public endpoints; a VPC adds NAT traffic and cold starts for no gain. |
| CKV_AWS_116 | Lambda | A function DLQ is for async invokes; SQS-triggered failures go to the queue's DLQ (configured). |
| CKV_AWS_115 | Lambda | Account concurrency limit is 10 and AWS requires 10 unreserved, so reserved concurrency is impossible. |
| CKV2_AWS_34 | SSM parameters | Values are non-secret names/ARNs, so `String` is correct. |

**4. False positives on the KMS key policy**
| Check | Resource | Why it is skipped |
|---|---|---|
| CKV_AWS_109, CKV_AWS_111, CKV_AWS_356 | KMS key policy | In a key policy, `Resource "*"` means "this key"; the root statement is the AWS-documented default that delegates control to IAM. |

**Findings fixed instead of skipped (cheap wins):** subnets don't auto-assign public IPs, the default SG is locked down, VPC Flow Logs are on, `drop_invalid_header_fields` is on the ALB, every SG rule has a description, tasks use a read-only root filesystem and no public IP, ECR has immutable tags + scan on push + KMS, S3/SQS/logs/Lambda env use a customer-managed KMS key with rotation, log groups keep 365 days, the bucket has versioning + lifecycle + HTTPS-only policy, the queue has a DLQ, and the AZs are pinned by name (CKV_AWS_394).

## Trade-offs
| Decision | Chosen | Alternative | Why |
|---|---|---|---|
| Release strategy | Blue/green + canary for orders, rolling for the rest | Blue/green for everything, or rolling only | Blue/green gives an instant rollback (weights flip, no redeploy) but doubles that service's compute. We spend that on the one service we treat as risky; ECS rolling + circuit breaker is safe enough for the others. |
| Canary steps | 10% → 50% → 100%, ~1 min each, 50 probes + CloudWatch 5xx | Longer holds, more metrics (latency) | Fast enough for a live demo; two signals (client view and server view). Production would hold longer and add latency and error-rate alarms. |
| CI authentication | GitHub OIDC role | Access keys stored as GitHub secrets | Nothing long-lived to leak; credentials last one hour and only `main` of this repo can get them. |
| Who applies Terraform | The laptop | The pipeline | Applying infra from CI needs a near-admin role. Keeping CI to deploy-only permissions follows least privilege; the pipeline reads what it needs from SSM. |
| `ignore_changes` | On rule weights, task definitions, catalog stock | Let Terraform own everything | The pipeline and the app legitimately change those values. Without it, every `terraform apply` would reset traffic, roll images back or refill stock. Trade-off: Terraform no longer reports those fields as drift. |
| Compute | ECS Fargate | EC2 instances, EKS | No servers to patch or scale; per-task IAM and security groups. EC2 is cheaper at steady scale but needs patching; EKS adds a control-plane fee and much more complexity than 5 services need. |
| NAT | One NAT Gateway | One per AZ | Saves about $1/day. If its AZ fails, private tasks lose outbound access until it recovers. |
| Database | DynamoDB on-demand | RDS | No hourly cost, no instance to run, shared by blue and green. Trade-off: no SQL joins, and listing uses scans. |
| Sessions | Signed cookies | Session store (Redis/DynamoDB) | No service-to-service calls and no extra infrastructure; switching blue/green never logs anyone out. Trade-off: a cookie can't be revoked before it expires. |
| Checkov skips | 26 inline skips with reasons | Make every check pass | Some checks need a domain (HTTPS), cost money (WAF, logs, replication) or don't fit (Lambda in VPC). Each skip is written next to the resource and listed above. |
| Smoke test | Health only | Full functional test before any traffic | Deliberate, to show that the canary with real traffic catches what health checks miss. Production would do both. |

## What production would add
- **HTTPS:** a domain, an ACM certificate, an HTTPS listener with an HTTP→HTTPS redirect, and `Secure` cookies.
- **AWS WAF** on the ALB, with a rate limit on the login paths.
- **A NAT Gateway per AZ** and **2+ tasks per service with autoscaling** (ECS service autoscaling on CPU or request count).
- **A staging environment** that every release passes through before production.
- **Monitoring:** Container Insights, ALB access logs, CloudWatch alarms and dashboards, X-Ray tracing; canary decisions on latency and error-rate alarms too.
- **Data:** DynamoDB indexes for per-customer queries, backups/PITR policies, and a managed user directory (Cognito) instead of our own login.
- **Governance:** branch protection enforced for admins, signed commits, actions pinned to commit SHAs, AWS Config rules for drift that Terraform can't see.
