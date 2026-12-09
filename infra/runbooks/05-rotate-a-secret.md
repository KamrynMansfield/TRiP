# 05. Change a Secret

The secrets are in AWS Systems Manager Parameter Store, encrypted. They are not in the repository, in the image or in the OpenTofu state.

| Parameter | Value |
|---|---|
| `/trip/prod/census-api-key` | The Census API key. Get one at <https://api.census.gov/data/key_signup.html>. |
| `/trip/prod/eia-api-key` | The EIA API key. Get one at <https://www.eia.gov/opendata/register.php>. |
| `/trip/prod/carto-api-key` | Optional. The key for the base map. |
| `/trip/prod/tunnel-token` | The Cloudflare Tunnel token. OpenTofu sets it. Do not change it by hand. |

The value `unset` means "no key".

## Set or Replace an API Key

1. Put the new value in Parameter Store. The command asks for the value and does not show it or keep it in the shell history:

   ```sh
   read -rs -p "New value: " VALUE && echo
   aws ssm put-parameter --name /trip/prod/census-api-key --type SecureString --value "$VALUE" --overwrite
   unset VALUE
   ```

2. The instance reads the secrets when it starts. Tell it to read them again (no shell is necessary):

   ```sh
   aws ssm send-command --document-name AWS-RunShellScript \
     --targets Key=tag:Name,Values=trip-prod \
     --parameters 'commands=["systemctl restart trip-config.service trip.service"]'
   ```

   The app starts again in approximately 10 seconds. The sessions that are open end.

3. Open the app and do the Census step, to make sure that the key works.
4. Remove the old key at the service that gave it, if the service lets you.

## A Key Was Exposed

If a key was in a log, a screen recording or a commit:

1. Get a new key from the service.
2. Do the procedure above.
3. Remove the old key at the service.

## Replace the Tunnel Token

Use this if the token was exposed. The procedure makes a new tunnel. The app is out of operation for approximately 10 minutes.

Cloudflare does not delete a tunnel that is connected, so the instance must stop first.

1. In `infra/terraform.tfvars`, set `deploy_instance = false`. Run `tofu apply` in `infra/`. Wait until the instance is gone (approximately 2 minutes).
2. Make the new tunnel:

   ```sh
   tofu apply -replace=cloudflare_zero_trust_tunnel_cloudflared.trip
   ```

   If Cloudflare still refuses, wait 2 minutes and run the command again.

3. Set `deploy_instance = true`. Run `tofu apply`.
4. Wait 5 minutes. Open the app.

## The Cloudflare and PagerDuty API Tokens

These are not in AWS. You give them to OpenTofu as environment variables when you run it (`CLOUDFLARE_API_TOKEN`, `PAGERDUTY_TOKEN`). Keep them in your password manager.
