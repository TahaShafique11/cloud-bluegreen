# Demo script

Four short demos. Demos 2 and 3 were rehearsed for real in Phase 7 (results at the bottom).
Commands are for macOS/Linux, run from the repo root. Windows: `scripts\loadtest.ps1` instead of `scripts/loadtest.sh` (written for PowerShell 5.1/7 but **not tested**; the bash version is the tested one).

## Before you start (5 min)

1. Log in to AWS (the session lasts a few hours):
   ```bash
   aws login --profile cc-taha
   export AWS_PROFILE=cc-taha
   ```
2. Check the stack is up. If it was destroyed, rebuild it first (README runbook, about 15 min):
   ```bash
   aws ssm get-parameter --name /cc-taha/alb/dns_name --query Parameter.Value --output text
   ```
3. Up to date and clean:
   ```bash
   git switch main && git pull
   grep -n '^DEMO_BREAK_ORDERS' services/orders/app.py    # must say False
   ```
4. Which orders copy is live right now (the next deploy goes to the other one):
   ```bash
   for i in $(seq 10); do curl -s "http://$(aws ssm get-parameter --name /cc-taha/alb/dns_name --query Parameter.Value --output text)/api/orders/health" | jq -r '"\(.color) \(.version)"'; done | sort | uniq -c
   ```
5. Open three windows: **Terminal 1** (load test), **Terminal 2** (git), **browser** on the repo's **Actions** tab.

---

## Demo 1: security gate (about 3 min, no AWS changes)

**Say:** "Every change goes through a pull request. Checkov scans the Terraform, and an insecure change can't be merged."

```bash
git switch -c demo-insecure-ssh
cat >> infra/security.tf <<'EOF'

resource "aws_vpc_security_group_ingress_rule" "services_ssh_anywhere" {
  security_group_id = aws_security_group.services.id
  description       = "DEMO: SSH from anywhere (insecure)"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = "0.0.0.0/0"
}
EOF
git commit -am "Demo: open SSH to the internet"
git push -u origin demo-insecure-ssh
gh pr create --fill
gh pr checks --watch
```

**The audience sees:** `checkov` **fails** with `CKV_AWS_24` ("Ensure no security groups allow ingress from 0.0.0.0:0 to port 22"); the other 6 checks pass; the PR page says **Merging is blocked**. Nothing reached AWS.

Clean up:
```bash
gh pr close --delete-branch
git switch main && git branch -D demo-insecure-ssh
```

---

## Demo 2: automatic rollback (about 10 min)

**Say:** "This release is healthy but broken: the orders list returns 500 while `/health` still says OK. The deploy and the smoke test won't notice. The canary will, using real traffic, and it rolls back on its own."

**Terminal 1** (leave it running for demos 2 and 3):
```bash
scripts/loadtest.sh
```
It signs up a test customer, then prints one line about every second: the status of `GET /api/orders` and which copy answered that same request.

**Second browser tab:** log in to the shop as **admin** and open **Live system**. It shows the same thing as a picture: the blue/green split and errors in red.

**Terminal 2:**
```bash
sed -i '' 's/^DEMO_BREAK_ORDERS = False/DEMO_BREAK_ORDERS = True/' services/orders/app.py   # Linux: sed -i 's/.../'
git commit -m "Demo: release with a broken orders list" services/orders/app.py
git push origin main
```
(You push straight to `main` as the repo owner, which branch protection allows for admins, to simulate a bug that got past review. Through a PR, the orders unit tests would have caught this one.)

**Browser:** Actions → the new `deploy` run → `deploy (orders)` job → step **Deploy (blue/green + canary)**.

**The audience sees (in order):**
1. Build, Trivy and push pass (about 3 min).
2. `Current weights: ... LIVE=<live>, IDLE=<idle>` and the new version deployed to the **idle** copy only (2 to 3 min). The load test stays all `200`, with the live color.
3. `Smoke test passed on <idle> (X-Target header)`: health is fine, so the broken release gets through.
4. `Traffic now: <idle> 10% / <live> 90%`: the load test shows a few red `!! 500` lines, always next to the idle color, and the Live system tab shows red blocks while the idle copy still says "Healthy".
5. After about 1 min: `Probes: 50 x GET /api/orders -> N non-2xx (45 x blue 200, 5 x green 500)`, then **`ROLLBACK`** and `Rolled back. <live> is LIVE (100%)`. The job turns red.
6. The load test is back to all `200` from the old color/version. Stop it with Ctrl+C to show the summary (a handful of errors out of a few hundred).

**Say:** "Only about 10% of requests, for about a minute, saw the bug. Rolling back is just flipping the ALB weights back, so it's instant. The broken copy stays idle with no traffic."

(Small chance: if none of the 50 probes hit the broken copy at 10%, the CloudWatch 5xx check or the 50% step catches it instead. The rollback just happens one step later.)

---

## Demo 3: good deploy (about 10 min)

**Say:** "Fix the bug and ship again. Same pipeline, and this time it goes all the way."

**Terminal 2:**
```bash
sed -i '' 's/^DEMO_BREAK_ORDERS = True/DEMO_BREAK_ORDERS = False/' services/orders/app.py
git commit -m "Demo: fix the orders list" services/orders/app.py
git push origin main
```

