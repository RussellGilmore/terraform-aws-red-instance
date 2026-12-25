# Red Instance

## [![Red EC2 Module](https://github.com/RussellGilmore/red-instance/actions/workflows/module-test.yml/badge.svg?branch=main)](https://github.com/RussellGilmore/red-instance/actions/workflows/module-test.yml)

Launch a working EC2 instance with one module call — it can build its own
network, wires up an IAM role, and is reachable immediately through AWS Session
Manager. No SSH keys, no bastion, no manual setup.

**Requirements:**

1. Terraform >= 1.17.0
2. Trivy >= 0.77.0

Trivy can be installed via Homebrew on macOS with the command:

```bash
brew install aquasecurity/trivy/trivy
```

## Security posture

- **No SSH key pair** — access is via SSM Session Manager. No private key is
  generated, written to disk, or stored in Terraform state.
- IMDSv2 required; root EBS volume encrypted
- Instance role starts with only `AmazonSSMManagedInstanceCore`. Everything else
  is opt-in: a bucket-scoped S3 policy, a zone-scoped Route 53 policy for DNS-01
  challenges, and any inline or managed policies you pass in
- **Ingress and egress are both caller-controlled.** Ingress opens only the
  ports you pass (examples open 80/443, never 22). Egress defaults to open
  because SSM and OS updates need it, and can be narrowed via `egress_rules`.
- Inputs are validated at plan, so a missing zone ID, bucket name or network ID
  fails with a clear error instead of producing an empty or mis-scoped policy
- Scanned with Trivy and gitleaks; integration-tested with Terratest across both
  networking paths (module-created and caller-supplied)

## Features

- Provisions an EC2 instance accessed exclusively via AWS SSM Session Manager —
  no SSH key pair is created or attached
- Defaults to a pinned Ubuntu 26.04 LTS arm64 image on Graviton (`t4g.small`)
- IMDSv2 required and root EBS volume encrypted by default
- Dynamically creates ingress security group rules from a caller-supplied list
- Configurable egress rules, defaulting to the outbound access SSM and OS
  updates require
- Optionally provisions a minimal public VPC, or drops into an existing network
  you supply
- Optionally allocates an Elastic IP and creates a public Route 53 DNS record
  for it
- Optionally attaches a bucket-scoped S3 access policy to the instance role
- Optionally attaches a zone-scoped Route 53 policy for DNS-01 certificate
  challenges (e.g. certbot)
- Optionally extends the instance role with a caller-supplied inline policy
  and/or managed policy ARNs, attached before the instance launches
- Optionally passes a user data script into instance creation
- Ships an optional setup script ([`scripts/init.sh`](./scripts/init.sh)) that
  installs a signature-verified AWS CLI v2 and common admin tools, unattended

## Usage

Self-contained (creates a minimal public VPC) — see
[`examples/complete`](./examples/complete):

```hcl
provider "aws" {
  region = "us-east-1"
}

module "instance" {
  source  = "RussellGilmore/red-instance/aws"
  version = "~> 3.0"

  project_name  = "my-project"
  instance_name = "web"

  ingress_rules = [{
    description = "HTTPS from anywhere"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }]
}
```

Connect with: `aws ssm start-session --target <instance_id>`.

### Existing network

