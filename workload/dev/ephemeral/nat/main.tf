# fck-nat: one t4g.nano gives the private subnets a way out (infra spec §5). Billed per hour: `down` after use.

locals {
  name = "minibank-dev"
}

# ephemeral reads persistent: VPC, subnets and the private route table
data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = "minibank-tfstate-701254204984"
    key    = "workload/dev/persistent/network/terraform.tfstate"
    region = "ap-southeast-1"
  }
}

# newest fck-nat image (AL2023, arm64) published by the fck-nat project
data "aws_ami" "fck_nat" {
  most_recent = true
  owners      = ["568608671756"]

  filter {
    name   = "name"
    values = ["fck-nat-al2023-*"]
  }

  filter {
    name   = "architecture"
    values = ["arm64"]
  }
}

resource "aws_security_group" "nat" {
  name        = "${local.name}-nat"
  description = "fck-nat: accept traffic from the VPC and forward it out"
  vpc_id      = data.terraform_remote_state.network.outputs.vpc_id
  tags        = { Name = "${local.name}-nat" }
}

resource "aws_vpc_security_group_ingress_rule" "from_vpc" {
  security_group_id = aws_security_group.nat.id
  ip_protocol       = "-1"
  cidr_ipv4         = data.terraform_remote_state.network.outputs.vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.nat.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_instance" "nat" {
  ami                    = data.aws_ami.fck_nat.id
  instance_type          = "t4g.nano"
  subnet_id              = data.terraform_remote_state.network.outputs.public_subnet_ids[0]
  vpc_security_group_ids = [aws_security_group.nat.id]

  # a NAT forwards packets that are not addressed to it
  source_dest_check = false

  # "standard" caps CPU at the baseline; the default "unlimited" can bill extra
  credit_specification {
    cpu_credits = "standard"
  }

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_type = "gp3"
    encrypted   = true
  }

  tags = { Name = "${local.name}-nat" }
}

resource "aws_eip" "nat" {
  domain   = "vpc"
  instance = aws_instance.nat.id
  tags     = { Name = "${local.name}-nat" }
}

# the persistent private route table gets its way out; destroying this stack removes it again
resource "aws_route" "private_default" {
  route_table_id         = data.terraform_remote_state.network.outputs.private_route_table_id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}
