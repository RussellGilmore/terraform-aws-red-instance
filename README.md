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
<!-- END_TF_DOCS -->
<!-- prettier-ignore-end -->
