# --- Admin password, generated and stored securely ---

resource "random_password" "grafana_admin" {
  length  = 20
  special = false
}

resource "aws_secretsmanager_secret" "grafana_admin" {
  #checkov:skip=CKV_AWS_149:Encrypted with the AWS managed key; moving to the CMK is planned with the KMS key policy work
  #checkov:skip=CKV2_AWS_57:Secrets rotation planned for production hardening; dev environment is rebuilt each session
  name                    = "${local.name_prefix}-grafana-admin"
  recovery_window_in_days = 0 # delete immediately on destroy, so the name can be reused
}

resource "aws_secretsmanager_secret_version" "grafana_admin" {
  secret_id     = aws_secretsmanager_secret.grafana_admin.id
  secret_string = random_password.grafana_admin.result
}

# --- Security groups ---

resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb"
  description = "Public entry point for Grafana"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_security_group" "grafana" {
  name        = "${local.name_prefix}-grafana"
  description = "Grafana tasks"
  vpc_id      = module.vpc.vpc_id
}

# --- Load balancer ---

resource "aws_lb" "grafana" {
  #checkov:skip=CKV_AWS_91:ALB access logs need an extra bucket and cost; not justified for a dev demo
  #checkov:skip=CKV_AWS_150:Dev environment is destroyed after each session; deletion protection would block teardown
  #checkov:skip=CKV2_AWS_20:HTTPS needs a domain and an ACM certificate; access is restricted to a single admin IP instead
  #checkov:skip=CKV2_AWS_28:Access restricted to a single admin IP via security group; WAF planned for production
  name                       = "${local.name_prefix}-grafana"
  load_balancer_type         = "application"
  subnets                    = module.vpc.public_subnet_ids
  security_groups            = [aws_security_group.alb.id]
  drop_invalid_header_fields = true # reject malformed headers (request smuggling)
}

resource "aws_lb_target_group" "grafana" {
  #checkov:skip=CKV_AWS_378:ALB-to-task traffic stays inside the VPC; TLS is terminated at the ALB once HTTPS is added
  name        = "${local.name_prefix}-grafana"
  port        = 3000
  protocol    = "HTTP"
  target_type = "ip" # Fargate tasks register by IP address
  vpc_id      = module.vpc.vpc_id

  health_check {
    path    = "/api/health"
    matcher = "200"
  }
}

resource "aws_lb_listener" "grafana" {
  #checkov:skip=CKV_AWS_2:HTTPS needs a domain and an ACM certificate; access is restricted to a single admin IP instead
  #checkov:skip=CKV_AWS_103:No TLS listener yet (see CKV_AWS_2); TLS 1.2+ policy will be set when HTTPS is added
  load_balancer_arn = aws_lb.grafana.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.grafana.arn
  }
}

# --- ECS ---

resource "aws_ecs_cluster" "main" {
  #checkov:skip=CKV_AWS_65:Container Insights adds CloudWatch metric cost for a single dev task; enable in production
  name = "${local.name_prefix}-cluster"
}

resource "aws_cloudwatch_log_group" "grafana" {
  #checkov:skip=CKV_AWS_158:Encrypted with the CloudWatch default key; CMK encryption needs a logs grant in the KMS key policy (planned)
  #checkov:skip=CKV_AWS_338:7-day retention keeps dev log storage cost low; production will retain for 1 year
  name              = "/ecs/${local.name_prefix}-grafana"
  retention_in_days = 7
}

