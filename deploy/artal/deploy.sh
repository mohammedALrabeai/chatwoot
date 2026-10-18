#!/bin/bash
# deploy/artal/deploy.sh — (re)create the `chatwoot-artal` podman pod from an image.
#
# This is the CANONICAL, sanitized copy. The live copy runs at
# /opt/chatwoot-artal/deploy.sh on the server (187.124.170.18). Keep them in sync.
#
# Secrets are NOT hard-coded here — they are read from /opt/chatwoot-artal/deploy.env
# (see deploy.env.example). Application data lives in named volumes and SURVIVES pod
# recreation, so this script is safe to re-run.
set -e

# --- secrets (POSTGRES_PASSWORD, REDIS_PASSWORD) from an untracked env file ---
set -a
[ -f /opt/chatwoot-artal/deploy.env ] && . /opt/chatwoot-artal/deploy.env
set +a
: "${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD in /opt/chatwoot-artal/deploy.env}"
: "${REDIS_PASSWORD:?set REDIS_PASSWORD in /opt/chatwoot-artal/deploy.env}"

NEW_IMAGE=${1:-ghcr.io/mohammedalrabeai/chatwoot:artal}
echo "[artal-deploy] Using image: $NEW_IMAGE"

if podman pod exists chatwoot-artal 2>/dev/null; then
    echo "[artal-deploy] Removing existing chatwoot-artal pod (force)..."
    podman pod rm -f chatwoot-artal || true
fi

# Clear stale port-forward cruft (orphan listeners + stale netavark DNAT rules) left by
# abnormal teardowns, so host:3003/5434 is not shadowed to a DEAD container IP (=> HTTP 000).
# See the 2026-10-17 outage in README.md. port-cleanup.sh is a no-op while the pod exists.
echo "[artal-deploy] Clearing stale port-forward cruft..."
bash "$(dirname "$0")/port-cleanup.sh" || true

echo "[artal-deploy] Creating new pod..."
podman pod create --name chatwoot-artal \
    -p 127.0.0.1:3003:3000 \
    -p 127.0.0.1:5434:5432

echo "[artal-deploy] Starting postgres..."
podman run -d --restart=always --pod chatwoot-artal --name artal-postgres \
    --env POSTGRES_DB=chatwoot \
    --env POSTGRES_USER=postgres \
    --env POSTGRES_PASSWORD="$POSTGRES_PASSWORD" \
    -v artal_postgres_data:/var/lib/postgresql/data \
    docker.io/pgvector/pgvector:pg16

sleep 8

echo "[artal-deploy] Starting redis..."
podman run -d --restart=always --pod chatwoot-artal --name artal-redis \
    -v artal_redis_data:/data \
    docker.io/redis:alpine \
    redis-server --requirepass "$REDIS_PASSWORD"

sleep 3

echo "[artal-deploy] Starting rails..."
podman run -d --restart=always --pod chatwoot-artal --name artal-rails \
    --env-file /opt/chatwoot-artal/.env \
    --env NODE_ENV=production --env RAILS_ENV=production --env INSTALLATION_ENV=docker \
    --env BUNDLE_WITHOUT="development:test" \
    -v artal_storage_data:/app/storage \
    "$NEW_IMAGE" \
    sh docker/entrypoints/rails.sh bundle exec rails s -p 3000 -b 0.0.0.0

sleep 5

echo "[artal-deploy] Starting sidekiq..."
podman run -d --restart=always --pod chatwoot-artal --name artal-sidekiq \
    --env-file /opt/chatwoot-artal/.env \
    --env NODE_ENV=production --env RAILS_ENV=production --env INSTALLATION_ENV=docker \
    --env BUNDLE_WITHOUT="development:test" \
    -v artal_storage_data:/app/storage \
    "$NEW_IMAGE" \
    bundle exec sidekiq -C config/sidekiq.yml

echo "[artal-deploy] Done"
podman ps --filter name=artal --format "table {{.Names}}\t{{.Status}}"
