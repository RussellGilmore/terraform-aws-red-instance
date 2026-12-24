locals {
  # ---------------------------------------------------------------------------
  # Tags
  # Used by: aws_iam_instance_profile.red_instance_profile,
  #          aws_iam_role.red_role (ec2_iam.tf),
  #          aws_security_group.red_sg, aws_instance.red-instance (main.tf),
  #          aws_eip.red_instance_eip (public_dns.tf),
  #          aws_vpc.main, aws_subnet.public, aws_internet_gateway.igw,
  #          aws_route_table.public (public_vpc.tf)
  # How: passed as `tags` directly on the IAM resources; merged with a
  #      per-resource Name tag everywhere else (and with var.instance_tags on
  #      the instance and its security group).
  # ---------------------------------------------------------------------------

  # Tags applied to every taggable resource this module creates.
  tags = merge(
    {
      Orchestrator = "Terraform"
      Artifact     = "Red-Instance"
      Project      = var.project_name
    },
    var.additional_tags
  )

  # ---------------------------------------------------------------------------
  # Availability zone selection
  # Used by: aws_subnet.public (public_vpc.tf)
  # How: subnet_az is the subnet's availability_zone, and its precondition
  #      fails the plan when subnet_az is null (no AZ offers the instance
  #      type). supported_azs is only read by subnet_az, and is built from the
  #      data.aws_availability_zones.standard and
  #      data.aws_ec2_instance_type_offerings.supported lookups
  #      (public_vpc.tf), which exist only when create_vpc is true and no
  #      availability_zone is given.
  # ---------------------------------------------------------------------------

  # The first (alphabetically) standard AZ in the region that offers
  # var.instance_type. Leaving the AZ to AWS can land in a zone that doesn't
  # offer the type (e.g. no t4g in us-east-1e), failing the instance launch.
  supported_azs = var.create_vpc && var.availability_zone == "" ? sort(setintersection(
    toset(data.aws_availability_zones.standard[0].names),
    toset(data.aws_ec2_instance_type_offerings.supported[0].locations),
  )) : []

  # The caller's availability_zone when given, otherwise the first supported
  # AZ above; null when none offers the instance type.
  subnet_az = var.availability_zone != "" ? var.availability_zone : try(local.supported_azs[0], null)
}
