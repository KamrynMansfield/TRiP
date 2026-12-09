#!/usr/bin/env bash
# Installs everything that the production image needs. Packer runs this
# script as root on the build instance (see trip.pkr.hcl).
#
# Inputs, in /tmp/trip-build:
#   source.tar  the repository at the commit of the image
#   files/      the files of packer/files
#
# Environment:
#   R_VERSION     the R version to install
#   GIT_SHA       the commit of the image
#   SKIP_SYSTEMD  set to 1 to skip the steps that need systemd. A test of this
#                 script in a container uses it.
set -euo pipefail

BUILD=/tmp/trip-build
FILES="$BUILD/files"
: "${R_VERSION:?R_VERSION is not set}"
: "${GIT_SHA:=unknown}"
: "${SKIP_SYSTEMD:=0}"
ARCH="$(dpkg --print-architecture)" # arm64 in production

export DEBIAN_FRONTEND=noninteractive

echo "== 1. Operating system updates"
# Wait for the first-boot setup of the instance, which also uses apt.
if command -v cloud-init >/dev/null; then cloud-init status --wait || true; fi
apt-get update
apt-get -y -o Dpkg::Options::=--force-confold full-upgrade
apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg jq unzip logrotate unattended-upgrades

echo "== 2. AWS CLI and CloudWatch agent"
AWS_ARCH="aarch64"; [ "$ARCH" = "amd64" ] && AWS_ARCH="x86_64"
curl -fsSL --proto '=https' --tlsv1.2 "https://awscli.amazonaws.com/awscli-exe-linux-${AWS_ARCH}.zip" -o /tmp/awscli.zip
unzip -q /tmp/awscli.zip -d /tmp/awscli
/tmp/awscli/aws/install --update
rm -rf /tmp/awscli /tmp/awscli.zip
curl -fsSL --proto '=https' --tlsv1.2 "https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/${ARCH}/latest/amazon-cloudwatch-agent.deb" \
  -o /tmp/cloudwatch-agent.deb
dpkg -i /tmp/cloudwatch-agent.deb
rm /tmp/cloudwatch-agent.deb

echo "== 3. cloudflared (the Cloudflare Tunnel program)"
install -d -m 0755 /usr/share/keyrings
curl -fsSL --proto '=https' --tlsv1.2 https://pkg.cloudflare.com/cloudflare-main.gpg -o /usr/share/keyrings/cloudflare-main.gpg
echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
  > /etc/apt/sources.list.d/cloudflared.list
apt-get update
apt-get install -y cloudflared

echo "== 4. R ${R_VERSION}"
# The key is valid for this package source only.
curl -fsSL --proto '=https' --tlsv1.2 "https://rig.r-pkg.org/deb/rig.gpg" -o /usr/share/keyrings/rig.gpg
echo "deb [signed-by=/usr/share/keyrings/rig.gpg] https://rig.r-pkg.org/deb rig main" > /etc/apt/sources.list.d/rig.list
apt-get update
apt-get install -y r-rig
rig add "$R_VERSION"
rig default "$R_VERSION"
Rscript -e 'cat("R", as.character(getRversion()), "\n")'

echo "== 5. R packages and the app"
tar -xf "$BUILD/source.tar" -C "$BUILD/src"
cd "$BUILD/src"
# Install into the library of R itself, which all users can read. The
# default for root is a library in the home directory of root, which the
# trip user cannot read.
R_LIBRARY="$(Rscript --vanilla -e 'cat(.Library)')"
export R_LIBS_USER="$R_LIBRARY"
# The same script that the Dockerfile uses: the Imports of DESCRIPTION.
Rscript docker/install-deps.R
R CMD INSTALL --no-docs --no-multiarch --library="$R_LIBRARY" .
unset R_LIBS_USER
cd /

echo "== 6. Users and directories"
id trip >/dev/null 2>&1 || useradd --system --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin trip
id cloudflared >/dev/null 2>&1 || useradd --system --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin cloudflared
install -d -m 0750 -o trip -g adm /var/log/trip
install -d -m 0755 /etc/trip
echo "$GIT_SHA" > /etc/trip/git-sha

echo "== 7. Services"
install -m 0755 "$FILES/trip-load-config" /usr/local/sbin/trip-load-config
install -m 0755 "$FILES/trip-watchdog" /usr/local/sbin/trip-watchdog
install -m 0644 "$FILES/trip-config.service" /etc/systemd/system/trip-config.service
install -m 0644 "$FILES/trip.service" /etc/systemd/system/trip.service
install -m 0644 "$FILES/cloudflared.service" /etc/systemd/system/cloudflared.service
install -m 0644 "$FILES/trip-watchdog.service" /etc/systemd/system/trip-watchdog.service
install -m 0644 "$FILES/trip-watchdog.timer" /etc/systemd/system/trip-watchdog.timer
install -m 0644 "$FILES/logrotate-trip" /etc/logrotate.d/trip
install -m 0644 "$FILES/cloudwatch-agent.json" /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
install -m 0644 "$FILES/50unattended-upgrades-trip" /etc/apt/apt.conf.d/52unattended-upgrades-trip
install -m 0644 "$FILES/20auto-upgrades" /etc/apt/apt.conf.d/20auto-upgrades

echo "== 8. Test: the trip user can load the app, and the app answers the health check"
runuser -u trip -- Rscript -e 'library(TRiP); cat("TRiP", as.character(packageVersion("TRiP")), "\n")'
runuser -u trip -- env TRIP_WORKERS=1 TRIP_CACHE_DIR=/tmp/trip-smoke-cache \
  Rscript -e "shiny::runApp(TRiP::run_app(), host = '127.0.0.1', port = 10000)" \
  > /tmp/trip-smoke.log 2>&1 &
SMOKE_PID=$!
ok=0
for _ in $(seq 1 60); do
  if [ "$(curl -fsS --max-time 5 http://127.0.0.1:10000/healthz 2>/dev/null)" = "ok" ] &&
    curl -fsS --max-time 20 -o /dev/null http://127.0.0.1:10000/ 2>/dev/null; then
    ok=1
    break
  fi
  kill -0 "$SMOKE_PID" 2>/dev/null || break # the app stopped
  sleep 2
done
kill "$SMOKE_PID" 2>/dev/null || true
wait "$SMOKE_PID" 2>/dev/null || true
pkill -u trip 2>/dev/null || true
cat /tmp/trip-smoke.log
rm -rf /tmp/trip-smoke-cache /tmp/trip-smoke.log
if [ "$ok" != "1" ]; then
  echo "The app did not answer /healthz, or its page did not load. The image is not usable." >&2
  exit 1
fi
echo "The app answered /healthz and its page loaded."

if [ "$SKIP_SYSTEMD" != "1" ]; then
  echo "== 9. Enable the services"
  systemctl daemon-reload
  systemctl enable trip-config.service trip.service cloudflared.service trip-watchdog.timer
  systemctl enable amazon-cloudwatch-agent.service
  systemctl enable unattended-upgrades.service
  # The Ubuntu image has the Systems Manager agent as a snap package.
  snap list amazon-ssm-agent >/dev/null 2>&1 || snap install amazon-ssm-agent --classic
fi

echo "== 10. Clean"
apt-get -y autoremove --purge
apt-get clean
rm -rf "$BUILD" /var/lib/apt/lists/* /root/.cache /tmp/Rtmp*
if command -v cloud-init >/dev/null; then cloud-init clean --logs || true; fi
echo "Image provisioning is complete."