To place the instance in an existing network, set `create_vpc = false` and pass
`vpc_id`/`subnet_id` — see
[`examples/existing-network`](./examples/existing-network). With
[red-network](https://github.com/RussellGilmore/terraform-aws-red-network), that
looks like this:

```hcl
variable "region" {
  type    = string
  default = "us-east-1"
}

variable "project_name" {
  type    = string
  default = "red-networked"
}

provider "aws" {
  region = var.region
}

module "network" {
  source  = "RussellGilmore/red-network/aws"
  version = "~> 3.0"

  project_name = var.project_name
  vpc_name     = "${var.project_name}-vpc"
  vpc_cidr     = "10.0.0.0/16"

  subnets = {
    public-1a = {
      name              = "${var.project_name}-public-1a"
      cidr_block        = "10.0.1.0/24"
      availability_zone = "${var.region}a"
      type              = "public"
    }
  }
}

module "red_instance" {
  source  = "RussellGilmore/red-instance/aws"
  version = "~> 3.0"

  project_name  = var.project_name
  instance_name = "red-networked"

  # Consume the network red-network built.
  create_vpc = false
  vpc_id     = module.network.vpc_id
  subnet_id  = module.network.public_subnet_ids[0]

  # SSM-only access; open just the public service ports.
  ingress_rules = [
    {
      description = "HTTPS from anywhere"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = ["0.0.0.0/0"]
    }
  ]

  # egress_rules is omitted, so it defaults to unrestricted outbound
  # (required for SSM connectivity and OS updates).

  additional_tags = {
    Environment = "example"
  }
}

output "instance_id" {
  value = module.red_instance.instance_id
}

output "public_ip" {
  value = module.red_instance.public_ip
}

output "vpc_id" {
  value = module.red_instance.vpc_id
}
```

### Public DNS and IAM access

Everything here is off by default. Turn on only what the instance needs:

```hcl
module "instance" {
  source  = "RussellGilmore/red-instance/aws"
  version = "~> 3.0"

  project_name  = "my-project"
  instance_name = "web"
  ingress_rules = [] # add the ports your service needs

  # A record for the instance's Elastic IP (allocate_eip defaults to true).
  enable_public_dns = true
  apex_domain       = "example.com"
  dns_name          = "web.example.com"

  # Let certbot answer DNS-01 challenges in this hosted zone only.
  enable_route53_policy = true
  route53_zone_id       = "Z0123456789ABCDEFGHIJ"

  # Read and write one S3 bucket (a bucket name, not an ARN).
  enable_s3_bucket_policy = true
  s3_bucket_name          = "my-project-data"
}
```

`public_ip` and `public_dns` are `null` when the instance has no public IP or
DNS record, so they can be checked with `!= null` or wrapped in `try()`.

### Choosing the AMI

The default `ami_name` is a dated Ubuntu 26.04 LTS (Resolute Raccoon) arm64
build, so your instance only changes when you upgrade the module or set
`ami_name` yourself. **Changing the AMI replaces the instance.**

To find the newest build:

```bash
aws ec2 describe-images --owners 099720109477 --region us-east-1 \
  --filters "Name=name,Values=ubuntu/images/hvm-ssd-gp3/ubuntu-*-26.04-arm64-server-*" \
  --query 'reverse(sort_by(Images,&CreationDate))[:3].[Name,CreationDate]' \
  --output table
```

The default image is arm64, so keep a Graviton `instance_type` (`t4g`, `m7g`,
...) or switch both to amd64 together.

### Optional setup script

[`scripts/init.sh`](./scripts/init.sh) prepares a fresh Ubuntu instance:

- installs AWS CLI v2 for the instance's architecture, after checking the
  installer's signature against the AWS CLI Team key
- installs common admin tools: `jq`, `yq`, `htop`, `tmux`, `tree`, `ncdu` and
  `dig`
- keeps automatic security updates on
- optionally adds a swap file (`--swap 2G`) and switches time sync to the Amazon
  Time Sync Service (`--amazon-time-sync`)

It never prompts and is safe to run again, so it works as user data, through SSM
Run Command, or by hand. Output goes to `/var/log/red-instance-init.log`.

**As user data:** copy the script into your configuration, adjust the settings
at the top if needed, and pass it to the module:

```hcl
module "instance" {
  source  = "RussellGilmore/red-instance/aws"
  version = "~> 3.0"

  # ...

  user_data_script_path = "${path.module}/scripts/init.sh"
}
```

User data only runs on an instance's first boot. Adding it to an existing
instance makes Terraform stop and start that instance, and the script won't run.

**By hand:** in a Session Manager session, download the script from a release
tag rather than `main`, then run it:

```bash
curl -fsSLO https://raw.githubusercontent.com/RussellGilmore/terraform-aws-red-instance/v3.0.0/scripts/init.sh
sudo bash init.sh --swap 2G
```

Run `bash init.sh --help` for every option.

The instance needs outbound HTTPS to `awscli.amazonaws.com` and
`keyserver.ubuntu.com`. If the signing key can't be fetched, the script stops
rather than installing an unverified CLI.

Don't run `aws configure` on the instance: the instance role already provides
credentials, and `aws configure` would store long-lived keys that take priority
over them.

## Testing

Integration tests deploy both examples to a real AWS account with Terratest. See
[`tests/README.md`](./tests/README.md) for what they check and how to run them.

<!-- prettier-ignore-start -->
<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.17.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.75.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.75.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_eip.red_instance_eip](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eip) | resource |
| [aws_iam_instance_profile.red_instance_profile](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_instance_profile) | resource |
| [aws_iam_role.red_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.additional](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.route53_policy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.s3_bucket_policy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.additional](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_iam_role_policy_attachment.red_ssm_policy_attachment](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_instance.red-instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/instance) | resource |
| [aws_internet_gateway.igw](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/internet_gateway) | resource |
| [aws_route53_record.red_instance_dns](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [aws_route_table.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table) | resource |
| [aws_route_table_association.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table_association) | resource |
| [aws_security_group.red_sg](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_subnet.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_vpc.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc) | resource |
| [aws_ami.red_ami](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_availability_zones.standard](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/availability_zones) | data source |
| [aws_ec2_instance_type_offerings.supported](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ec2_instance_type_offerings) | data source |
| [aws_route53_zone.zone](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route53_zone) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_additional_iam_policy_arns"></a> [additional\_iam\_policy\_arns](#input\_additional\_iam\_policy\_arns) | Optional managed IAM policies to attach to the instance role, as a map of static names to policy ARNs (e.g. { cloudwatch = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy" }). Attached before the instance launches. | `map(string)` | `{}` | no |
| <a name="input_additional_iam_policy_json"></a> [additional\_iam\_policy\_json](#input\_additional\_iam\_policy\_json) | Optional inline IAM policy document (JSON) added to the instance role, e.g. from jsonencode() or an aws\_iam\_policy\_document. Attached before the instance launches. | `string` | `""` | no |
| <a name="input_additional_tags"></a> [additional\_tags](#input\_additional\_tags) | Additional tags to apply to all resources created by this module. | `map(string)` | `{}` | no |
| <a name="input_allocate_eip"></a> [allocate\_eip](#input\_allocate\_eip) | Controls whether an Elastic IP should be allocated. | `bool` | `true` | no |
| <a name="input_ami_name"></a> [ami\_name](#input\_ami\_name) | Name (or name pattern) of the AMI to launch. Defaults to a dated Ubuntu 26.04 LTS (Resolute Raccoon) arm64 build, so a module upgrade is the only thing that changes it; set this to choose your own image. Changing the AMI replaces the instance. | `string` | `"ubuntu/images/hvm-ssd-gp3/ubuntu-resolute-26.04-arm64-server-20261218"` | no |
| <a name="input_ami_owner"></a> [ami\_owner](#input\_ami\_owner) | The owner account ID of the AMI. | `string` | `"099720109477"` | no |
| <a name="input_apex_domain"></a> [apex\_domain](#input\_apex\_domain) | Apex domain whose hosted zone holds the DNS record (e.g. example.com). Required when enable\_public\_dns is true. | `string` | `""` | no |
| <a name="input_availability_zone"></a> [availability\_zone](#input\_availability\_zone) | Availability zone for the created subnet. Leave empty for default placement. | `string` | `""` | no |
| <a name="input_create_vpc"></a> [create\_vpc](#input\_create\_vpc) | Create a minimal public VPC (single subnet + IGW) for the instance. Set false to place the instance in an existing VPC via vpc\_id/subnet\_id. | `bool` | `true` | no |
| <a name="input_disable_api_stop"></a> [disable\_api\_stop](#input\_disable\_api\_stop) | Controls whether API stop is disabled. | `bool` | `false` | no |
| <a name="input_disable_api_termination"></a> [disable\_api\_termination](#input\_disable\_api\_termination) | Controls whether API termination is disabled. | `bool` | `false` | no |
| <a name="input_dns_name"></a> [dns\_name](#input\_dns\_name) | FQDN for the public DNS record (e.g. web.example.com). Must be apex\_domain or a name under it. Required when enable\_public\_dns is true. | `string` | `""` | no |
| <a name="input_egress_rules"></a> [egress\_rules](#input\_egress\_rules) | List of egress rules for the instance security group. Defaults to unrestricted outbound, which SSM Session Manager and OS package updates require. Narrow this if your environment provides SSM VPC endpoints. | <pre>list(object({<br/>    description = string<br/>    from_port   = number<br/>    to_port     = number<br/>    protocol    = string<br/>    cidr_blocks = list(string)<br/>  }))</pre> | <pre>[<br/>  {<br/>    "cidr_blocks": [<br/>      "0.0.0.0/0"<br/>    ],<br/>    "description": "Allow all outbound traffic",<br/>    "from_port": 0,<br/>    "protocol": "-1",<br/>    "to_port": 0<br/>  }<br/>]</pre> | no |
| <a name="input_enable_public_dns"></a> [enable\_public\_dns](#input\_enable\_public\_dns) | Create a public Route53 A record pointing at the instance's EIP. Requires allocate\_eip, apex\_domain and dns\_name. | `bool` | `false` | no |
| <a name="input_enable_route53_policy"></a> [enable\_route53\_policy](#input\_enable\_route53\_policy) | Attach a Route53 policy (scoped to route53\_zone\_id) to the instance role, for DNS-01 ACME challenges such as certbot cert issuance/renewal. | `bool` | `false` | no |
| <a name="input_enable_s3_bucket_policy"></a> [enable\_s3\_bucket\_policy](#input\_enable\_s3\_bucket\_policy) | Attach an S3 access policy (scoped to s3\_bucket\_name) to the instance role. | `bool` | `false` | no |
| <a name="input_ingress_rules"></a> [ingress\_rules](#input\_ingress\_rules) | List of ingress rules for the instance security group. Each rule admits traffic from cidr\_blocks, security\_groups (IDs of source security groups, e.g. a load balancer's), or both. Access is via SSM Session Manager by default; only open inbound ports you actually serve (e.g. 80/443). | <pre>list(object({<br/>    description     = string<br/>    from_port       = number<br/>    to_port         = number<br/>    protocol        = string<br/>    cidr_blocks     = optional(list(string), [])<br/>    security_groups = optional(list(string), [])<br/>  }))</pre> | n/a | yes |
| <a name="input_instance_name"></a> [instance\_name](#input\_instance\_name) | The name of the instance. | `string` | n/a | yes |
| <a name="input_instance_tags"></a> [instance\_tags](#input\_instance\_tags) | Tags to apply only to the EC2 instance resource. | `map(string)` | `{}` | no |
| <a name="input_instance_type"></a> [instance\_type](#input\_instance\_type) | The instance type to use for the instance. | `string` | `"t4g.small"` | no |
| <a name="input_private_ip"></a> [private\_ip](#input\_private\_ip) | Fixed primary private IPv4 address for the instance. Must be inside the subnet's CIDR (10.0.1.0/24 when create\_vpc is true) and not one of the five AWS-reserved addresses. Leave null to let AWS assign one. Changing it replaces the instance. | `string` | `null` | no |
| <a name="input_project_name"></a> [project\_name](#input\_project\_name) | Project name used for naming and the Project tag. | `string` | n/a | yes |
| <a name="input_route53_zone_id"></a> [route53\_zone\_id](#input\_route53\_zone\_id) | Route53 hosted zone ID the instance may modify for DNS-01 challenges (e.g. Z0123456789ABCDEFGHIJ, without a /hostedzone/ prefix). Required when enable\_route53\_policy is true. | `string` | `""` | no |
| <a name="input_s3_bucket_name"></a> [s3\_bucket\_name](#input\_s3\_bucket\_name) | Name of the S3 bucket the instance role may access (a bucket name, not an ARN). Required when enable\_s3\_bucket\_policy is true. | `string` | `""` | no |
| <a name="input_subnet_id"></a> [subnet\_id](#input\_subnet\_id) | ID of an existing subnet to use when create\_vpc is false. Required when create\_vpc is false. | `string` | `""` | no |
| <a name="input_user_data"></a> [user\_data](#input\_user\_data) | Rendered user-data content passed directly to the instance. Takes precedence over user\_data\_script\_path when set. Use this for templated user-data (e.g. templatefile()) where the content isn't a static file on disk. | `string` | `""` | no |
| <a name="input_user_data_script_path"></a> [user\_data\_script\_path](#input\_user\_data\_script\_path) | Path to a user data script to run on first boot. | `string` | `""` | no |
| <a name="input_volume_size"></a> [volume\_size](#input\_volume\_size) | The size of the root volume in GB. | `number` | `30` | no |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | ID of an existing VPC to use when create\_vpc is false. Required when create\_vpc is false. | `string` | `""` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_instance_id"></a> [instance\_id](#output\_instance\_id) | The ID of the EC2 instance. |
| <a name="output_instance_profile_name"></a> [instance\_profile\_name](#output\_instance\_profile\_name) | Name of the instance profile attached to the instance. |
| <a name="output_private_ip"></a> [private\_ip](#output\_private\_ip) | The primary private IPv4 address of the instance — the pinned private\_ip when set, otherwise the one AWS assigned. |
| <a name="output_public_dns"></a> [public\_dns](#output\_public\_dns) | The FQDN of the instance's public Route 53 record. Null when enable\_public\_dns is false. |
| <a name="output_public_ip"></a> [public\_ip](#output\_public\_ip) | The instance's public IPv4 address: the Elastic IP when allocate\_eip is true, otherwise the address AWS auto-assigned at launch. Null when the instance has no public IP. |
| <a name="output_role_arn"></a> [role\_arn](#output\_role\_arn) | ARN of the instance's IAM role. |
| <a name="output_role_name"></a> [role\_name](#output\_role\_name) | Name of the instance's IAM role, for attaching policies outside the module. |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | The ID of the instance security group. |
| <a name="output_subnet_id"></a> [subnet\_id](#output\_subnet\_id) | The subnet ID the instance is deployed in — created by the module when create\_vpc is true, or the supplied subnet\_id when false. |
| <a name="output_vpc_id"></a> [vpc\_id](#output\_vpc\_id) | The VPC ID the instance is deployed in — created by the module when create\_vpc is true, or the supplied vpc\_id when false. |
<!-- END_TF_DOCS -->
<!-- prettier-ignore-end -->
