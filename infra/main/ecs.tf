# ECS Fargate: one cluster, five services, one task each.
# Services find each other through ECS Service Connect: inside the cluster, "http://catalog"
# reaches the catalog service, "http://carts" the cart service, and so on.

locals {
  ecr_registry = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.aws_region}.amazonaws.com"

  catalog_db_secret_arn = aws_db_instance.catalog.master_user_secret[0].secret_arn
  orders_db_secret_arn  = aws_db_instance.orders.master_user_secret[0].secret_arn

  # Everything that differs between the services lives in this one map.
  #   image   = folder under src/ (and ECR repo suffix)
  #   health  = the service's own health endpoint
  #   env     = plain configuration (names taken from each service's README / config code)
  #   secrets = injected by ECS from Secrets Manager at container start
  services = {
    ui = {
      image  = "ui"
      cpu    = 512
      memory = 1024
      health = "/actuator/health"
      env = {
        RETAIL_UI_ENDPOINTS_CATALOG  = "http://catalog"
        RETAIL_UI_ENDPOINTS_CARTS    = "http://carts"
        RETAIL_UI_ENDPOINTS_CHECKOUT = "http://checkout"
        RETAIL_UI_ENDPOINTS_ORDERS   = "http://orders"
        JAVA_OPTS                    = "-XX:MaxRAMPercentage=75"
      }
      secrets = {}
    }

    catalog = {
      image  = "catalog"
      cpu    = 256
      memory = 512
      health = "/health"
      env = {
        RETAIL_CATALOG_PERSISTENCE_PROVIDER = "mysql"
        RETAIL_CATALOG_PERSISTENCE_ENDPOINT = aws_db_instance.catalog.endpoint # host:3306
        RETAIL_CATALOG_PERSISTENCE_DB_NAME  = aws_db_instance.catalog.db_name
        RETAIL_CATALOG_PERSISTENCE_USER     = aws_db_instance.catalog.username
      }
      secrets = {
        RETAIL_CATALOG_PERSISTENCE_PASSWORD = "${local.catalog_db_secret_arn}:password::"
      }
    }

    carts = {
      image  = "cart"
      cpu    = 512
      memory = 1024
      health = "/actuator/health"
      env = {
        RETAIL_CART_PERSISTENCE_PROVIDER              = "dynamodb"
        RETAIL_CART_PERSISTENCE_DYNAMODB_TABLE_NAME   = aws_dynamodb_table.carts.name
        RETAIL_CART_PERSISTENCE_DYNAMODB_CREATE_TABLE = "false"
        AWS_REGION                                    = var.aws_region
        JAVA_OPTS                                     = "-XX:MaxRAMPercentage=75"
      }
      secrets = {}
    }

    checkout = {
      image  = "checkout"
      cpu    = 256
      memory = 512
      health = "/health"
      env = {
        RETAIL_CHECKOUT_PERSISTENCE_PROVIDER  = "redis"
        RETAIL_CHECKOUT_PERSISTENCE_REDIS_URL = "redis://${aws_elasticache_cluster.checkout.cache_nodes[0].address}:6379"
        RETAIL_CHECKOUT_ENDPOINTS_ORDERS      = "http://orders"
      }
      secrets = {}
    }

    orders = {
      image  = "orders"
      cpu    = 512
      memory = 1024
      health = "/actuator/health"
      env = {
        RETAIL_ORDERS_PERSISTENCE_PROVIDER = "postgres"
        RETAIL_ORDERS_PERSISTENCE_ENDPOINT = aws_db_instance.orders.endpoint # host:5432
        RETAIL_ORDERS_PERSISTENCE_NAME     = aws_db_instance.orders.db_name
        RETAIL_ORDERS_PERSISTENCE_USERNAME = aws_db_instance.orders.username
        RETAIL_ORDERS_MESSAGING_PROVIDER   = "sqs"
        RETAIL_ORDERS_MESSAGING_SQS_TOPIC  = aws_sqs_queue.orders_events.name
        AWS_REGION                         = var.aws_region
        JAVA_OPTS                          = "-XX:MaxRAMPercentage=75"
      }
      secrets = {
        RETAIL_ORDERS_PERSISTENCE_PASSWORD = "${local.orders_db_secret_arn}:password::"
      }
    }
  }
}

