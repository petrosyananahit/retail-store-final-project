# ---------------------------------------------------------------------------
# 3. Gateways — the doors between our VPC and the internet
# ---------------------------------------------------------------------------

# Internet Gateway: two-way door for the PUBLIC subnets (internet <-> load balancer).
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.name}-${var.environment}-igw"
  }
}

# Fixed public IP address for the NAT gateway.
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "${var.name}-${var.environment}-nat-eip"
  }
}

# NAT Gateway: one-way door for the PRIVATE subnets. ECS tasks can go OUT (pull images from
# ECR, call DynamoDB / SQS / Secrets Manager), but nothing on the internet can connect IN.
# One NAT (in the first public subnet) instead of one per AZ: ~half the cost, fine for a demo.
resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = {
    Name = "${var.name}-${var.environment}-nat"
  }

  depends_on = [aws_internet_gateway.igw]
}
