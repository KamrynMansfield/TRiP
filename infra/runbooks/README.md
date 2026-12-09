# Runbooks for TRiP Production

Each runbook is a procedure for one situation. The alarms in PagerDuty give the link to the applicable runbook.

| # | Runbook | Use it when |
|---|---|---|
| 00 | [First-time setup](00-first-time-setup.md) | You build production for the first time, or again from zero. |
| 01 | [Security updates](01-security-updates.md) | You want to know what is automatic, or there is an urgent vulnerability. |
| 02 | [The site is down](02-site-is-down.md) | PagerDuty pages you: `app-down` or `tunnel-down`. |
| 03 | [Memory, workers, disk and CPU](03-memory-and-workers.md) | A low-urgency alarm: `memory-high`, `worker-died`, `disk-high`, `cpu-credits-charged`, or the cost alert. |
| 04 | [Deploy and roll back](04-deploy-and-roll-back.md) | You release a change, or a release is bad. |
| 05 | [Change a secret](05-rotate-a-secret.md) | You set or replace an API key. |
| 06 | [Get a shell on the instance](06-shell-access.md) | A different runbook tells you to look at the instance. |
| 07 | [Census or EIA outage](07-census-or-eia-outage.md) | The alarm `app-errors`, or users report that a step fails. |
| 08 | [Upgrade R or the operating system](08-upgrade-r-or-os.md) | A new R version or Ubuntu release. |
| 09 | [Remove production](09-remove-production.md) | You stop the service and want no more cost. |

## How Production Is Built

```
visitor -> Cloudflare (DNS, TLS, WAF) == tunnel ==> EC2 instance (t4g.medium, us-west-2)
                                                      cloudflared      outbound connection to Cloudflare
                                                      trip.service     the app, on 127.0.0.1:10000
                                                      trip-watchdog    health metrics and self-repair
                                                      CloudWatch agent logs, memory, disk
                                                      SSM agent        your shell (there is no SSH)
alarms -> SNS -> PagerDuty
GitHub Actions -> Packer image -> Parameter Store -> Auto Scaling group replaces the instance
```

- The instance has no open inbound port. Visitors come through the Cloudflare Tunnel.
- The instance starts from an image that has the app in it. Nothing is installed at boot.
- The instance is in an Auto Scaling group of one. The group starts a new instance if the instance fails.
- All AWS, Cloudflare and PagerDuty resources are in `infra/` (OpenTofu). The image is in `packer/`.

## What Repairs Itself

| Failure | Automatic repair | Time |
|---|---|---|
| A worker process dies | The app starts a new worker. | Immediate |
| The app stops | systemd starts it again. | 5 seconds |
| The app does not answer `/healthz` | The watchdog starts the app again. | 3 minutes |
| The tunnel is not connected | The watchdog starts `cloudflared` again, and then again each 10 minutes. | 3 minutes |
| The app does not recover, or the instance fails | The Auto Scaling group replaces the instance. | 10 to 15 minutes |
| A deploy gives an instance with an app that is not healthy | The deploy workflow puts the image before it back in operation. | 15 minutes |
| Security updates of the operating system | Installed each night. Restart at 10:00 UTC if necessary. | 1 day |
| An old image | A new image is built and deployed each Sunday. | 1 week |

PagerDuty pages you when the app or the tunnel is down for 10 minutes. A deploy or a restart for updates stops the app for approximately 3 minutes, and does not page.

## What Does Not Repair Itself

- **An outage of Cloudflare.** The instance stays in operation and waits. See [02](02-site-is-down.md).
- **An outage of the Census Bureau or the EIA.** See [07](07-census-or-eia-outage.md).
- **A bad secret.** See [05](05-rotate-a-secret.md).
- **Heavy use by one visitor.** The app has no login and no limit on requests. If this becomes a problem, add a rate limiting rule in Cloudflare.

## Words

- **Image (AMI):** a copy of a disk that an instance starts from.
- **Instance:** the virtual computer that runs the app.
- **Auto Scaling group:** the AWS feature that keeps one instance in operation.
- **Parameter Store:** the part of AWS Systems Manager that keeps the secrets.
- **Tunnel:** the connection from the instance to Cloudflare that brings the visitors.

## Commands in These Runbooks

The commands use this setup. Do it one time in each terminal:

```sh
export AWS_PROFILE=trip-prod   # your login for the production account
export AWS_REGION=us-west-2
```

[First-time setup](00-first-time-setup.md) shows how to make the `trip-prod` profile.
