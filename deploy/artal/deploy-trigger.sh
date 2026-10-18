#!/bin/bash
# deploy/artal/deploy-trigger.sh — invoked by the deploy webhook (from GitHub Actions on a
# push to the `artal` branch). Pulls the freshly built image, recreates the pod via deploy.sh,
# runs DB migrations, restarts the app to load the migrated schema, and re-applies branding.
#
# Live copy: /opt/chatwoot-artal/deploy-trigger.sh. Keep in sync with this canonical copy.
set -e
exec > /var/log/chatwoot-artal-deploy.log 2>&1

# Pause the health watchdog for the WHOLE deploy so it can't race the pod recreate/restart.
# The EXIT trap re-arms it even if the deploy aborts. (A watchdog race once stopped the pod.)
trap 'systemctl start artal-watchdog.timer >/dev/null 2>&1 || true' EXIT
systemctl stop artal-watchdog.timer >/dev/null 2>&1 || true

IMAGE="${1:-ghcr.io/mohammedalrabeai/chatwoot:artal}"
echo "[$(date)] artal deploy triggered for: $IMAGE"

echo "[$(date)] Pulling image..."
podman pull "$IMAGE"
echo "$IMAGE" > /opt/chatwoot-artal/current_image

echo "[$(date)] Recreating containers (data volumes preserved)..."
bash /opt/chatwoot-artal/deploy.sh "$IMAGE"

echo "[$(date)] Waiting for rails..."
for i in $(seq 1 40); do
  curl -sf http://127.0.0.1:3003/ > /dev/null 2>&1 && { echo "rails up"; break; }
  sleep 5
done

echo "[$(date)] Running DB migrations (version upgrade)..."
podman exec artal-rails bundle exec rails db:migrate 2>&1 | tail -15

# Restart app AFTER migrations so the running process reloads the new DB schema. Without this,
# columns added by the migration are invisible to the already-booted process (stale schema
# cache) and every request touching them 500s.
echo "[$(date)] Restarting app to load migrated schema..."
podman restart artal-rails artal-sidekiq
for i in $(seq 1 40); do
  curl -sf http://127.0.0.1:3003/ > /dev/null 2>&1 && { echo "rails up (post-migrate)"; break; }
  sleep 5
done

echo "[$(date)] Deploy complete"
podman ps --filter name=artal --format "table {{.Names}}\t{{.Status}}"

# Re-apply the "A Chat" branding so it survives image upgrades (installation configs live in DB).
echo "[$(date)] Re-applying A Chat branding..."
podman exec artal-rails bundle exec rails runner '
{"INSTALLATION_NAME"=>"A Chat","BRAND_NAME"=>"A Chat","WIDGET_BRAND_URL"=>"https://chat.artal.cloud","TERMS_URL"=>"https://chat.artal.cloud/terms","PRIVACY_URL"=>"https://chat.artal.cloud/privacy"}.each { |k,v| c=InstallationConfig.find_or_initialize_by(name:k); c.value=v; c.locked=false; c.save! }
' 2>&1 | tail -1
