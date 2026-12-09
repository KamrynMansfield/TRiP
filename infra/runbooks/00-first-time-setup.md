# 00. First-Time Setup

Use this procedure to build production for the first time. It also builds production again from zero in a new AWS account.

Time: approximately 1 hour, of which 20 minutes is the first image build.

## Before You Start

You must have:

- The AWS account for production, and a login that can administer it.
- OpenTofu 1.10 or later, the AWS CLI and the Session Manager plugin on your computer.
- A Cloudflare API token for the account that owns the domain, with these permissions: *Account: Cloudflare Tunnel: Edit*, *Zone: DNS: Edit*, *Zone: Zone: Read*.
- A PagerDuty API key that can create services, and the name of the escalation policy to use.
- Admin access to the GitHub repository.
- The Census API key and the EIA API key.

## 1. Make an AWS Profile

1. Add this to `~/.aws/config`. Replace the account ID and the source profile with your values.

   ```ini
   [profile trip-prod]
   role_arn = arn:aws:iam::<production account ID>:role/OrganizationAccountAccessRole
   source_profile = <your login for the organization account>
   region = us-west-2
   ```

2. Make sure that the profile works:

   ```sh
   export AWS_PROFILE=trip-prod AWS_REGION=us-west-2
   aws sts get-caller-identity
   ```

   The `Account` in the answer must be the production account.

## 2. Make the State Bucket

OpenTofu keeps a record (the "state") of the resources that it made. This step makes the S3 bucket for it.

```sh
cd infra/bootstrap
tofu init
tofu apply -var expected_account_id=<production account ID>
```

Write down the `state_bucket` output.

## 3. Set the Variables

```sh
cd ..    # infra/
cp terraform.tfvars.example terraform.tfvars
```

Put your values in `terraform.tfvars`. Keep `deploy_instance = false` for now.

## 4. Create the Resources

```sh
export CLOUDFLARE_API_TOKEN=<token>
export PAGERDUTY_TOKEN=<key>
tofu init -backend-config="bucket=<state_bucket>" -backend-config="region=us-west-2"
tofu plan
```

Read the plan. It must only add resources. Then:

```sh
tofu apply
```

There is no instance at this time. The Auto Scaling group is empty until step 8.

## 5. Put In the API Keys

Do the procedure of [05. Change a secret](05-rotate-a-secret.md) for `census-api-key` and `eia-api-key`. `carto-api-key` is optional.

## 6. Connect the GitHub Repository

In the GitHub repository, go to **Settings**, **Secrets and variables**, **Actions**, **Variables**. Add these repository variables from the outputs of `tofu apply` (`tofu output` shows them again):

| Variable | Output |
|---|---|
| `AWS_DEPLOY_ROLE_ARN` | `deploy_role_arn` |
| `TRIP_BUILD_SUBNET_ID` | `image_build_subnet_id` |
| `TRIP_BUILD_SECURITY_GROUP_ID` | `image_build_security_group_id` |
| `PRODUCTION_URL` | `url` |

## 7. Build the First Image

1. In GitHub, go to **Actions**, **deploy.yaml**, **Run workflow**. Leave the image ID empty.
2. Wait until the run is complete (approximately 20 minutes). The step "Replace the instance" says that there is nothing to replace. This is correct.

## 8. Start the Instance

1. In `terraform.tfvars`, set `deploy_instance = true`.
2. Run `tofu apply`.
3. Wait 5 minutes.

## 9. Make Sure That Production Works

1. Open the URL of the app in a browser.
2. Do the complete workflow one time: screening, ridership upload, GTFS upload, Census data, model, forecast, plots, CSV export and Excel export.
3. Stay on one screen for 3 minutes with no clicks. Then click. The app must not show "Disconnected from the server".
4. In the AWS console, go to **CloudWatch**, **Alarms**. After 10 minutes, `trip-prod-app-down` and `trip-prod-tunnel-down` must be in the state `OK`.

## 10. Test the Alerts

Do this test one time, at a time when a short stop of the app is acceptable.

1. Get a shell on the instance ([06](06-shell-access.md)).
2. Stop the app and the watchdog:

   ```sh
   sudo systemctl stop trip-watchdog.timer trip.service
   ```

3. Wait 12 minutes. PagerDuty must page you with `trip-prod-app-down`.
4. Start them again:

   ```sh
   sudo systemctl start trip.service trip-watchdog.timer
   ```

5. The incident in PagerDuty must resolve in a few minutes.

## Cloudflare Settings to Check

- **SSL/TLS mode:** any mode is acceptable. The tunnel encrypts the traffic between Cloudflare and the instance.
- **WebSockets:** must be on (Network settings of the zone). It is on by default.
- **Upload size:** the app accepts files of up to 100 MB, which is the limit of the Free and Pro plans.