**The audience sees:**
1. The new version deployed to the same idle copy (the one that was broken), and the smoke test passes.
2. `Traffic now: 10%` -> `Probes ... 0 non-2xx` -> `CloudWatch ... 0` -> `Step 10% OK`, then 50%, then 100%.
3. In the load test, the "answered by" column changes color and version: first a few lines with the new color and SHA, then about half, then all of them. No red lines.
4. The end of the log: **`<idle> is now LIVE (version <sha>). <live> is standby.`**

Check it from the terminal:
```bash
for i in $(seq 10); do curl -s "http://$(aws ssm get-parameter --name /cc-taha/alb/dns_name --query Parameter.Value --output text)/api/orders/health" | jq -r '"\(.color) \(.version)"'; done | sort | uniq -c
```

---

## Demo 4 (optional extras)

### 4a. Drift detection (Lab 10) - not rehearsed
1. Console: EC2 -> Security Groups -> `cc-taha-services-sg` -> Inbound rules -> **Edit inbound rules** -> change the **description** of the port 8000 rule (for example to `changed by hand`) -> Save.
2. ```bash
   cd infra && terraform plan
   ```
   **Expected:** `~ description = "changed by hand" -> "App port, only from the ALB security group"` and `Plan: 0 to add, 1 to change, 0 to destroy`. Terraform noticed the manual change and offers to put it back.
3. Put it back: `terraform apply` (shows the same plan; confirm).

**Honest caveat for the viva:** our rules are separate `aws_vpc_security_group_*_rule` resources, so Terraform tracks the rules it created. A **brand-new** rule added by hand is *not* in the state and `terraform plan` does not show it. Catching those needs the inline `ingress` blocks of `aws_security_group`, which own the whole rule set, or AWS Config. Also note: the orders rule's weights are changed by the pipeline on purpose, and `ignore_changes = [action]` stops Terraform from reporting that as drift.

### 4b. The services are private
```bash
CL=$(aws ssm get-parameter --name /cc-taha/cluster_name --query Parameter.Value --output text)
for t in $(aws ecs list-tasks --cluster "$CL" --query 'taskArns[]' --output text); do
  aws ecs describe-tasks --cluster "$CL" --tasks "$t" \
    --query 'tasks[0].[group, attachments[0].details[?name==`privateIPv4Address`].value | [0]]' --output text
done
aws ec2 describe-network-interfaces --filters Name=group-name,Values=cc-taha-services-sg \
  --query 'NetworkInterfaces[].[PrivateIpAddress, Association.PublicIp || `NO-PUBLIC-IP`]' --output table
```
**Expected:** every task has a `10.0.10.x` / `10.0.11.x` address and `NO-PUBLIC-IP`. The only way in is through the ALB, because `services-sg` only accepts the ALB's security group.

---

## Rehearsal results (Phase 7, 2026-12-13, times PKT)

_These runs are from the earlier 3-service version. The 5-service version was rehearsed locally only (2026-12-15: real canary script, stand-in for AWS: the broken release rolled back at 10%, the good one went 10 -> 50 -> 100). Rehearse again on AWS after the rebuild._

Start: green live (`c2eaaf1`), blue standby. `loadtest.sh` ran the whole time: **381 requests, 379 OK, 2 errors.**

**Demo 2, rollback** ([run 49119342108](https://github.com/TahaShafique11/cloud-bluegreen/actions/runs/49119342108), commit `80076c6`, job red as intended)
| Time | Pipeline log | Load test |
|---|---|---|
| 19:07 | `LIVE=green, IDLE=blue`, broken version registered as `cc-taha-orders-blue:2` | all 200, green |
| 19:10 | `Smoke test passed on blue` (health OK, so the bug got through) | all 200, green |
| 19:10 | `Traffic now: blue 10% / green 90%` | 2 health lines from `blue 80076c6` |
| 19:11 | `Probes: 50 x GET /api/orders -> 4 non-2xx` -> **`ROLLBACK`** -> `blue 0% / green 100%` | **2 x 500** (19:11:33, 19:11:52), then all 200 |

**Demo 3, good deploy** ([run 49119941464](https://github.com/TahaShafique11/cloud-bluegreen/actions/runs/49119941464), commit `6e2de0d`, green)
| Time | Pipeline log | Health answers that minute |
|---|---|---|
| 19:16 | `Smoke test passed on blue`, version `6e2de0d` | 28 green |
| 19:16 | 10%: probes 0 non-2xx, CloudWatch 0, `Step 10% OK` | 3 blue / 24 green |
| 19:17 | 50%: probes 0 non-2xx, CloudWatch 0, `Step 50% OK` | 19 blue / 8 green |
| 19:18 | 100%: probes 0 non-2xx, CloudWatch 0, `Step 100% OK` | 24 blue / 3 green |
| 19:20 | **`blue is now LIVE (version 6e2de0d). green is standby.`** | 16 blue |

Timing: each push took about 7 to 8 min (build + Trivy + push about 3 min, deploy to the idle copy about 3 min, canary 1 to 4 min). After this rehearsal, **blue is live**, so the next orders deploy goes to green.