resource "aws_ecs_cluster" "this" {
  name = var.name
}

# Namespace used by Service Connect for service-to-service names.
resource "aws_service_discovery_http_namespace" "this" {
  name = "${var.name}.local"
}

resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${var.name}"
  retention_in_days = 3
}

resource "aws_ecs_task_definition" "this" {
  for_each = local.services

  family                   = "${var.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = each.value.cpu
  memory                   = each.value.memory
  execution_role_arn       = aws_iam_role.execution[each.key].arn
  task_role_arn            = aws_iam_role.task[each.key].arn

  container_definitions = jsonencode([{
    name      = each.key
    image     = "${local.ecr_registry}/${var.name}-${each.value.image}:${var.image_tag}"
    essential = true

    portMappings = [{
      name          = "http" # referenced by Service Connect below
      containerPort = 8080
      protocol      = "tcp"
      appProtocol   = "http"
    }]

    environment = [for k, v in each.value.env : { name = k, value = tostring(v) }]
    secrets     = [for k, v in each.value.secrets : { name = k, valueFrom = v }]

    healthCheck = {
      command     = ["CMD-SHELL", "curl -f http://localhost:8080${each.value.health} || exit 1"]
      interval    = 15
      timeout     = 5
      retries     = 3
      startPeriod = 90 # Java services need time to start
    }

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.ecs.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = each.key
      }
    }
  }])
}

# The services start in three steps, each waiting until the previous one is healthy:
#
#   1. catalog, carts, orders   (call no other service)
#   2. checkout                 (calls orders)
#   3. ui                       (calls all of them)
#
# The order matters: a task learns the Service Connect names when it starts, so a service
# started before the ones it calls cannot find them ("UnknownHostException: catalog").
#
# Common to all of them:
#   deployment_circuit_breaker = a broken image rolls back to the last working version
#   wait_for_steady_state      = terraform apply fails if the service never becomes healthy

# Step 1
resource "aws_ecs_service" "backend" {
  for_each = toset(["catalog", "carts", "orders"])

  name            = each.key
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this[each.key].arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.this.arn
    service {
      port_name      = "http"
      discovery_name = each.key
      client_alias {
        dns_name = each.key
        port     = 80
      }
    }
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  wait_for_steady_state = true
}

# Step 2
resource "aws_ecs_service" "checkout" {
  name            = "checkout"
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this["checkout"].arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.this.arn
    service {
      port_name      = "http"
      discovery_name = "checkout"
      client_alias {
        dns_name = "checkout"
        port     = 80
      }
    }
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  wait_for_steady_state = true

  depends_on = [aws_ecs_service.backend]
}

# Step 3: the only service attached to the load balancer
resource "aws_ecs_service" "ui" {
  name            = "ui"
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this["ui"].arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.this.arn
    service {
      port_name      = "http"
      discovery_name = "ui"
      client_alias {
        dns_name = "ui"
        port     = 80
      }
    }
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.ui.arn
    container_name   = "ui"
    container_port   = 8080
  }
  health_check_grace_period_seconds = 180

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  wait_for_steady_state = true

  depends_on = [
    aws_lb_listener.http,
    aws_ecs_service.backend,
    aws_ecs_service.checkout,
  ]
}

# The services used to be one resource. These keep the running ones instead of recreating them.
moved {
  from = aws_ecs_service.this["catalog"]
  to   = aws_ecs_service.backend["catalog"]
}

moved {
  from = aws_ecs_service.this["carts"]
  to   = aws_ecs_service.backend["carts"]
}

moved {
  from = aws_ecs_service.this["orders"]
  to   = aws_ecs_service.backend["orders"]
}

moved {
  from = aws_ecs_service.this["checkout"]
  to   = aws_ecs_service.checkout
}

moved {
  from = aws_ecs_service.this["ui"]
  to   = aws_ecs_service.ui
}
