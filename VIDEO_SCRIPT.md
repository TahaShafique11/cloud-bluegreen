# Video script (target: 7–8 minutes)

A screen recording of the complete project running on AWS, with your voice explaining it. Each deploy takes about 7–8 minutes in real time, so you **record more than you need and cut the waiting** in the edit. The final video follows the timeline below.

---

## Before you record (about 45 minutes, the day of recording)

1. **Rebuild AWS** (ask Claude: "rebuild AWS for the video"). About 30–40 minutes. Orders starts with **blue live**, so your demo deploys go to **green**.
2. Write down the new site address (`terraform output app_url`). It changes on every rebuild.
3. Check the demo switch says `False`:
   ```bash
   cd "/Users/taha/Desktop/Cloud project" && git pull && grep -n '^DEMO_BREAK_ORDERS' services/orders/app.py
   ```
4. Create **one customer account** on the site and place one order, so the console has data to show.
5. Open these, each in its own tab or window, and close everything else (notifications off: Control Centre → Focus → Do Not Disturb):

| Window | Content |
|---|---|
| Browser tab 1 | GitHub repo front page (the README with the two diagrams) |
| Browser tab 2 | GitHub → Actions |
| Browser tab 3 | The shop at the ALB address, logged in as a **customer** |
| Browser tab 4 | The shop in a **private window**, logged in as **admin**, on **Live system** |
| Browser tab 5 | AWS console (us-east-1) on ECS → `cc-taha-cluster` |
| Terminal 1 | Project folder, ready for the load test |
| Terminal 2 | Project folder, ready for the git commands |
| VS Code (optional) | The `infra/` folder |

6. Make the browser and terminal text big enough to read in a video (Cmd + `+` two or three times).

**How to record on a Mac:** press **Cmd + Shift + 5** → *Record Entire Screen* → *Options* → choose your microphone → *Record*. Stop with the stop button in the menu bar. Cut the pauses in **iMovie** (free) or QuickTime (Edit → Trim).

---

## Recording order (to avoid waiting)

Start the broken release **first**, then record the tour while GitHub builds it:

1. Terminal 1: start the load test → leave it running.
2. Terminal 2: push the broken release (scene 7 command).
3. Record scenes 1–6 (about 6 minutes) while the pipeline builds and deploys to green.
4. Switch to Actions and record scene 7 when the log reaches `Traffic now: green 10%`.
5. Push the fix and record scene 8 (cut the ~5 minutes of build time).
6. Record scene 9.

---

## Final video timeline

### Scene 1 — Introduction (0:00–0:30)
**Show:** GitHub repo front page.
**Say:**
> "This is our CE408L Cloud Computing final project. It's an online shop made of five microservices running on AWS. The shop itself is simple: the focus is the cloud architecture, least-privilege security, infrastructure as code with Terraform, and a CI/CD pipeline that releases new versions with blue/green deployment and rolls back automatically when something breaks."

### Scene 2 — Architecture (0:30–1:15)
**Show:** scroll to the two diagrams in the README.
**Say:**
> "Users reach an Application Load Balancer in two public subnets. It routes by path to five services running as containers on ECS Fargate, in private subnets with no public IPs. Their security group only accepts traffic from the load balancer. Orders runs as two copies, blue and green, and the load balancer splits traffic between them by weight. Data is in DynamoDB. A new order goes to an SQS queue, a Lambda function writes the receipt to a private S3 bucket, and the receipts service reads it back.
> The second diagram is the pipeline: every pull request runs tests, a Checkov security scan and Terraform validation. Every merge to main builds the image, scans it with Trivy, pushes it to ECR and deploys it."

### Scene 3 — The app running on AWS (1:15–2:15)
**Show:** tab 3 (point at the `elb.amazonaws.com` address). Add two products to the cart → Place order → My orders → the tracker reaches "receipt ready" → View receipt. Then tab 4 (admin): Orders tab, Stock tab → set a product to 0 → back in tab 3 refresh → it shows **Sold out**.
**Say:**
> "This is the live site on the load balancer's address. I'm logged in as a customer. I place an order… the tracker follows it through the queue and the Lambda until the receipt is ready in S3. Customers only see their own orders; the server checks that on every request.
> In the admin panel I see every order and manage stock. If I set this to zero, the customer immediately sees it as sold out. Stock is updated in a DynamoDB transaction, so it can't be oversold."

