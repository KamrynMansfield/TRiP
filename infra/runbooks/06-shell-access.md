# 06. Get a Shell on the Instance

The instance has no SSH and no open port. You get a shell through AWS Systems Manager Session Manager. AWS records who started each session.

## One-Time Setup

1. Install the AWS CLI and the Session Manager plugin:
   <https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html>
2. Make the `trip-prod` profile ([00, step 1](00-first-time-setup.md#1-make-an-aws-profile)).

## Start a Session

```sh
export AWS_PROFILE=trip-prod AWS_REGION=us-west-2
ID=$(aws ec2 describe-instances --filters Name=tag:Name,Values=trip-prod Name=instance-state-name,Values=running \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
aws ssm start-session --target "$ID"
```

You can also use the AWS console: **EC2**, **Instances**, select the instance, **Connect**, **Session Manager**.

Type `exit` to end the session.

## Useful Commands on the Instance

| To see | Command |
|---|---|
| The state of the services | `systemctl status trip.service cloudflared.service --no-pager` |
| The app log | `sudo tail -100 /var/log/trip/app.log` |
| The errors of the app | `sudo grep '\[TRiP\] ERROR' /var/log/trip/app.log \| tail -20` |
| What the watchdog did | `sudo journalctl -u trip-watchdog.service --since "1 hour ago" \| grep watchdog:` |
| The tunnel log | `sudo journalctl -u cloudflared.service -n 50` |
| Memory | `free -m` |
| The commit of the image | `cat /etc/trip/git-sha` |
| The outside servers | `sudo -u trip Rscript -e 'TRiP::check_dependencies()'` |
| The updates that were installed | `sudo tail -50 /var/log/unattended-upgrades/unattended-upgrades.log` |

## Rules

- Do not repair the instance by hand and leave it. The next deploy or replacement removes your change. Put the change in `packer/` or `infra/`.
- Do not print the secrets. `/run/trip/app.env` holds the API keys.
- If the instance is in a bad state, replace it: `aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod --preferences MinHealthyPercentage=0`.
