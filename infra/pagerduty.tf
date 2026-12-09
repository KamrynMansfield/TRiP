# PagerDuty: where the alarms go.
#
# Two PagerDuty services, both on your escalation policy:
#   - "TRiP"               high urgency. It pages the person on call.
#   - "TRiP (low urgency)" low urgency. It makes an incident with no page.
#
# AWS sends an alarm to an SNS topic, and PagerDuty subscribes to the topic.

data "pagerduty_escalation_policy" "trip" {
  name = var.pagerduty_escalation_policy
}

data "pagerduty_vendor" "cloudwatch" {
  name = "Amazon CloudWatch"
}

resource "pagerduty_service" "page" {
  name                    = "TRiP"
  description             = "The TRiP ridership forecasting app. Runbooks: https://github.com/${var.github_repository}/tree/main/infra/runbooks"
  escalation_policy       = data.pagerduty_escalation_policy.trip.id
  auto_resolve_timeout    = "null"
  acknowledgement_timeout = 1800

  incident_urgency_rule {
    type    = "constant"
    urgency = "high"
  }
}

resource "pagerduty_service" "notify" {
  name                    = "TRiP (low urgency)"
  description             = "Problems of the TRiP app that can wait for work hours. Runbooks: https://github.com/${var.github_repository}/tree/main/infra/runbooks"
  escalation_policy       = data.pagerduty_escalation_policy.trip.id
  auto_resolve_timeout    = "null"
  acknowledgement_timeout = "null"

  incident_urgency_rule {
    type    = "constant"
    urgency = "low"
  }
}

resource "pagerduty_service_integration" "page_cloudwatch" {
  name    = "Amazon CloudWatch"
  service = pagerduty_service.page.id
  vendor  = data.pagerduty_vendor.cloudwatch.id
}

resource "pagerduty_service_integration" "notify_cloudwatch" {
  name    = "Amazon CloudWatch"
  service = pagerduty_service.notify.id
  vendor  = data.pagerduty_vendor.cloudwatch.id
}

resource "aws_sns_topic" "page" {
  name = "${var.name}-page"
}

resource "aws_sns_topic" "notify" {
  name = "${var.name}-notify"
}

resource "aws_sns_topic_subscription" "page" {
  topic_arn              = aws_sns_topic.page.arn
  protocol               = "https"
  endpoint               = "https://events.pagerduty.com/integration/${pagerduty_service_integration.page_cloudwatch.integration_key}/enqueue"
  endpoint_auto_confirms = true
}

resource "aws_sns_topic_subscription" "notify" {
  topic_arn              = aws_sns_topic.notify.arn
  protocol               = "https"
  endpoint               = "https://events.pagerduty.com/integration/${pagerduty_service_integration.notify_cloudwatch.integration_key}/enqueue"
  endpoint_auto_confirms = true
}

# AWS Budgets also sends to the low-urgency topic.
data "aws_iam_policy_document" "notify_topic" {
  statement {
    sid       = "AccountAlarms"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.notify.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }

  statement {
    sid       = "Budgets"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.notify.arn]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "notify" {
  arn    = aws_sns_topic.notify.arn
  policy = data.aws_iam_policy_document.notify_topic.json
}
