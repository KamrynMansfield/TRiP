# The secrets of the app, in AWS Systems Manager Parameter Store.
#
# OpenTofu creates each parameter with the value "unset". You put in the real
# value with the AWS CLI (runbooks/05-rotate-a-secret.md). OpenTofu then
# ignores the value, so the API keys are never in the OpenTofu state or in
# this repository.

locals {
  app_secrets = {
    "census-api-key" = "The Census API key that all users share. If it is unset, the app asks each user for a key."
    "eia-api-key"    = "The EIA API key, for gas prices. If it is unset, the model does not use gas price."
    "carto-api-key"  = "Optional. The key for the base map."
  }
}

resource "aws_ssm_parameter" "app_secret" {
  for_each = local.app_secrets

  name        = "${var.parameter_path}/${each.key}"
  description = each.value
  type        = "SecureString"
  value       = "unset"

  lifecycle {
    ignore_changes = [value]
  }
}

# The token that lets cloudflared connect the tunnel. OpenTofu makes the
# tunnel, so it also writes the token here. This value is in the state.
resource "aws_ssm_parameter" "tunnel_token" {
  name        = "${var.parameter_path}/tunnel-token"
  description = "The Cloudflare Tunnel token for cloudflared. Managed by OpenTofu."
  type        = "SecureString"
  value       = data.cloudflare_zero_trust_tunnel_cloudflared_token.trip.token
}

# The ID of the image that the instance starts from. The deploy workflow
# writes a new ID after each image build.
#
# AWS examines the launch template when the Auto Scaling group is made, so
# the parameter must hold the ID of a real image from the start. The first
# value is the plain Ubuntu image that the app image is built from. No
# instance starts from it: the group is empty until deploy_instance is true,
# which you set after the first image build.
data "aws_ami" "ubuntu" {
  owners      = ["099720109477"] # Canonical
  most_recent = true

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-resolute-26.04-arm64-server-*"]
  }
  filter {
    name   = "architecture"
    values = ["arm64"]
  }
}

resource "aws_ssm_parameter" "ami_id" {
  name        = "${var.parameter_path}/ami-id"
  description = "The AMI of production. The deploy workflow changes it."
  type        = "String"
  data_type   = "aws:ec2:image"
  value       = data.aws_ami.ubuntu.id

  lifecycle {
    ignore_changes = [value]
  }
}
