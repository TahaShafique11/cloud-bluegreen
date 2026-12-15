# Login secrets. ECS puts them into the containers when a task starts (see `secrets` in ecs.tf), so
# they are not in the image, the task definition, the repository or the Terraform state:
# `ephemeral` values and the write-only `value_wo` argument are never saved to state (Lab 10).
#
# The path is /<project>-secrets/..., NOT /<project>/...: the GitHub deploy role may read everything
# under /<project>/ and must not be able to read these.

# Signs the login cookies. Terraform generates a new value on every run, but only writes it when
# login_secrets_version changes.
ephemeral "random_password" "session" {
  length  = 64
  special = false
}

locals {
  login_secrets = toset(["admin_username", "admin_password", "session_secret"])
}

resource "aws_ssm_parameter" "login" {
  for_each = local.login_secrets

  name   = "/${local.name}-secrets/${each.key}"
  type   = "SecureString"
  key_id = aws_kms_key.main.arn

  value_wo = {
    admin_username = var.admin_username
    admin_password = var.admin_password
    session_secret = ephemeral.random_password.session.result
  }[each.key]
  value_wo_version = var.login_secrets_version
}
