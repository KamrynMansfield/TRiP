# The permissions of the instance. It can do only what it needs:
#   - be managed through Systems Manager (your shell, with no SSH)
#   - read parameters. The AWS policy for Systems Manager lets an instance
#     read all the parameters of the account, not only its own. This account
#     is for TRiP production only, so there are no others.
#   - send its logs and metrics
#   - tell its Auto Scaling group that it is unhealthy

data "aws_caller_identity" "current" {}

locals {
  account_id    = data.aws_caller_identity.current.account_id
  parameter_arn = "arn:aws:ssm:${var.region}:${local.account_id}:parameter${var.parameter_path}"
  asg_name      = var.name
  asg_arn       = "arn:aws:autoscaling:${var.region}:${local.account_id}:autoScalingGroup:*:autoScalingGroupName/${local.asg_name}"
}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = "${var.name}-instance"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "instance_ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "instance" {
  statement {
    sid       = "ReadOwnParameters"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    resources = ["${local.parameter_arn}/*"]
  }

  statement {
    sid     = "WriteLogs"
    actions = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = [
      "${aws_cloudwatch_log_group.app.arn}:*",
      "${aws_cloudwatch_log_group.os_updates.arn}:*",
    ]
  }

  statement {
    sid       = "WriteMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["TRiP", "TRiP/System"]
    }
  }

  statement {
    sid       = "AskForReplacement"
    actions   = ["autoscaling:SetInstanceHealth"]
    resources = [local.asg_arn]
  }

  statement {
    sid       = "CloudWatchAgentReadsTags"
    actions   = ["ec2:DescribeTags"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "instance" {
  name   = "trip"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.instance.json
}

resource "aws_iam_instance_profile" "instance" {
  name = "${var.name}-instance"
  role = aws_iam_role.instance.name
}

# The instance that Packer starts to build an image. It needs only Systems
# Manager, which Packer connects through.
#
# The AWS policy for Systems Manager (AmazonSSMManagedInstanceCore) also
# lets an instance read all parameters. The build instance runs programs
# that it downloads, so it gets an explicit "Deny" for the secrets.
resource "aws_iam_role" "image_build" {
  name               = "${var.name}-image-build"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

data "aws_iam_policy_document" "image_build_no_secrets" {
  statement {
    sid       = "NoSecrets"
    effect    = "Deny"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath", "ssm:GetParameterHistory"]
    resources = [local.parameter_arn, "${local.parameter_arn}/*"]
  }
}

resource "aws_iam_role_policy" "image_build_no_secrets" {
  name   = "no-secrets"
  role   = aws_iam_role.image_build.id
  policy = data.aws_iam_policy_document.image_build_no_secrets.json
}

resource "aws_iam_role_policy_attachment" "image_build_ssm" {
  role       = aws_iam_role.image_build.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "image_build" {
  name = "${var.name}-image-build"
  role = aws_iam_role.image_build.name
}