resource "aws_ecs_task_definition" "grafana" {
  family                   = "${local.name_prefix}-grafana"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.ecs_execution.arn

  container_definitions = jsonencode([
    {
      name         = "grafana"
      image        = "grafana/grafana-oss:12.0.0"
      essential    = true
      portMappings = [{ containerPort = 3000 }]

      entryPoint = ["/bin/sh", "-c"]
      # Strip Windows CR characters: if this file is saved with CRLF line endings,
      # the Linux shell sees "/tmp/grafana/dashboards\r" and "/run.sh\r"
      command = [replace(local.grafana_startup, "\r", "")]

      environment = [
        { name = "GF_PATHS_PROVISIONING", value = "/tmp/grafana/provisioning" },
        { name = "DATASOURCES_B64", value = base64encode(local.grafana_datasources) },
        { name = "PROVIDERS_B64", value = base64encode(local.grafana_dashboard_providers) },
        { name = "DASHBOARD_B64", value = filebase64("${path.root}/../dashboards/plant-overview.json") },
      ]

      secrets = [
        { name = "GF_SECURITY_ADMIN_PASSWORD", valueFrom = aws_secretsmanager_secret.grafana_admin.arn },
        { name = "INFLUX_TOKEN", valueFrom = aws_secretsmanager_secret.grafana_influx_token.arn },
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.grafana.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "grafana"
        }
      }
    }
  ])
}

# --- Security group rules ---

# Admin browser -> ALB on port 80 (single IP only)
resource "aws_vpc_security_group_ingress_rule" "alb_from_admin_ip" {
  description       = "Grafana UI over HTTP from the admin IP only"
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = var.my_ip_cidr
}

# ALB -> anywhere (it forwards to Grafana)
resource "aws_vpc_security_group_egress_rule" "alb_to_any" {
  description       = "ALB forwards requests and health checks to Grafana"
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ALB -> Grafana on port 3000 (only the ALB can reach Grafana)
resource "aws_vpc_security_group_ingress_rule" "grafana_from_alb" {
  description                  = "Grafana port 3000 from the ALB only"
  security_group_id            = aws_security_group.grafana.id
  ip_protocol                  = "tcp"
  from_port                    = 3000
  to_port                      = 3000
  referenced_security_group_id = aws_security_group.alb.id
}

# Grafana -> anywhere (pull image from Docker Hub, reach InfluxDB)
resource "aws_vpc_security_group_egress_rule" "grafana_to_any" {
  description       = "Grafana to Docker Hub, Secrets Manager and InfluxDB"
  security_group_id = aws_security_group.grafana.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# Grafana -> InfluxDB on port 8086 (dashboard queries)
resource "aws_vpc_security_group_ingress_rule" "influxdb_from_grafana" {
  description                  = "InfluxDB API from Grafana"
  security_group_id            = aws_security_group.influxdb.id
  ip_protocol                  = "tcp"
  from_port                    = 8086
  to_port                      = 8086
  referenced_security_group_id = aws_security_group.grafana.id
}

# Grafana -> Secrets Manager VPC endpoint on 443.
# The endpoint has private DNS enabled, so secretsmanager.us-east-1.amazonaws.com
# resolves to the endpoint for EVERY subnet in the VPC, public ones included.
# Without this rule the ECS agent can't fetch GF_SECURITY_ADMIN_PASSWORD.
resource "aws_vpc_security_group_ingress_rule" "endpoints_from_grafana" {
  description                  = "HTTPS to VPC interface endpoints from Grafana"
  security_group_id            = aws_security_group.endpoints.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.grafana.id
}

# --- ECS service: keeps one Grafana task running, replaces it if it dies ---

resource "aws_ecs_service" "grafana" {
  #checkov:skip=CKV_AWS_333:Public IP needed to pull the image without a NAT gateway (dev cost trade-off); inbound is limited to the ALB security group
  name            = "${local.name_prefix}-grafana"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.grafana.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = module.vpc.public_subnet_ids
    security_groups  = [aws_security_group.grafana.id]
    assign_public_ip = true # needed to pull the image without a NAT Gateway
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.grafana.arn
    container_name   = "grafana"
    container_port   = 3000
  }

  depends_on = [
    aws_lb_listener.grafana,
    aws_lambda_invocation.influx_setup, # INFLUX_TOKEN secret has no value until setup runs
  ]
}
