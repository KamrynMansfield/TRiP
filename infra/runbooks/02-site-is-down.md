# 02. The Site Is Down

PagerDuty paged you with `trip-prod-app-down` or `trip-prod-tunnel-down`, or a user reports that the site does not open.

The instance starts a failed service again after 3 minutes. If the app does not recover in 10 minutes, the Auto Scaling group replaces the instance. A page means that 10 minutes passed with no recovery. **If the app is the cause, a new instance is usually in operation 5 to 10 minutes after the page, with no action.**

A tunnel that does not connect does not cause a new instance, because the usual cause is on the side of Cloudflare.

## 1. Find What Is Down

1. Open the app URL in a browser.
2. Use this table:

| What you see | Meaning | Go to |
|---|---|---|
| The app opens | The problem is over, or it is only the report from the instance. | Step 2 |
| A Cloudflare error page, code 1033 or 530 | The tunnel is not connected. | Step 2 |
| A Cloudflare error page, code 502 or 504 | The tunnel is connected but the app does not answer. | Step 2 |
| Any Cloudflare error page, and <https://www.cloudflarestatus.com> shows an incident for tunnels or for the network | Cloudflare has a problem. | Wait. There is nothing to repair in AWS. The instance connects again when Cloudflare is in operation. Write a note in the PagerDuty incident. |
| The browser cannot find the host | A DNS problem. | [The DNS record is gone](#the-dns-record-is-gone) |

## 2. Look at the Instance

```sh
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names trip-prod \
  --query 'AutoScalingGroups[0].Instances[].[InstanceId,LifecycleState,HealthStatus]' --output table
```

| Result | Meaning | Action |
|---|---|---|
| No instance, or `Pending` | A new instance is starting. | Wait 5 minutes. Then do step 1 again. |
| `InService`, `Healthy` | The instance is in operation, but the app or the tunnel is not. | Step 3 |
| `Terminating` | The group is replacing the instance. | Wait 5 minutes. Then do step 1 again. |

## 3. Look at the Services

1. Get a shell on the instance ([06](06-shell-access.md)).
2. Run:

   ```sh
   systemctl status trip.service cloudflared.service trip-config.service --no-pager
   ```

| Result | Action |
|---|---|
| `trip-config.service` failed | The instance could not read its secrets. Run `sudo journalctl -u trip-config.service -n 30`. Make sure that the parameters exist ([05](05-rotate-a-secret.md)). Then run `sudo systemctl restart trip-config.service trip.service cloudflared.service`. |
| `trip.service` starts again and again | Read the app log: `sudo tail -50 /var/log/trip/app.log`. If the newest deploy caused this, roll back ([04](04-deploy-and-roll-back.md#roll-back)). |
| `cloudflared.service` is not connected | Run `sudo journalctl -u cloudflared.service -n 30`. If it says that the token is not valid, see [The tunnel token is not valid](#the-tunnel-token-is-not-valid). |
| All services are `active (running)` | Run `curl -s http://127.0.0.1:10000/healthz`. If the answer is `ok`, the instance is good: look at Cloudflare (step 1). |

## 4. If You Cannot Find the Cause: Replace the Instance

A new instance from the image is the quickest repair for most problems. The app is out of operation for approximately 3 minutes.

```sh
aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod --preferences MinHealthyPercentage=0
```

Wait 5 minutes. Then do step 1 again.

If the new instance has the same problem, the image is bad. Roll back to the image before it ([04](04-deploy-and-roll-back.md#roll-back)).

## The Instance Is Replaced Again and Again

The alarm `trip-prod-instance-replaced-again` tells you that the group replaced the instance 2 or more times in one hour. The watchdog reports "unhealthy" when the app does not recover in 10 minutes.

1. Roll back to the image before the newest one ([04](04-deploy-and-roll-back.md#roll-back)).
2. If the rollback does not help, the cause is not the image. Look at the secrets (step 3) and at Cloudflare (step 1).

## The Tunnel Token Is Not Valid

OpenTofu makes the tunnel and writes its token to Parameter Store.

```sh
cd infra
tofu apply    # writes the current token again
aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod --preferences MinHealthyPercentage=0
```

## The DNS Record Is Gone

```sh
cd infra
tofu plan
```

If the plan shows that it will create `cloudflare_dns_record.trip`, run `tofu apply`.

## After the Incident

1. Resolve the incident in PagerDuty, if it did not resolve automatically.
2. Write in the incident what the cause was and what you did.
