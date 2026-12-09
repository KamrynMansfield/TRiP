variable "name" {
  type        = string
  default     = "trip-prod"
  description = "The prefix for the names of all resources."
}

variable "region" {
  type    = string
  default = "us-west-2"
}

variable "aws_account_id" {
  type        = string
  description = "The AWS account for production. OpenTofu stops if your credentials are for a different account."
}

variable "instance_type" {
  type        = string
  default     = "t4g.medium"
  description = "2 vCPU and 4 GB. See the Instance Size section of the README for the measurements."
}

variable "deploy_instance" {
  type        = bool
  default     = false
  description = "Set to true after the first image is built. While it is false, the Auto Scaling group has no instance."
}

variable "parameter_path" {
  type        = string
  default     = "/trip/prod"
  description = "The path in Parameter Store for the secrets and the image ID."
}

variable "github_repository" {
  type        = string
  default     = "OneBusAway/TRiP"
  description = "The GitHub repository that can build images and deploy."
}

variable "create_github_oidc_provider" {
  type        = bool
  default     = true
  description = "An AWS account can have only one GitHub OIDC provider. Set to false if the account has one."
}

variable "cloudflare_account_id" {
  type = string
}

variable "cloudflare_zone" {
  type        = string
  description = "The Cloudflare zone (domain) of the app, for example example.org."
}

variable "hostname" {
  type        = string
  description = "The full host name of the app, for example trip.example.org. It must be in cloudflare_zone."
}

variable "pagerduty_escalation_policy" {
  type        = string
  description = "The name of the PagerDuty escalation policy that gets the incidents. It must exist."
}

variable "monthly_budget_usd" {
  type        = number
  default     = 60
  description = "An alert goes to PagerDuty (low urgency) when the AWS cost of the month is forecast to pass this amount."
}

variable "enable_inspector" {
  type        = bool
  default     = true
  description = "Turns on Amazon Inspector for EC2 in this account and region. It finds packages with known vulnerabilities. Set to false if the account manages Inspector in a different place."
}

variable "log_retention_days" {
  type    = number
  default = 90
}

variable "github_oidc_subject_prefix" {
  type        = string
  description = "The start of the 'sub' claim in the token that GitHub Actions gives AWS. GitHub puts the IDs of the owner and the repository in it for repositories that use the immutable form. To see the value: gh api repos/<owner>/<repo>/actions/oidc/customization/sub"
  default     = "repo:OneBusAway@1428806/TRiP@1487760613"
}
