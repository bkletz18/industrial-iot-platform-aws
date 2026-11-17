data "aws_iot_endpoint" "data" {
  endpoint_type = "iot:Data-ATS"
}

resource "aws_iot_thing" "gateway" {
  for_each = var.plants
  name     = "${local.name_prefix}-${each.value}-gw"

  attributes = {
    site = each.key
  }
}

# One X.509 certificate per gateway, so a compromised plant can be revoked alone
resource "aws_iot_certificate" "gateway" {
  for_each = var.plants
  active   = true
}

resource "aws_iot_thing_principal_attachment" "gateway" {
  for_each  = var.plants
  thing     = aws_iot_thing.gateway[each.key].name
  principal = aws_iot_certificate.gateway[each.key].arn
}

# Policy variables scope every gateway to its own identity and plant:
# client ID must equal the thing name, and it may publish only under
# plant/<its site attribute>/..., so plant-a's cert cannot spoof plant-b
resource "aws_iot_policy" "gateway" {
  name = "${local.name_prefix}-gateway"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "iot:Connect"
        Resource = "arn:aws:iot:${var.aws_region}:${data.aws_caller_identity.current.account_id}:client/$${iot:Connection.Thing.ThingName}"
      },
      {
        Effect   = "Allow"
        Action   = "iot:Publish"
        Resource = "arn:aws:iot:${var.aws_region}:${data.aws_caller_identity.current.account_id}:topic/plant/$${iot:Connection.Thing.Attributes[site]}/*"
      }
    ]
  })
}

# Writes each gateway's certificate and private key to edge/certs/<plant>/,
# the path the edge containers mount (gitignored; keys also live in state)
resource "local_sensitive_file" "gateway_cert" {
  for_each = var.plants
  content  = aws_iot_certificate.gateway[each.key].certificate_pem
  filename = "${path.root}/../edge/certs/${each.key}/certificate.pem.crt"
}

resource "local_sensitive_file" "gateway_key" {
  for_each = var.plants
  content  = aws_iot_certificate.gateway[each.key].private_key
  filename = "${path.root}/../edge/certs/${each.key}/private.pem.key"
}

resource "aws_iot_policy_attachment" "gateway" {
  for_each = var.plants
  policy   = aws_iot_policy.gateway.name
  target   = aws_iot_certificate.gateway[each.key].arn
}
