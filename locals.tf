locals {
  tags = merge(
    {
      Orchestrator = "Terraform"
      Artifact     = "Red-Instance"
      Project      = var.project_name
    },
    var.additional_tags
  )

  # AZ selection when create_vpc is true and no availability_zone is given:
  # the first (alphabetically) standard AZ in the region that offers
  # var.instance_type. Leaving the AZ to AWS can land in a zone that doesn't
  # offer the type (e.g. no t4g in us-east-1e), failing the instance launch.
  supported_azs = var.create_vpc && var.availability_zone == "" ? sort(setintersection(
    toset(data.aws_availability_zones.standard[0].names),
    toset(data.aws_ec2_instance_type_offerings.supported[0].locations),
  )) : []

  subnet_az = var.availability_zone != "" ? var.availability_zone : try(local.supported_azs[0], null)
}
