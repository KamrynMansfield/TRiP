# 09. Remove Production

Use this procedure to stop the service and remove all its resources, so that there is no more cost.

**This procedure is permanent.** The API keys in Parameter Store and the logs are deleted. Make sure that you have the API keys in a different place if you want to keep them.

## 1. Stop the Deploys

In the GitHub repository, go to **Settings**, **Secrets and variables**, **Actions**, **Variables**. Delete `AWS_DEPLOY_ROLE_ARN`. The deploy workflow does nothing without it.

## 2. Remove the Instance

1. In `infra/terraform.tfvars`, set `deploy_instance = false`.
2. Run `tofu apply` in `infra/`.

## 3. Remove the Images

OpenTofu did not make the images, so it does not remove them.

```sh
aws ec2 describe-images --owners self --filters Name=tag:Project,Values=trip-prod \
  --query 'Images[].[ImageId,BlockDeviceMappings[0].Ebs.SnapshotId]' --output text |
  while read -r image snapshot; do
    aws ec2 deregister-image --image-id "$image"
    aws ec2 delete-snapshot --snapshot-id "$snapshot"
  done
```

## 4. Remove All Other Resources

```sh
export CLOUDFLARE_API_TOKEN=<token>
export PAGERDUTY_TOKEN=<key>
cd infra
tofu plan -destroy    # read it
tofu destroy
```

This removes the network, the tunnel, the DNS record, the parameters, the alarms, the log groups and the two PagerDuty services.

## 5. Remove the State Bucket

The bucket keeps old versions of the state, so empty it first in the AWS console: **S3**, select the bucket `trip-tofu-state-...`, **Empty**. Then:

```sh
cd bootstrap
tofu destroy -var expected_account_id=<production account ID>
```

## 6. Make Sure That Nothing Is Left

One day later, look at **Billing and Cost Management**, **Cost Explorer**, with the daily view. The cost of the day must be near zero.
