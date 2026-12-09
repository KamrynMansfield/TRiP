# 01. Security Updates

## What Is Automatic

You do not usually do anything.

| What | How | When |
|---|---|---|
| Operating system packages (Ubuntu), `cloudflared` | `unattended-upgrades` on the instance installs the security updates. | Each night |
| A restart for a kernel update | The instance restarts. The app is out of operation for approximately 2 minutes. | 10:00 UTC, only when necessary |
| Everything in the image: Ubuntu, R packages, AWS agents | The deploy workflow builds a new image and replaces the instance. | Each Sunday, 10:00 UTC, and at each merge to `main` |
| Known vulnerabilities | Amazon Inspector examines the instance and sends high and critical findings to PagerDuty (low urgency). | Continuous |

R packages do not have security updates of their own. A new image gets the newest version of each R package from the package server.

## A Vulnerability Alert

PagerDuty shows an incident with the name `trip-prod-vulnerability: ...`.

1. In the AWS console, go to **Amazon Inspector**, **Findings**, **By instance**. Open the finding.
2. Read "Remediation". It gives the package and the version that has the correction.
3. If the correction is available, build a new image now: do the procedure [An Urgent Update](#an-urgent-update).
4. If no correction is available at this time:
   - Read the finding to see if the app uses the vulnerable part. The instance has no open inbound port, which makes many network vulnerabilities not applicable.
   - Resolve the PagerDuty incident with a note. Inspector sends a new alert when the status changes.
5. After the new instance is in operation, the finding closes automatically in approximately 1 hour.

## An Urgent Update

Use this procedure when you cannot wait for Sunday.

1. In GitHub, go to **Actions**, **deploy.yaml**, **Run workflow**. Leave the image ID empty.
2. Wait until the run is complete (approximately 20 minutes). The app is out of operation for approximately 3 minutes near the end.
3. Open the app in a browser to make sure that it works.

## Make Sure That the Automatic Updates Work

Do this check one time each month.

1. In the AWS console, go to **CloudWatch**, **Log groups**, `/trip/prod/os-updates`. The newest log stream must have entries from the last 2 days.
2. In GitHub, go to **Actions**, **deploy.yaml**. The run of last Sunday must be green.
3. In the AWS console, go to **EC2**, **AMIs**. The newest image with the name `trip-prod-...` must be less than 8 days old.

If the Sunday run failed, open the run and read the step that failed. Then see [04. Deploy and roll back](04-deploy-and-roll-back.md#the-deploy-workflow-fails).

## Updates That Are Not Automatic

| What | Where it is set | Runbook |
|---|---|---|
| The R version | `packer/trip.pkr.hcl` and `Dockerfile` | [08](08-upgrade-r-or-os.md) |
| The Ubuntu release (for example 26.04 to 28.04) | `packer/trip.pkr.hcl` and `Dockerfile` | [08](08-upgrade-r-or-os.md) |
| The OpenTofu providers | `infra/.terraform.lock.hcl` | Run `tofu init -upgrade`, then `tofu plan`, two times each year. |
| The versions of the GitHub Actions | `.github/workflows/*.yaml` | Change the commit IDs two times each year. |

Ubuntu 26.04 LTS gets security updates until 2031.
