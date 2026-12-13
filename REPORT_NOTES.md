# Report notes

Design decisions, the lab each comes from, and trade-offs. One line per decision while building; expanded in Phase 8.

## Design decisions log
- **IAM approach (Week 3):** the account is a personal AWS account (IAM user, not root, not Learner Lab), so we create our own least-privilege roles per service and a GitHub OIDC role for CI instead of using the Learner Lab `LabRole` fallback.
- **Repo hygiene (Week 3 / security):** `.gitignore` was created before the first commit so state files, `.tfvars`, `backend.hcl`, `.pem` and `.env` can never be committed.

## Lab-by-lab mapping
_(filled in Phase 8)_

## Checkov skips
_(filled in Phase 2)_

## Trade-offs
_(filled in Phase 8)_

## What production would add
_(filled in Phase 8)_
