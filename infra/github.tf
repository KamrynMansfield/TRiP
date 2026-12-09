# Lets the deploy workflow of the GitHub repository work in this AWS account
# with no stored AWS key. GitHub gives each workflow run a short-lived
# identity token (OIDC), and AWS exchanges it for the role below. Only runs
# on the main branch of the repository can take the role.

resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 1 : 0

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  github_oidc_arn = "arn:aws:iam::${local.account_id}:oidc-provider/token.actions.githubusercontent.com"
}

data "aws_iam_policy_document" "deploy_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_oidc_subject_prefix}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  name                 = "${var.name}-deploy"
  assume_role_policy   = data.aws_iam_policy_document.deploy_assume.json
  max_session_duration = 3600

  depends_on = [aws_iam_openid_connect_provider.github]
}

data "aws_iam_policy_document" "deploy" {
  # --- Build an image with Packer ---
  statement {
    sid = "PackerRead"
    # read-only
    actions   = ["ec2:Describe*", "ssm:DescribeInstanceInformation"]
    resources = ["*"]
  }

  # Packer can start only one kind of instance, in the subnet and the
  # security group of this project.
  statement {
    sid       = "PackerStartsOnlyTheBuildInstanceType"
    actions   = ["ec2:RunInstances"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:InstanceType"
      values   = ["t4g.medium"]
    }
  }

  statement {
    sid     = "PackerStartsItInThisNetwork"
    actions = ["ec2:RunInstances"]
    resources = concat(
      aws_subnet.public[*].arn,
      [
        aws_security_group.instance.arn,
        "arn:aws:ec2:${var.region}:${local.account_id}:network-interface/*",
        "arn:aws:ec2:${var.region}:${local.account_id}:volume/*",
        "arn:aws:ec2:${var.region}:${local.account_id}:key-pair/*",
        "arn:aws:ec2:${var.region}::image/*",
      ]
    )
  }

  # Tags on an instance or a volume: only when Packer creates it. The role
  # cannot put the "image-build" tag on an instance that exists and then end
  # it or connect to it.
  statement {
    sid     = "PackerTagsWhatItStarts"
    actions = ["ec2:CreateTags"]
    resources = [
      "arn:aws:ec2:${var.region}:${local.account_id}:instance/*",
      "arn:aws:ec2:${var.region}:${local.account_id}:volume/*",
      "arn:aws:ec2:${var.region}:${local.account_id}:network-interface/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["RunInstances"]
    }
  }

  # Packer puts tags on its temporary key pair when it creates it.
  statement {
    sid       = "PackerTagsItsKeyPair"
    actions   = ["ec2:CreateTags"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:key-pair/*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["CreateKeyPair"]
    }
  }

  statement {
    sid     = "PackerTagsImages"
    actions = ["ec2:CreateTags"]
    resources = [
      "arn:aws:ec2:${var.region}::image/*",
      "arn:aws:ec2:${var.region}::snapshot/*",
    ]
  }

  statement {
    sid = "PackerMakesTheImage"
    actions = [
      "ec2:CreateImage", "ec2:RegisterImage", "ec2:CreateKeyPair", "ec2:DeleteKeyPair",
      "ec2:CreateSnapshot", "ec2:ModifyImageAttribute",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "PackerEndsOnlyItsOwnInstances"
    actions   = ["ec2:TerminateInstances", "ec2:StopInstances"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:ResourceTag/Name"
      values   = ["${var.name}-image-build"]
    }
  }

  statement {
    sid       = "PackerGivesTheBuildInstanceItsRole"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.image_build.arn]
  }

  statement {
    sid       = "PackerReadsTheInstanceProfile"
    actions   = ["iam:GetInstanceProfile"]
    resources = [aws_iam_instance_profile.image_build.arn]
  }

  statement {
    sid       = "PackerConnectsThroughSystemsManager"
    actions   = ["ssm:StartSession"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Name"
      values   = ["${var.name}-image-build"]
    }
  }

  statement {
    sid       = "PackerSessionDocument"
    actions   = ["ssm:StartSession"]
    resources = ["arn:aws:ssm:${var.region}::document/AWS-StartPortForwardingSession"]
  }

  statement {
    sid       = "PackerEndsItsSession"
    actions   = ["ssm:TerminateSession", "ssm:ResumeSession"]
    resources = ["arn:aws:ssm:*:${local.account_id}:session/*"]
  }

  # --- Deploy the image ---
  statement {
    sid       = "SetTheImageOfProduction"
    actions   = ["ssm:PutParameter", "ssm:GetParameter", "ssm:GetParameters"]
    resources = [aws_ssm_parameter.ami_id.arn]
  }

  statement {
    sid       = "ReplaceTheInstance"
    actions   = ["autoscaling:StartInstanceRefresh", "autoscaling:CancelInstanceRefresh"]
    resources = [local.asg_arn]
  }

  statement {
    sid = "WatchTheDeploy"
    actions = [
      "autoscaling:DescribeInstanceRefreshes", "autoscaling:DescribeAutoScalingGroups",
      "cloudwatch:GetMetricStatistics",
    ]
    resources = ["*"]
  }

  # --- Remove old images ---
  statement {
    sid       = "RemoveOldImagesOfThisProject"
    actions   = ["ec2:DeregisterImage", "ec2:DeleteSnapshot"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:ResourceTag/Project"
      values   = [var.name]
    }
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}
