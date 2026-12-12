# ---------------------------------------------------------------------------
# 2. Subnets — one of each kind per Availability Zone (var.availability_zones)
# ---------------------------------------------------------------------------

# Public: load balancer + NAT gateway
resource "aws_subnet" "public" {
  count             = length(var.public_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.public_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "${var.name}-${var.environment}-public-${count.index + 1}"
    Type = "Public"
  }
}

# Private: the ECS Fargate tasks (our 5 services)
resource "aws_subnet" "private" {
  count             = length(var.private_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.private_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "${var.name}-${var.environment}-private-${count.index + 1}"
    Type = "Private"
  }
}

# Database: RDS MySQL, RDS PostgreSQL, ElastiCache Redis (no internet route at all)
resource "aws_subnet" "database" {
  count             = length(var.database_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.database_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "${var.name}-${var.environment}-database-${count.index + 1}"
    Type = "Database"
  }
}

# RDS needs a "subnet group": the list of subnets (in >= 2 AZs) it may place databases in.
resource "aws_db_subnet_group" "main" {
  name       = "${var.name}-${var.environment}-db"
  subnet_ids = aws_subnet.database[*].id

  tags = {
    Name = "${var.name}-${var.environment}-db-subnet-group"
  }
}
