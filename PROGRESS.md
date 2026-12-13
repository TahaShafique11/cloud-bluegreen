# Progress
Current phase: 2 - Terraform infrastructure (code only)
Status: done (waiting for "continue")
Cloud resources currently running: no

## Phase log
- [x] Phase 0 - Setup and checks (2026-12-13) - tools checked (terraform 1.17.3, aws-cli 2.38.5, gh 2.107, shellcheck 0.12, docker 29.9, python 3.12 + 3.15); identity = personal IAM user; skeleton committed
- [x] Phase 1 - The app, locally (2026-12-13) - 3 Flask services, 22 pytest tests pass (users 8, orders 10, frontend 4); docker compose (nginx 'ALB' on :8080, orders blue+green) healthy; curl through :8080 reaches all 3, X-Target header routing works; containers run as non-root appuser
- [x] Phase 2 - Terraform infrastructure (2026-12-13) - 57 resource blocks in 11 files; terraform fmt -check + init -backend=false + validate PASS; checkov 3.4.15: 285 passed, 0 failed, 38 skipped (21 rules, all justified inline + in REPORT_NOTES); AZs pinned to us-east-1a/b (use1-az1/az2)
- [ ] Phase 3 - First deploy, by hand
- [ ] Phase 4 - GitHub repo + OIDC wiring
- [ ] Phase 5 - PR pipeline (pr.yml)
- [ ] Phase 6 - Deploy pipeline (deploy.yml + scripts)
- [ ] Phase 7 - Demo rehearsal
- [ ] Phase 8 - Documentation for submission
- [ ] Phase 9 - Cleanup

## Values I chose
project_name=cc-taha, region=us-east-1, repo=cloud-bluegreen (public, GitHub user TahaShafique11), ALB DNS=(not yet known)
AWS account=661771927840 (personal account, IAM user u2023716-admin) -> full IAM approach: OIDC + per-service roles, lab_role_arn=""
git author (repo-local)=taha <TahaShafique11@users.noreply.github.com>

## Open issues / things I must do by hand
- Checkov lives in its own venv: run `.venv-checkov/bin/python -m checkov.main -d infra/ --framework terraform` (the space in the folder name breaks the `checkov` launcher script).
- Local stack may still be running: stop it with `docker compose down` when done looking at http://localhost:8080.
- Local tests use the project venv: `.venv/bin/python -m pytest` inside each services/<name>/ folder.
- Phase 3 costs money (~$3-3.50/day while up). Create infra/terraform.tfvars with github_repo = "TahaShafique11/cloud-bluegreen".
- Phase 4: run `gh auth login` to connect GitHub.
