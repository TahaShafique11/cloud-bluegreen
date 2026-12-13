# Progress
Current phase: 0 - Setup and checks
Status: done (waiting for "continue")
Cloud resources currently running: no

## Phase log
- [x] Phase 0 - Setup and checks (2026-12-13) - tools checked (terraform 1.17.3, aws-cli 2.38.5, gh 2.107, shellcheck 0.12, docker 29.9, python 3.12 + 3.15); identity = personal IAM user; skeleton committed
- [ ] Phase 1 - The app, locally (no cloud)
- [ ] Phase 2 - Terraform infrastructure (code only)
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
- Start Docker Desktop before Phase 1 (daemon was not running).
- checkov not installed yet (first Homebrew install failed); needed by Phase 2.
- Phase 4: run `gh auth login` to connect GitHub.
