#!/usr/bin/env bash
# Waits until the production instance reports a healthy app. Only reports
# that are newer than the start of this script count, so a report from the
# instance before it cannot give a false result.
#
# Environment: NAME (the name of the Auto Scaling group)
set -euo pipefail

start="$(date -u +%FT%TZ)"
for _ in $(seq 1 40); do
  healthy="$(aws cloudwatch get-metric-statistics --namespace TRiP --metric-name AppHealthy \
    --dimensions "Name=AutoScalingGroupName,Value=$NAME" \
    --start-time "$start" --end-time "$(date -u -d '+1 minute' +%FT%TZ)" \
    --period 60 --statistics Minimum \
    --query 'sort_by(Datapoints,&Timestamp)[-1].Minimum' --output text)"
  echo "AppHealthy: $healthy"
  if [ "$healthy" = "1.0" ]; then exit 0; fi
  sleep 15
done
echo "The app did not report healthy in 10 minutes. See infra/runbooks/04-deploy-and-roll-back.md."
exit 1