### Scene 4 — AWS console tour (2:15–3:15)
**Show, about 10 seconds each:**
1. ECS → cluster → **Services**: six services running.
2. A task → **Networking**: "private IP only, no public IP".
3. EC2 → Load balancers → `cc-taha-alb` → **Listener rules**: the weighted orders rule (blue 100 / green 0 at this moment) and the X-Target rules.
4. DynamoDB → **Tables**: users, orders, products.
5. S3 → receipts bucket → `receipts/` → **Permissions**: Block Public Access on.
6. IAM → Roles → `cc-taha-task-orders` → its policy.

**Say:**
> "Here's the same thing in AWS. Six Fargate services — five services plus the second orders copy. Tasks only have private IPs. These are the load balancer rules: the weighted rule is what the pipeline changes during a release, and these header rules let the pipeline test one copy directly. Three DynamoDB tables, the private receipts bucket with public access blocked, and one IAM role per service — orders can only use its own table, the stock and its queue. There are no access keys anywhere: GitHub logs in with OIDC."

### Scene 5 — Infrastructure as code (3:15–3:45)
**Show:** VS Code with the `infra/` file list, then the terminal:
```bash
cd infra && terraform plan
```
(ends with **"No changes. Your infrastructure matches the configuration."**)
**Say:**
> "All 127 resources come from these Terraform files. The state is stored remotely in S3 with locking. `terraform plan` shows no changes, which means nobody changed the infrastructure by hand — that's drift detection."

### Scene 6 — Security gate (3:45–4:15)
**Show:** GitHub → Pull requests → Closed → PR **#2** → **Checks** tab: `checkov` failed (red ✗) while the other checks passed. Open the annotation to show `CKV_AWS_24`.
**Say:**
> "Every change goes through a pull request. Here someone tried to open SSH to the whole internet. Checkov failed the check, and branch protection blocked the merge, so the insecure change never reached AWS."

### Scene 7 — Automatic rollback (4:15–5:45)
**Command (Terminal 2, already run before scenes 1–6):**
```bash
cd "/Users/taha/Desktop/Cloud project" && sed -i '' 's/^DEMO_BREAK_ORDERS = False/DEMO_BREAK_ORDERS = True/' services/orders/app.py && git commit -m "Demo: release with a broken orders list" services/orders/app.py && git push origin main
```
**Show:** Actions → the run → `deploy (orders)` → step **Deploy (blue/green + canary)**. Then Terminal 1 (load test) and tab 4 (Live system).
**Say, as the lines appear:**
> "Now a release with a bug: the orders list returns an error, but the health check still says healthy. The pipeline built it, Trivy scanned it, and it went only to green, the idle copy — customers are still on blue. The smoke test passes, because health is fine.
> Now it moves 10% of real traffic to green… and you can see the red 500 errors in the load test, all from green. The canary probes caught the errors, so it rolled back: all traffic is on blue again within a minute, without anyone touching anything. Only about one in ten requests saw the bug, briefly."

### Scene 8 — Good deploy (5:45–7:15)
**Command (Terminal 2):**
```bash
cd "/Users/taha/Desktop/Cloud project" && sed -i '' 's/^DEMO_BREAK_ORDERS = True/DEMO_BREAK_ORDERS = False/' services/orders/app.py && git commit -m "Demo: fix the orders list" services/orders/app.py && git push origin main
```
**Show:** (cut the build time) the log going 10% → 50% → 100%, the load test lines turning from blue to green with the new version, the Live system bar moving.
**Say:**
> "Now the fix. Same pipeline, same idle copy. Ten percent… no errors, step OK. Fifty percent… OK. A hundred percent. Green is now live with the new version, and blue stays as the standby for the next release. In the load test you can see answers switch from blue to green with no errors at all — users never noticed the release."

Stop the load test with **Ctrl+C** and show the summary line.

### Scene 9 — Wrap-up (7:15–7:45)
**Show:** the README "Security" and "Known limitations" sections, or a final slide.
**Say:**
> "To sum up: everything is infrastructure as code, every service has its own least-privilege role, the services are private behind the load balancer, nothing has long-lived keys, and every release is tested, scanned and rolled out gradually with automatic rollback. For production we'd add HTTPS with a certificate, a WAF, a NAT gateway per zone and autoscaling. Thank you."

---

## After recording
- Check the video is 5–8 minutes and every terminal and log line is readable.
- Take the AWS console screenshots from `SCREENSHOTS.md` (A1–A13) **before** destroying.
- Then destroy the stack (ask Claude: "destroy").
