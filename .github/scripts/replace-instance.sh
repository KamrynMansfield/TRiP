#!/usr/bin/env bash
# Replaces the production instance and waits for the new one.
#
# Usage: replace-instance.sh <the image ID that the new instance must have>
# Environment: NAME (the name of the Auto Scaling group)
#
# The old instance stops, then the new one starts (MinHealthyPercentage=0).
# Two instances at the same time would divide the requests of one session.
set -euo pipefail

expected_image="$1"

refresh="$(aws autoscaling start-instance-refresh --auto-scaling-group-name "$NAME" \
  --preferences MinHealthyPercentage=0,InstanceWarmup=120 \
  --query InstanceRefreshId --output text)"

status=""
for _ in $(seq 1 80); do
  status="$(aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$NAME" \
    --instance-refresh-ids "$refresh" --query 'InstanceRefreshes[0].Status' --output text)"
  echo "Instance refresh: $status"
  case "$status" in
    Successful) break ;;
    Failed | Cancelled | RollbackFailed | RollbackSuccessful) exit 1 ;;
  esac
  sleep 15
done
if [ "$status" != "Successful" ]; then
  echo "The instance refresh did not finish in 20 minutes."
  exit 1
fi

instance="$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$NAME" \
  --query 'AutoScalingGroups[0].Instances[0].InstanceId' --output text)"
image="$(aws ec2 describe-instances --instance-ids "$instance" \
  --query 'Reservations[0].Instances[0].ImageId' --output text)"
echo "Instance $instance runs image $image"
if [ "$image" != "$expected_image" ]; then
  echo "The new instance does not run $expected_image."
  exit 1
fi
