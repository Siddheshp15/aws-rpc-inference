terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ─────────────────────────────────────────────
# SSH KEYPAIR (auto-generated, no manual work)
# ─────────────────────────────────────────────

resource "tls_private_key" "main" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "main" {
  key_name   = "${var.project_name}-key"
  public_key = tls_private_key.main.public_key_openssh
}

# Save private key locally so you can SSH in
resource "local_file" "private_key" {
  content         = tls_private_key.main.private_key_pem
  filename        = "${path.module}/alchemyst-key.pem"
  file_permission = "0600"
}

# ─────────────────────────────────────────────
# VPC
# ─────────────────────────────────────────────

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project_name}-vpc"
  }
}

# ─────────────────────────────────────────────
# SUBNETS
# ─────────────────────────────────────────────

# Public subnet — only the API gateway (engine VM) lives here
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.project_name}-public-subnet"
  }
}

# Private subnet — workers live here, no direct internet access
resource "aws_subnet" "private" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "${var.aws_region}a"

  tags = {
    Name = "${var.project_name}-private-subnet"
  }
}

# ─────────────────────────────────────────────
# INTERNET GATEWAY + ROUTING
# ─────────────────────────────────────────────

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-igw"
  }
}

# Route table for public subnet → internet
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${var.project_name}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# NAT Gateway — lets private subnet VMs reach internet for installs
# Uses an Elastic IP
resource "aws_eip" "nat" {
  domain = "vpc"
  tags = {
    Name = "${var.project_name}-nat-eip"
  }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  tags = {
    Name = "${var.project_name}-nat"
  }

  depends_on = [aws_internet_gateway.main]
}

# Route table for private subnet → NAT gateway (outbound only)
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name = "${var.project_name}-private-rt"
  }
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# ─────────────────────────────────────────────
# SECURITY GROUPS
# ─────────────────────────────────────────────

# Engine VM (public) — allows HTTP from internet, SSH from internet
resource "aws_security_group" "engine" {
  name        = "${var.project_name}-engine-sg"
  description = "API gateway / iii engine"
  vpc_id      = aws_vpc.main.id

  # HTTP API — public
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # iii HTTP port — public
  ingress {
    from_port   = 3111
    to_port     = 3111
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # iii engine WebSocket — only from private subnet (workers connect here)
  ingress {
    from_port   = 49134
    to_port     = 49134
    protocol    = "tcp"
    cidr_blocks = ["10.0.2.0/24"]
  }

  # SSH — only from your IP (open to all for simplicity; lock down in prod)
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-engine-sg"
  }
}

# Worker VMs (private) — only talk to engine VM, outbound via NAT
resource "aws_security_group" "workers" {
  name        = "${var.project_name}-workers-sg"
  description = "Private worker VMs"
  vpc_id      = aws_vpc.main.id

  # SSH from engine VM (bastion-style, for debugging)
  ingress {
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.engine.id]
  }

  # Allow all traffic within private subnet (workers talk to each other if needed)
  ingress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["10.0.2.0/24"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-workers-sg"
  }
}

# ─────────────────────────────────────────────
# EC2 INSTANCES
# ─────────────────────────────────────────────

# VM1 — Engine + HTTP worker (PUBLIC subnet)
resource "aws_instance" "engine" {
  ami                         = var.ami_id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.engine.id]
  key_name                    = aws_key_pair.main.key_name
  associate_public_ip_address = true

  user_data = templatefile("${path.module}/user_data_engine.sh", {
    engine_private_ip = "10.0.1.10"
  })

  private_ip = "10.0.1.10"

  root_block_device {
    volume_size = 20
    volume_type = "gp2"
  }

  tags = {
    Name = "${var.project_name}-engine"
    Role = "engine"
  }
}

# VM2 — Python worker (PRIVATE subnet)
resource "aws_instance" "python_worker" {
  ami                    = var.ami_id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.workers.id]
  key_name               = aws_key_pair.main.key_name

  user_data = templatefile("${path.module}/user_data_python_worker.sh", {
    engine_private_ip = "10.0.1.10"
  })

  private_ip = "10.0.2.10"

  root_block_device {
    volume_size = 20
    volume_type = "gp2"
  }

  tags = {
    Name = "${var.project_name}-python-worker"
    Role = "python-worker"
  }

  depends_on = [aws_instance.engine, aws_nat_gateway.main]
}

# VM3 — TypeScript worker (PRIVATE subnet)
resource "aws_instance" "ts_worker" {
  ami                    = var.ami_id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.workers.id]
  key_name               = aws_key_pair.main.key_name

  user_data = templatefile("${path.module}/user_data_ts_worker.sh", {
    engine_private_ip = "10.0.1.10"
  })

  private_ip = "10.0.2.11"

  root_block_device {
    volume_size = 20
    volume_type = "gp2"
  }

  tags = {
    Name = "${var.project_name}-ts-worker"
    Role = "ts-worker"
  }

  depends_on = [aws_instance.engine, aws_nat_gateway.main]
}
