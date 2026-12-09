# 07. Census or EIA Outage, and Errors in the App

The alarm `trip-prod-app-errors` tells you that the app logged 5 or more errors in 15 minutes. Or a user reports that a step fails.

The app is in operation. The usual cause is that a server the app gets data from has a problem: the Census API, the Census TIGER download server, or the EIA API.

## 1. Look at the Outside Servers

In GitHub, go to **Actions**, **monitor.yaml**. Open the newest run.

- The job `dependencies` is red: an outside server has a problem. Go to step 3.
- The job is green: go to step 2.

## 2. Search the Log

1. In the AWS console, go to **CloudWatch**, **Logs Insights**.
2. Select the log group `/trip/prod/app`.
3. Run this query for the last hour:

   ```
   fields @timestamp, @message
   | filter @message like "[TRiP] ERROR"
   | sort @timestamp desc
   | limit 50
   ```

Each line has this form:

```
[TRiP] ERROR step=<step> session=<id> <name>=<value>: <cause>
```

| `step` | Meaning | Usual cause |
|---|---|---|
| `tracts`, `tract_overlap` | The download of tract boundaries failed. | TIGER server outage |
| `acs`, `acs_prepare`, `census` | The Census data request failed. | Census API outage, or a bad Census key |
| `census_key` | A user typed a key that is not valid. | The user. No action. |
| `gas_prices` | The EIA request failed. | EIA outage, or a bad EIA key |
| `gtfs_upload` | A GTFS file could not be read. | The file of the user. No action, unless it is frequent. |
| `workers` | A worker process died. | Memory. See [03](03-memory-and-workers.md). |
| Other | An error in the app. | Tell the developers. Give them the lines. |

To see all the lines of one session, replace the filter with `filter @message like "session=<id>"`.

## 3. During an Outage

You cannot repair an outage of the Census Bureau or the EIA.

- **Census or TIGER:** the Census step fails for agencies whose data is not in the cache. The error dialog tells the user the cause. Agencies whose data is in the cache are not affected.
- **EIA:** the app continues. The model does not use gas price, and the app tells the user.

1. Resolve the PagerDuty incident with a note: "outside outage".
2. Look again after a few hours. The alarm does not send a second alert while the outage continues.

Status pages: <https://www.census.gov/data/developers/updates.html>, <https://www.eia.gov/opendata/>.

## 4. If the Key Is the Cause

The log shows `key` errors for all users, and the outside servers are in operation.

1. Do a test with the key on your computer.
2. Replace the key ([05](05-rotate-a-secret.md)).
