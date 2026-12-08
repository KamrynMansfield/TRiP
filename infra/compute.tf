# The instance, as an Auto Scaling group of one.
#
# The group is not here to add instances under load. It is the part of AWS
# that says "one instance of this kind must always be in operation". When the
# instance fails, or the watchdog on it reports that the app cannot recover,
# the group ends the instance and starts a new one from the image.

resource "aws_launch_template" "trip" {
  name        = var.name
  description = "TRiP production instance"

  # The image ID is read from Parameter Store when an instance starts. The
  # deploy workflow changes the parameter, so a new image needs no OpenTofu
  # run.
  image_id      = "resolve:ssm:${aws_ssm_parameter.ami_id.name}"
  instance_type = var.instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.instance.arn
  }

  network_interfaces {
    associate_public_ip_address = true
    security_groups             = [aws_security_group.instance.id]
    delete_on_termination       = true
  }

  # No key_name: there is no SSH key. Access is through Systems Manager.

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled" # trip-load-config reads the tags
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  # "standard" stops the instance from using more CPU credits than it has,
  # so the cost cannot go above the instance price. A busy instance becomes
  # slow, and the CPU credit alarm tells you.
  credit_specification {
    cpu_credits = "standard"
  }

  monitoring {
    enabled = false
  }

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name              = var.name
      Project           = var.name
      TripParameterPath = var.parameter_path
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags = {
      Name    = var.name
      Project = var.name
    }
  }

  update_default_version = true
}

resource "aws_autoscaling_group" "trip" {
  name                = local.asg_name
  min_size            = var.deploy_instance ? 1 : 0
  max_size            = 1
  desired_capacity    = var.deploy_instance ? 1 : 0
  vpc_zone_identifier = aws_subnet.public[*].id

  # EC2 status checks, and the report of the watchdog on the instance.
  health_check_type         = "EC2"
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.trip.id
    version = "$Latest"
  }

  # A deploy replaces the instance: the old one stops, then the new one
  # starts. The app is out of operation for approximately 3 minutes. Two
  # instances at the same time would divide the requests of one user
  # between them, which a Shiny session cannot survive.
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 0
      instance_warmup        = 120
    }
  }

  metrics_granularity = "1Minute"
  enabled_metrics     = ["GroupInServiceInstances", "GroupDesiredCapacity", "GroupTerminatingInstances"]

  # AWS can move the instance to a different zone to balance the zones.
  # With one instance that is only an interruption.
  suspended_processes = ["AZRebalance"]

  tag {
    key                 = "Project"
    value               = var.name
    propagate_at_launch = false
  }
}
