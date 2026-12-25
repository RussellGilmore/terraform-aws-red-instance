output "instance_id" {
  description = "The ID of the EC2 instance."
  value       = aws_instance.red-instance.id
}

output "vpc_id" {
  description = "The VPC ID the instance is deployed in — created by the module when create_vpc is true, or the supplied vpc_id when false."
  value       = var.create_vpc ? aws_vpc.main[0].id : var.vpc_id
}

output "subnet_id" {
  description = "The subnet ID the instance is deployed in — created by the module when create_vpc is true, or the supplied subnet_id when false."
  value       = var.create_vpc ? aws_subnet.public[0].id : var.subnet_id
}

output "public_ip" {
  description = "The instance's public IPv4 address: the Elastic IP when allocate_eip is true, otherwise the address AWS auto-assigned at launch. Null when the instance has no public IP."
  # coalesce() skips null and "" (no auto-assigned address) and errors when
  # nothing is left, which try() turns into null.
  value = try(coalesce(one(aws_eip.red_instance_eip[*].public_ip), aws_instance.red-instance.public_ip), null)
}

output "public_dns" {
  description = "The FQDN of the instance's public Route 53 record. Null when enable_public_dns is false."
  value       = one(aws_route53_record.red_instance_dns[*].fqdn)
}

output "private_ip" {
  description = "The primary private IPv4 address of the instance — the pinned private_ip when set, otherwise the one AWS assigned."
  value       = aws_instance.red-instance.private_ip
}

output "security_group_id" {
  description = "The ID of the instance security group."
  value       = aws_security_group.red_sg.id
}

output "role_name" {
  description = "Name of the instance's IAM role, for attaching policies outside the module."
  value       = aws_iam_role.red_role.name
}

output "role_arn" {
  description = "ARN of the instance's IAM role."
  value       = aws_iam_role.red_role.arn
}

output "instance_profile_name" {
  description = "Name of the instance profile attached to the instance."
  value       = aws_iam_instance_profile.red_instance_profile.name
}
