# Logs, metrics and alarms.
#
# Each alarm description starts with the runbook to use. PagerDuty shows the
# description in the incident.

locals {
  runbooks = "https://github.com/${var.github_repository}/blob/main/infra/runbooks"
  asg_dims = { AutoScalingGroupName = local.asg_name }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "${var.parameter_path}/app"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "os_updates" {
  name              = "${var.parameter_path}/os-updates"
  retention_in_days = var.log_retention_days
}

# ---------------------------------------------------------------- page ----

# The watchdog on the instance sends AppHealthy (1 or 0) each minute. The
# alarm also goes off when the metric stops, which is what occurs when the
# instance is gone.
resource "aws_cloudwatch_metric_alarm" "app_down" {
  alarm_name        = "${var.name}-app-down"
  alarm_description = "Runbook: ${local.runbooks}/02-site-is-down.md | The app did not answer its health check for 10 minutes, or the instance sent no report."
  namespace         = "TRiP"
  metric_name       = "AppHealthy"
  dimensions        = local.asg_dims
  statistic         = "Minimum"
  period            = 60
  # 10 minutes: a deploy or a restart for updates stops the reports for 3 to
  # 5 minutes, and must not page.
  evaluation_periods  = 10
  datapoints_to_alarm = 10
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.page.arn]
  ok_actions          = [aws_sns_topic.page.arn]
  actions_enabled     = var.deploy_instance
}

resource "aws_cloudwatch_metric_alarm" "tunnel_down" {
  alarm_name          = "${var.name}-tunnel-down"
  alarm_description   = "Runbook: ${local.runbooks}/02-site-is-down.md | The Cloudflare Tunnel was not connected for 10 minutes. Visitors cannot get to the app."
  namespace           = "TRiP"
  metric_name         = "TunnelReady"
  dimensions          = local.asg_dims
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 10
  datapoints_to_alarm = 10
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching" # app_down covers an instance that is gone
  alarm_actions       = [aws_sns_topic.page.arn]
  ok_actions          = [aws_sns_topic.page.arn]
  actions_enabled     = var.deploy_instance
}

# ------------------------------------------------------- low urgency ----

resource "aws_cloudwatch_metric_alarm" "memory_high" {
  alarm_name          = "${var.name}-memory-high"
  alarm_description   = "Runbook: ${local.runbooks}/03-memory-and-workers.md | Memory use was above 90% for 10 minutes."
  namespace           = "TRiP/System"
  metric_name         = "mem_used_percent"
  dimensions          = local.asg_dims
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = 90
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.notify.arn]
  ok_actions          = [aws_sns_topic.notify.arn]
}

resource "aws_cloudwatch_metric_alarm" "disk_high" {
  alarm_name          = "${var.name}-disk-high"
  alarm_description   = "Runbook: ${local.runbooks}/03-memory-and-workers.md#the-disk-is-full | The disk is more than 80% full."
  namespace           = "TRiP/System"
  metric_name         = "disk_used_percent"
  dimensions          = local.asg_dims
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = 80
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.notify.arn]
  ok_actions          = [aws_sns_topic.notify.arn]
}

resource "aws_cloudwatch_metric_alarm" "cpu_credits_charged" {
  alarm_name          = "${var.name}-cpu-credits-charged"
  alarm_description   = "Runbook: ${local.runbooks}/03-memory-and-workers.md#cpu-credits | The instance used more CPU than its type includes for 3 hours. AWS charges for the difference."
  namespace           = "AWS/EC2"
  metric_name         = "CPUSurplusCreditsCharged"
  dimensions          = local.asg_dims
  statistic           = "Maximum"
  period              = 3600
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.notify.arn]
  ok_actions          = [aws_sns_topic.notify.arn]
}

