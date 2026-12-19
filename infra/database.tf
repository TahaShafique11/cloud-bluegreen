# DynamoDB: one on-demand table per kind of data. On-demand means no hourly cost, only per request.
# The blue and green orders copies share the orders table, so a traffic switch changes no data.

locals {
  tables = toset(["users", "orders", "products"])

  # The same file the local stack loads, so the shop has the same products everywhere.
  catalog = { for p in jsondecode(file("${path.module}/../services/products/catalog.json")) : p.id => p }
}

resource "aws_dynamodb_table" "this" {
  for_each = local.tables

  name         = "${local.name}-${each.key}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.main.arn
  }

  point_in_time_recovery {
    enabled = true
  }
}

# The starting catalog. Terraform writes it, so the products service needs no "create" permission.
resource "aws_dynamodb_table_item" "product" {
  for_each = local.catalog

  table_name = aws_dynamodb_table.this["products"].name
  hash_key   = aws_dynamodb_table.this["products"].hash_key

  item = jsonencode({
    id          = { S = each.value.id }
    name        = { S = each.value.name }
    category    = { S = each.value.category }
    description = { S = each.value.description }
    price_cents = { N = tostring(each.value.price_cents) }
    stock       = { N = tostring(each.value.stock) }
  })

  # Lab 10 (drift): the app changes the stock with every order. Without this, the next
  # `terraform apply` would put sold-out products back in stock.
  lifecycle {
    ignore_changes = [item]
  }
}
