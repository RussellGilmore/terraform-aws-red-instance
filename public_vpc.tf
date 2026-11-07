# The resources are created conditionally based on the value of the create_vpc variable.

# Inputs to AZ selection (see local.subnet_az in locals.tf). Only read when
# create_vpc is true and no availability_zone is given.
data "aws_availability_zones" "standard" {
  count = var.create_vpc && var.availability_zone == "" ? 1 : 0

  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_ec2_instance_type_offerings" "supported" {
  count = var.create_vpc && var.availability_zone == "" ? 1 : 0

  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

# Justification: Flow Logs and other features are not required for a red instance.
# trivy:ignore:AVD-AWS-0178
resource "aws_vpc" "main" {
  count                = var.create_vpc ? 1 : 0
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(
    local.tags,
    { Name = "${lower(var.instance_name)}-red-instance-vpc" },
  )
}

# Public subnet in local.subnet_az: the given availability_zone, or the
# first standard AZ that offers the instance type.
# Justification: This is a public subnet for the red instance
# trivy:ignore:AVD-AWS-0164
resource "aws_subnet" "public" {
  count                   = var.create_vpc ? 1 : 0
  vpc_id                  = aws_vpc.main[0].id
  cidr_block              = "10.0.1.0/24"
  map_public_ip_on_launch = true
  availability_zone       = local.subnet_az

  tags = merge(
    local.tags,
    { Name = "${lower(var.instance_name)}-red-instance-public-subnet" },
  )

  # Prevent replacement of the subnet if the availability zone changes due to AZ selection logic from previous versions of the module.
  lifecycle {
    # Existing subnets were placed by AWS before AZ selection existed; don't
    # replace them (and their instance) just because the computed AZ differs.
    ignore_changes = [availability_zone]

    precondition {
      condition     = local.subnet_az != null
      error_message = "No standard Availability Zone in this region offers instance type ${var.instance_type}. Choose another instance_type or set availability_zone."
    }
  }
}

# Create an internet gateway
resource "aws_internet_gateway" "igw" {
  count  = var.create_vpc ? 1 : 0
  vpc_id = aws_vpc.main[0].id

  tags = merge(
    local.tags,
    { Name = "${lower(var.instance_name)}-red-instance-igw" },
  )
}

# Create a route table and associate it with the public subnet
resource "aws_route_table" "public" {
  count  = var.create_vpc ? 1 : 0
  vpc_id = aws_vpc.main[0].id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw[0].id
  }

  tags = merge(
    local.tags,
    { Name = "${lower(var.instance_name)}-red-instance-public-route-table" },
  )
}

# Associate the route table with the public subnet
resource "aws_route_table_association" "public" {
  count          = var.create_vpc ? 1 : 0
  subnet_id      = aws_subnet.public[0].id
  route_table_id = aws_route_table.public[0].id
}
