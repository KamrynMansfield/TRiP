# 03. Memory, Workers, Disk and CPU

These alarms are low urgency. The app is in operation. Look at them in work hours.

## Memory Is High, or a Worker Died

Alarms: `trip-prod-memory-high`, `trip-prod-worker-died`.

The instance has 4 GB. The app has a limit of 3.3 GB. With two large agencies in the slow steps at the same time, the app uses approximately 2 GB. If the app goes to its limit, Linux stops one of its processes, usually a worker. The app starts a new worker, and the user of that step sees an error and can try again.

1. Find how frequently it occurs. In the AWS console, go to **CloudWatch**, **Alarms**, and open the alarm. Look at the history.
2. One time in a month: no action is necessary.
3. More frequently:
   1. Look at the log for the sessions at that time ([how to search the log](07-census-or-eia-outage.md#search-the-log)). Search for `step=workers`.
   2. If many users worked at the same time, the instance is too small for the load. Change `instance_type` in `infra/terraform.tfvars` to `t4g.large` (8 GB), and run `tofu apply`. Then replace the instance:

      ```sh
      aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod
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
   aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod
   ```

4. If the alarm comes back in less than one month, tell the developers what used the space.

## CPU Credits

Alarm: `trip-prod-cpu-credits-low`.

A `t4g` instance gets CPU credits when it does little work, and uses them when it does much work. With no credits left, the instance has only 20% of each CPU, and the app is slow. The cost does not increase.

1. In the AWS console, go to **EC2**, **Instances**, select the instance, **Monitoring**. Look at "CPU utilization" for the last day.
2. If the CPU use was high for hours, many users worked, or one process is in a loop.
   - Get a shell ([06](06-shell-access.md)) and run `top -b -n 1 | head -15`.
   - If one R process uses 100% for a long time with no users, start the app again: `sudo systemctl restart trip.service`.
3. If the load is real and regular, change `instance_type` to `m8g.medium` or `t4g.large` in `infra/terraform.tfvars`, run `tofu apply`, and replace the instance.
