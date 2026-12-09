# Builds the machine image (AMI) that production runs.
#
# The image has the operating system, R, the R packages and the app. An
# instance that starts from it needs no install step, so a replacement
# instance is in operation in a few minutes.
#
# The deploy workflow (.github/workflows/deploy.yaml) runs this file. You do
# not usually run it by hand. See infra/runbooks/04-deploy-and-roll-back.md.

packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = ">= 1.3.0"
    }
  }
}

variable "region" {
  type    = string
  default = "us-west-2"
}

variable "name" {
  type        = string
  default     = "trip-prod"
  description = "The same value as the name variable of infra/."
}

variable "r_version" {
  type        = string
  default     = "4.6.2"
  description = "The R version of production. The Dockerfile has the same version."
}

variable "git_sha" {
  type        = string
  description = "The commit that the image is built from."
}

variable "source_archive" {
  type        = string
  description = "A tar file of the repository at git_sha (from git archive)."
}

variable "subnet_id" {
  type        = string
  description = "The subnet for the build instance. An output of infra/."
}

variable "security_group_id" {
  type        = string
  description = "The security group for the build instance (no inbound rules). An output of infra/."
}

variable "instance_profile" {
  type        = string
  description = "The instance profile for the build instance. An output of infra/."
}

locals {
  timestamp = formatdate("YYYYMMDD-hhmmss", timestamp())
}

source "amazon-ebs" "trip" {
  region        = var.region
  ami_name      = "${var.name}-${local.timestamp}-${substr(var.git_sha, 0, 7)}"
  instance_type = "t4g.medium"

  # Ubuntu 26.04 LTS for ARM64, from Canonical. The R packages come as built
  # files for this release, the same release as the Docker image of CI.
  source_ami_filter {
    owners      = ["099720109477"]
    most_recent = true
    filters = {
      name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-resolute-26.04-arm64-server-*"
      architecture        = "arm64"
      virtualization-type = "hvm"
      root-device-type    = "ebs"
    }
  }

  # The build instance has no inbound port. Packer connects through AWS
  # Systems Manager, as an operator does.
  communicator         = "ssh"
  ssh_username         = "ubuntu"
  # Remove the temporary key of Packer from the image.
  ssh_clear_authorized_keys = true
  ssh_interface        = "session_manager"
  iam_instance_profile = var.instance_profile

  subnet_id                   = var.subnet_id
  security_group_id           = var.security_group_id
  associate_public_ip_address = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = 30
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  run_tags = {
    Name    = "${var.name}-image-build"
    Project = var.name
  }

  tags = {
    Name      = "${var.name}-${local.timestamp}"
    Project   = var.name
    GitSha    = var.git_sha
    RVersion  = var.r_version
    BuildTime = local.timestamp
  }
}

build {
  sources = ["source.amazon-ebs.trip"]

  provisioner "shell" {
    inline = ["mkdir -p /tmp/trip-build/src /tmp/trip-build/files"]
  }

  provisioner "file" {
    source      = var.source_archive
    destination = "/tmp/trip-build/source.tar"
  }

  provisioner "file" {
    source      = "${path.root}/files/"
    destination = "/tmp/trip-build/files"
  }

  provisioner "shell" {
    environment_vars = [
      "R_VERSION=${var.r_version}",
      "GIT_SHA=${var.git_sha}",
    ]
    # "sudo -E" does not work: the sudo of Ubuntu 26.04 (sudo-rs) does not keep
    # the environment. "env" gives the variables to the script.
    execute_command = "sudo env {{ .Vars }} bash -euo pipefail '{{ .Path }}'"
    script          = "${path.root}/provision.sh"
  }

  post-processor "manifest" {
    output     = "packer-manifest.json"
    strip_path = true
  }
}
