output "url" {
  value = "https://${var.hostname}"
}

output "deploy_role_arn" {
  description = "Put this in the GitHub repository variable AWS_DEPLOY_ROLE_ARN."
  value       = aws_iam_role.deploy.arn
}

output "image_build_subnet_id" {
  description = "Put this in the GitHub repository variable TRIP_BUILD_SUBNET_ID."
  value       = aws_subnet.public[0].id
}

output "image_build_security_group_id" {
  description = "Put this in the GitHub repository variable TRIP_BUILD_SECURITY_GROUP_ID."
  value       = aws_security_group.instance.id
}

output "image_build_instance_profile" {
  value = aws_iam_instance_profile.image_build.name
}

output "autoscaling_group" {
  value = aws_autoscaling_group.trip.name
}

output "ami_parameter" {
  value = aws_ssm_parameter.ami_id.name
}

output "app_log_group" {
  value = aws_cloudwatch_log_group.app.name
}

output "pagerduty_services" {
  value = {
    page   = pagerduty_service.page.html_url
    notify = pagerduty_service.notify.html_url
  }
}
