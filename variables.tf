####################################################################################################
# Required Variables
variable "project_name" {
  description = "Project name used for naming and the Project tag."
  type        = string
}

variable "instance_name" {
  description = "The name of the instance."
  type        = string
}

variable "ingress_rules" {
  description = "List of ingress rules for the instance security group. Each rule admits traffic from cidr_blocks, security_groups (IDs of source security groups, e.g. a load balancer's), or both. Access is via SSM Session Manager by default; only open inbound ports you actually serve (e.g. 80/443)."
  type = list(object({
    description     = string
    from_port       = number
    to_port         = number
    protocol        = string
    cidr_blocks     = optional(list(string), [])
    security_groups = optional(list(string), [])
  }))

  validation {
    condition = alltrue([
      for r in var.ingress_rules : length(r.cidr_blocks) + length(r.security_groups) > 0
    ])
    error_message = "Each ingress rule must set at least one source: cidr_blocks and/or security_groups."
  }
}

####################################################################################################
# Tagging
variable "additional_tags" {
  description = "Additional tags to apply to all resources created by this module."
  type        = map(string)
  default     = {}
}

variable "instance_tags" {
  description = "Tags to apply only to the EC2 instance resource."
  type        = map(string)
  default     = {}
}

####################################################################################################
# Instance Configuration
variable "instance_type" {
  description = "The instance type to use for the instance."
  type        = string
  default     = "t4g.small"
}

variable "ami_name" {
  description = "Name (or name pattern) of the AMI to launch. Defaults to a dated Ubuntu 26.04 LTS (Resolute Raccoon) arm64 build, so a module upgrade is the only thing that changes it; set this to choose your own image. Changing the AMI replaces the instance."
  type        = string
  default     = "ubuntu/images/hvm-ssd-gp3/ubuntu-resolute-26.04-arm64-server-20261218"
}

variable "ami_owner" {
  description = "The owner account ID of the AMI."
  type        = string
  default     = "099720109477"
}

variable "volume_size" {
  description = "The size of the root volume in GB."
  type        = number
  default     = 30
}

variable "user_data_script_path" {
  description = "Path to a user data script to run on first boot."
  type        = string
  default     = ""
}

variable "disable_api_termination" {
  description = "Controls whether API termination is disabled."
  type        = bool
  default     = false
}

variable "disable_api_stop" {
  description = "Controls whether API stop is disabled."
  type        = bool
  default     = false
}

variable "allocate_eip" {
  description = "Controls whether an Elastic IP should be allocated."
  type        = bool
  default     = true
}

variable "egress_rules" {
  description = "List of egress rules for the instance security group. Defaults to unrestricted outbound, which SSM Session Manager and OS package updates require. Narrow this if your environment provides SSM VPC endpoints."
  type = list(object({
    description = string
    from_port   = number
    to_port     = number
    protocol    = string
    cidr_blocks = list(string)
  }))
  default = [
    {
      description = "Allow all outbound traffic"
      from_port   = 0
      to_port     = 0
      protocol    = "-1"
      cidr_blocks = ["0.0.0.0/0"]
    }
  ]
}

####################################################################################################
# Networking
variable "create_vpc" {
  description = "Create a minimal public VPC (single subnet + IGW) for the instance. Set false to place the instance in an existing VPC via vpc_id/subnet_id."
  type        = bool
  default     = true
}

variable "vpc_id" {
  description = "ID of an existing VPC to use when create_vpc is false. Required when create_vpc is false."
  type        = string
  default     = ""

  validation {
    condition     = var.create_vpc || can(regex("^vpc-[0-9a-f]+$", var.vpc_id))
    error_message = "vpc_id must be set to an existing VPC ID (vpc-...) when create_vpc is false."
  }
}

variable "subnet_id" {
  description = "ID of an existing subnet to use when create_vpc is false. Required when create_vpc is false."
  type        = string
  default     = ""

  validation {
    condition     = var.create_vpc || can(regex("^subnet-[0-9a-f]+$", var.subnet_id))
    error_message = "subnet_id must be set to an existing subnet ID (subnet-...) when create_vpc is false."
  }
}

variable "availability_zone" {
  description = "Availability zone for the created subnet. Leave empty for default placement."
  type        = string
  default     = ""
}

