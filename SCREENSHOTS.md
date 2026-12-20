# Screenshot checklist

Evidence for the report. The figure numbers match `report/` (Word and PDF). Items marked **(AWS)** need the stack running, so take them in the same rebuild session as the video. Region: **N. Virginia (us-east-1)**, account 7429-1297-0381.

Status on 2026-12-20: the stack is destroyed. GitHub and app screenshots are done and already in the report; AWS console ones are waiting for the next rebuild.

## Already in the report
- [x] PR #5: all 7 checks green and merged
- [x] PR #2: Checkov failing (CKV_AWS_24) and merging blocked (the security gate)
- [x] Actions: list of deploy runs (green deploys, red rollback)
- [x] Deploy run with all five services deployed (rolling + blue/green)
- [x] `deploy (orders)` log of the rollback demo: `Traffic now: green 10%`, `4 x green 500`, `ROLLBACK`
- [x] `deploy (orders)` log of the good deploy: 10% → 50% → 100%, `green is now LIVE`
- [x] App pages (local copy, same code as AWS): login, shop with sold out, my orders + receipt, admin orders, stock, customers, live system
- [x] Terminal output: pytest (71 passed), Checkov (358 passed, 0 failed), `terraform validate`

## AWS console — take after the next rebuild (AWS)
- [ ] **A1** ECS → Clusters → `cc-taha-cluster` → Services: 6 services, each 1/1 running
- [ ] **A2** ECS → a task → Networking: private IP only, no public IP
- [ ] **A3** EC2 → Load balancers → `cc-taha-alb` → Listeners and rules: the X-Target rules, the weighted orders rule (show the weights), and the path rules
- [ ] **A4** EC2 → Target groups: all 6 groups with healthy targets
- [ ] **A5** VPC → Your VPCs → `cc-taha-vpc` → Resource map (subnets, route tables, IGW, NAT)
- [ ] **A6** EC2 → Security groups → `cc-taha-services-sg` → Inbound rules: port 8000 from `alb-sg` only
- [ ] **A7** DynamoDB → Tables (3), and products → Explore items (the stock column)
- [ ] **A8** S3 → `cc-taha-receipts-…` → `receipts/` with JSON files, and the Permissions tab (Block Public Access on)
- [ ] **A9** Lambda → `cc-taha-notify` → Monitor (invocations) and Configuration → Triggers (SQS)
- [ ] **A10** IAM → Roles → `cc-taha-task-orders` (permissions) and `cc-taha-github-deploy` → Trust relationships (main branch only)
- [ ] **A11** Systems Manager → Parameter Store: `/cc-taha/...` (String) and `/cc-taha-secrets/...` (SecureString)
- [ ] **A12** Browser: the shop at the ALB address (the address bar shows `elb.amazonaws.com`)
- [ ] **A13** Terminal: `scripts/loadtest.sh` during a demo, with the colour switch and the Ctrl+C summary

## Optional
- [ ] GitHub → Settings → Branches: protection rule on `main` with the 7 required checks
- [ ] GitHub → Actions → `whoami` run showing `assumed-role/cc-taha-github-deploy/...`
