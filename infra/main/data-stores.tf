# Managed AWS data services, one per microservice that needs state.
# Passwords: manage_master_user_password = true -> RDS generates the password and keeps it in
# Secrets Manager. It never appears in this code, the Terraform state, or GitHub.

# ---------------------------------------------------------------- catalog -> RDS MySQL
resource "aws_db_instance" "catalog" {
  identifier     = "${var.name}-catalog"
  engine         = "mysql"
  engine_version = "8.4"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name                     = "catalogdb"    # the catalog service's default DB name
  username                    = "catalog_user" # the catalog service's default user
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.data["mysql"].id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period = 0    # demo: no backups (faster create/destroy)
  skip_final_snapshot     = true # demo: allow terraform destroy without leftovers
  deletion_protection     = false
  apply_immediately       = true
}

# ---------------------------------------------------------------- orders -> RDS PostgreSQL
resource "aws_db_instance" "orders" {
  identifier     = "${var.name}-orders"
  engine         = "postgres"
  engine_version = "16"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name                     = "orders"
  username                    = "orders_user"
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.data["postgres"].id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period = 0
  skip_final_snapshot     = true
  deletion_protection     = false
  apply_immediately       = true
}

# ---------------------------------------------------------------- checkout -> ElastiCache Redis
resource "aws_elasticache_subnet_group" "redis" {
  name       = "${var.name}-redis"
  subnet_ids = aws_subnet.database[*].id
}

resource "aws_elasticache_cluster" "checkout" {
  cluster_id         = "${var.name}-checkout"
  engine             = "redis"
  engine_version     = "7.1"
  node_type          = "cache.t4g.micro"
  num_cache_nodes    = 1
  port               = 6379
  subnet_group_name  = aws_elasticache_subnet_group.redis.name
  security_group_ids = [aws_security_group.data["redis"].id]
}

# ---------------------------------------------------------------- cart -> DynamoDB
# Key schema taken from the cart service code (DynamoItemEntity.java):
#   partition key "id", global secondary index "idx_global_customerId" on "customerId".
resource "aws_dynamodb_table" "carts" {
  name         = "${var.name}-carts"
  billing_mode = "PAY_PER_REQUEST" # pay per request, nothing when idle
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
  attribute {
    name = "customerId"
    type = "S"
  }

  global_secondary_index {
    name            = "idx_global_customerId"
    hash_key        = "customerId"
    projection_type = "ALL"
  }

  server_side_encryption { enabled = true }
}

# ---------------------------------------------------------------- orders events -> SQS
# The orders service publishes an event per order. Upstream used RabbitMQ (Amazon MQ);
# the orders code also supports SQS, which needs no broker and no password — access is IAM.
resource "aws_sqs_queue" "orders_events" {
  name                      = "${var.name}-orders-events"
  message_retention_seconds = 86400 # 1 day
  sqs_managed_sse_enabled   = true
}
