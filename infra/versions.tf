terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = ">= 5.0"
    }
    pagerduty = {
      source  = "pagerduty/pagerduty"
      version = ">= 3.18"
    }
  }

  # The state is in the bucket that infra/bootstrap makes. Give the bucket
  # name when you run "tofu init" (see runbooks/00-first-time-setup.md).
  # The state holds the tunnel token and the PagerDuty keys: the bucket is
  # encrypted and private.
  backend "s3" {
    key          = "trip/prod.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

# The credentials come from the environment:
#   AWS:        your usual AWS login (AWS_PROFILE, for example)
#   Cloudflare: CLOUDFLARE_API_TOKEN
#   PagerDuty:  PAGERDUTY_TOKEN
provider "aws" {
  region              = var.region
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = {
      Project   = var.name
      ManagedBy = "opentofu"
      Source    = "github.com/${var.github_repository}/infra"
    }
  }
}

provider "cloudflare" {}

provider "pagerduty" {}
