# 03. Memory, Workers, Disk and CPU

These alarms are low urgency. The app is in operation. Look at them in work hours.

## Memory Is High, or a Worker Died

Alarms: `trip-prod-memory-high`, `trip-prod-worker-died`.

The instance has 4 GB. The app has a limit of 2.9 GB, which leaves approximately 1 GB for the operating system. With two large agencies in the slow steps at the same time, the app uses approximately 2 GB. If the app goes to its limit, Linux stops one of its processes, usually a worker. The app starts a new worker, and the user of that step sees an error and can try again.

1. Find how frequently it occurs. In the AWS console, go to **CloudWatch**, **Alarms**, and open the alarm. Look at the history.
2. One time in a month: no action is necessary.
3. More frequently:
   1. Look at the log for the sessions at that time ([how to search the log](07-census-or-eia-outage.md#search-the-log)). Search for `step=workers`.
   2. If many users worked at the same time, the instance is too small for the load. Change `instance_type` in `infra/terraform.tfvars` to `t4g.large` (8 GB), and run `tofu apply`. Then replace the instance:

      ```sh
      aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod --preferences MinHealthyPercentage=0
      ```

   3. If there were only one or two users, one of them has very large data. Find the session in the log and tell the developers.

## The Disk Is Full

Alarm: `trip-prod-disk-high`.

The disk has 30 GB. The Census cache has a limit of 1 GB, and the app log is rotated each day.

1. Get a shell on the instance ([06](06-shell-access.md)).
2. Find what uses the space:

   ```sh
   sudo du -xh --max-depth=2 / 2>/dev/null | sort -h | tail -15
   ```

3. Quick repair: replace the instance. A new instance has an empty disk.

   ```sh
   aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod --preferences MinHealthyPercentage=0
   ```

4. If the alarm comes back in less than one month, tell the developers what used the space.

## CPU Credits

Alarm: `trip-prod-cpu-credits-charged`.

A `t4g.medium` instance includes 20% of each of its 2 CPUs, as an average. It gets CPU credits when it does less work than that, and uses them when it does more. The instance is in "unlimited" mode: with no credits left, the app stays fast, and AWS charges for the CPU above the average. The charge is approximately $0.04 for each hour of one full CPU. The alarm tells you that there was a charge in each of the last 3 hours.

1. In the AWS console, go to **EC2**, **Instances**, select the instance, **Monitoring**. Look at "CPU utilization" for the last day.
2. A charge for a few hours after a deploy, or on a day with many users, is small. No action is necessary.
3. If the CPU use is high with no users, one process is in a loop.
   - Get a shell ([06](06-shell-access.md)) and run `top -b -n 1 | head -15`.
   - If one R process uses 100% for a long time, start the app again: `sudo systemctl restart trip.service`.
4. If the load is real and regular, a larger or a fixed-price type is cheaper. Change `instance_type` to `m8g.medium` or `t4g.large` in `infra/terraform.tfvars`, run `tofu apply`, and replace the instance ([08](08-upgrade-r-or-os.md#change-the-instance-size)).

## The Cost Alert

AWS sends an alert when the cost of the month is more than 80% of the budget, or when the forecast for the month is more than the budget. The usual cost is approximately $30 each month.

1. In the AWS console, go to **Billing and Cost Management**, **Cost Explorer**. Group by "Service" for this month.
2. Use this table:

| The cost is in | Usual cause | Action |
|---|---|---|
| EC2 - Compute, more than $30 | CPU above the average, or a second instance | See [CPU Credits](#cpu-credits). In **EC2**, **Instances**, make sure that only one instance is in operation. An image build that stopped can leave an instance with the name `trip-prod-image-build`: terminate it. |
| EC2 - Other | Many old images (snapshots), or data transfer | See [04](04-deploy-and-roll-back.md). The deploy workflow keeps 5 images. |
| CloudWatch | The app writes very many log lines | Look at the size of the log group `/trip/prod/app`. Tell the developers. |
| A service that this project does not use | A resource that a person made by hand, or a key that was exposed | Find the resource and remove it. If you do not know where it came from, change the passwords and keys of the account. |