variable "private_ip" {
  description = "Fixed primary private IPv4 address for the instance. Must be inside the subnet's CIDR (10.0.1.0/24 when create_vpc is true) and not one of the five AWS-reserved addresses. Leave null to let AWS assign one. Changing it replaces the instance."
  type        = string
  default     = null

  validation {
    condition     = var.private_ip == null || can(cidrnetmask("${var.private_ip}/32"))
    error_message = "private_ip must be a valid IPv4 address."
  }
}

variable "user_data" {
  description = "Rendered user-data content passed directly to the instance. Takes precedence over user_data_script_path when set. Use this for templated user-data (e.g. templatefile()) where the content isn't a static file on disk."
  type        = string
  default     = ""
}

####################################################################################################
# S3 Access
variable "enable_s3_bucket_policy" {
  description = "Attach an S3 access policy (scoped to s3_bucket_name) to the instance role."
  type        = bool
  default     = false
}

variable "s3_bucket_name" {
  description = "Name of the S3 bucket the instance role may access (a bucket name, not an ARN). Required when enable_s3_bucket_policy is true."
  type        = string
  default     = ""

  validation {
    condition     = !var.enable_s3_bucket_policy || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.s3_bucket_name))
    error_message = "s3_bucket_name must be a valid S3 bucket name (3-63 lowercase letters, digits, '.' or '-', not an ARN) when enable_s3_bucket_policy is true."
  }
}

####################################################################################################
# Public DNS
variable "enable_public_dns" {
  description = "Create a public Route53 A record pointing at the instance's EIP. Requires allocate_eip, apex_domain and dns_name."
  type        = bool
  default     = false

  validation {
    condition     = !var.enable_public_dns || var.allocate_eip
    error_message = "enable_public_dns requires allocate_eip = true, because the DNS record points at the instance's Elastic IP."
  }
}

variable "apex_domain" {
  description = "Apex domain whose hosted zone holds the DNS record (e.g. example.com). Required when enable_public_dns is true."
  type        = string
  default     = ""

  validation {
    condition     = !var.enable_public_dns || trimsuffix(var.apex_domain, ".") != ""
    error_message = "apex_domain must be set when enable_public_dns is true."
  }
}

variable "dns_name" {
  description = "FQDN for the public DNS record (e.g. web.example.com). Must be apex_domain or a name under it. Required when enable_public_dns is true."
  type        = string
  default     = ""

  validation {
    condition = !var.enable_public_dns || (
      trimsuffix(var.dns_name, ".") != "" && (
        trimsuffix(var.dns_name, ".") == trimsuffix(var.apex_domain, ".") ||
        endswith(trimsuffix(var.dns_name, "."), ".${trimsuffix(var.apex_domain, ".")}")
      )
    )
    error_message = "dns_name must be set when enable_public_dns is true, and must be apex_domain itself or a name under it (e.g. web.example.com for example.com)."
  }
}

variable "enable_route53_policy" {
  description = "Attach a Route53 policy (scoped to route53_zone_id) to the instance role, for DNS-01 ACME challenges such as certbot cert issuance/renewal."
  type        = bool
  default     = false
}

variable "additional_iam_policy_json" {
  description = "Optional inline IAM policy document (JSON) added to the instance role, e.g. from jsonencode() or an aws_iam_policy_document. Attached before the instance launches."
  type        = string
  default     = ""

  validation {
    condition     = var.additional_iam_policy_json == "" || can(jsondecode(var.additional_iam_policy_json))
    error_message = "additional_iam_policy_json must be a valid JSON policy document."
  }
}

variable "additional_iam_policy_arns" {
  description = "Optional managed IAM policies to attach to the instance role, as a map of static names to policy ARNs (e.g. { cloudwatch = \"arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy\" }). Attached before the instance launches."
  type        = map(string)
  default     = {}
}

variable "route53_zone_id" {
  description = "Route53 hosted zone ID the instance may modify for DNS-01 challenges (e.g. Z0123456789ABCDEFGHIJ, without a /hostedzone/ prefix). Required when enable_route53_policy is true."
  type        = string
  default     = ""

  validation {
    condition     = !var.enable_route53_policy || can(regex("^Z[A-Z0-9]+$", var.route53_zone_id))
    error_message = "route53_zone_id must be a hosted zone ID such as Z0123456789ABCDEFGHIJ (no /hostedzone/ prefix) when enable_route53_policy is true."
  }
}