# Counts the lines that the app writes when it catches an error:
#   [TRiP] ERROR step=<step> session=<id> ...: <cause>
resource "aws_cloudwatch_log_metric_filter" "app_errors" {
  name           = "${var.name}-app-errors"
  log_group_name = aws_cloudwatch_log_group.app.name
  pattern        = "\"[TRiP] ERROR\""

  metric_transformation {
    namespace     = "TRiP"
    name          = "AppErrors"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "app_errors" {
  alarm_name          = "${var.name}-app-errors"
  alarm_description   = "Runbook: ${local.runbooks}/07-census-or-eia-outage.md | The app logged 5 or more errors in 15 minutes. Usually one of the outside servers (Census, EIA) has a problem."
  namespace           = "TRiP"
  metric_name         = "AppErrors"
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.notify.arn]
}

# The app writes "step=workers" when a worker process died. The usual cause
# is that the instance had no memory left.
resource "aws_cloudwatch_log_metric_filter" "worker_died" {
  name           = "${var.name}-worker-died"
  log_group_name = aws_cloudwatch_log_group.app.name
  pattern        = "\"[TRiP] ERROR step=workers\""

  metric_transformation {
    namespace     = "TRiP"
    name          = "WorkerDied"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "worker_died" {
  alarm_name          = "${var.name}-worker-died"
  alarm_description   = "Runbook: ${local.runbooks}/03-memory-and-workers.md | A worker process died and the app replaced it. The usual cause is not enough memory."
  namespace           = "TRiP"
  metric_name         = "WorkerDied"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.notify.arn]
}

# The instance was replaced by the Auto Scaling group. This is expected one
# time for each deploy. One replacement shows in the metric for a few
# minutes. 8 minutes in one hour is a sign of 2 or more replacements.
resource "aws_cloudwatch_metric_alarm" "instance_replaced_again" {
  alarm_name          = "${var.name}-instance-replaced-again"
  alarm_description   = "Runbook: ${local.runbooks}/02-site-is-down.md#the-instance-is-replaced-again-and-again | The instance was replaced 2 or more times in one hour."
  namespace           = "AWS/AutoScaling"
  metric_name         = "GroupTerminatingInstances"
  dimensions          = local.asg_dims
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 60
  datapoints_to_alarm = 8
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.notify.arn]
}

# ------------------------------------------------------------- cost ----

resource "aws_budgets_budget" "monthly" {
  name         = "${var.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 100
    threshold_type            = "PERCENTAGE"
    notification_type         = "FORECASTED"
    subscriber_sns_topic_arns = [aws_sns_topic.notify.arn]
  }

  depends_on = [aws_sns_topic_policy.notify]
}

# --------------------------------------------------- vulnerabilities ----

# Amazon Inspector examines the packages on the instance and reports the
# ones with a known vulnerability. See runbooks/01-security-updates.md.
resource "aws_inspector2_enabler" "ec2" {
  count = var.enable_inspector ? 1 : 0

  account_ids    = [local.account_id]
  resource_types = ["EC2"]
}

# A finding of high or critical severity goes to the low-urgency topic.
resource "aws_cloudwatch_event_rule" "inspector_findings" {
  name        = "${var.name}-inspector-findings"
  description = "High and critical Amazon Inspector findings"

  event_pattern = jsonencode({
    source        = ["aws.inspector2"]
    "detail-type" = ["Inspector2 Finding"]
    detail = {
      severity = ["HIGH", "CRITICAL"]
      status   = ["ACTIVE"]
    }
  })
}

resource "aws_cloudwatch_event_target" "inspector_findings" {
  rule = aws_cloudwatch_event_rule.inspector_findings.name
  arn  = aws_sns_topic.inspector.arn

  input_transformer {
    input_paths = {
      title    = "$.detail.title"
      severity = "$.detail.severity"
    }
    # The form of a CloudWatch alarm message, which the PagerDuty integration
    # reads.
    input_template = <<-JSON
      {
        "AlarmName": "${var.name}-vulnerability: <title>",
        "AlarmDescription": "Runbook: ${local.runbooks}/01-security-updates.md#a-vulnerability-alert | Amazon Inspector found a package with a <severity> vulnerability on the instance.",
        "NewStateValue": "ALARM",
        "NewStateReason": "<severity>: <title>",
        "Region": "${var.region}"
      }
    JSON
  }
}

# EventBridge needs its own permission on a topic, so these alerts have a
# topic of their own, with the same PagerDuty destination.
resource "aws_sns_topic" "inspector" {
  name = "${var.name}-vulnerabilities"
}

resource "aws_sns_topic_policy" "inspector" {
  arn = aws_sns_topic.inspector.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = aws_sns_topic.inspector.arn
      Condition = { ArnEquals = { "aws:SourceArn" = aws_cloudwatch_event_rule.inspector_findings.arn } }
    }]
  })
}

resource "aws_sns_topic_subscription" "inspector" {
  topic_arn              = aws_sns_topic.inspector.arn
  protocol               = "https"
  endpoint               = "https://events.pagerduty.com/integration/${pagerduty_service_integration.notify_cloudwatch.integration_key}/enqueue"
  endpoint_auto_confirms = true
  raw_message_delivery   = false
}
