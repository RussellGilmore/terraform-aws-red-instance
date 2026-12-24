# Red Instance Module Tests

Integration tests for the Red Instance module, written with
[Terratest](https://terratest.gruntwork.io/). Each test deploys one of the
module's examples to a real AWS account, checks the result, and destroys it.

## Test cases

Both tests run in parallel.

### `TestRedInstanceCreatesNetwork`

Deploys [`examples/complete`](../examples/complete), where the module creates
its own VPC (`create_vpc = true`). It checks that:

- an instance was created (`instance_id` starts with `i-`)
- an Elastic IP was allocated (`public_ip` is set)
- the instance received a private IP in the module's `10.0.1.0/24` subnet

### `TestRedInstanceUsesExistingNetwork`

Deploys [`examples/existing-network`](../examples/existing-network), which
builds a VPC outside the module and passes it in (`create_vpc = false`). It
checks that:

- the instance landed in the supplied VPC, not one the module created
- the pinned `private_ip` (`10.20.1.10`) was applied
- the security group's port 8080 rule references the source security group, not
  a CIDR
- the caller-supplied inline policy and the `CloudWatchAgentServerPolicy`
  managed policy are both on the instance role

## Running the tests

The tests create real, billable AWS resources (EC2 instances, an Elastic IP,
VPCs and IAM roles) and normally remove them when they finish.

```bash
cd tests
go test -v -timeout 20m
```

To run a single test:

```bash
cd tests
go test -v -timeout 20m -run TestRedInstanceCreatesNetwork
```

## AWS credentials and region

Credentials come from the standard AWS chain: environment variables
(`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`), `AWS_PROFILE`, or SSO.

The region is taken from `AWS_REGION`, then `AWS_DEFAULT_REGION`, and defaults
to `us-east-1`.

## Keeping resources for inspection

Each test runs three stages: `setup`, `validate` and `teardown`. Set
`SKIP_<stage>=true` to skip one. For example, to leave the resources in place
after a run:

```bash
SKIP_teardown=true go test -v -timeout 20m -run TestRedInstanceCreatesNetwork
```

Then destroy them yourself from the example's directory:

```bash
cd ../examples/complete
terraform destroy
```
