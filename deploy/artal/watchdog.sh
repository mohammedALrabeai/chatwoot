#!/bin/bash
# deploy/artal/watchdog.sh — health watchdog for the chatwoot-artal pod. Runs every 5 min via
# artal-watchdog.timer. Live copy: /opt/chatwoot-artal/watchdog.sh.
#
# History / why it is shaped this way:
#  - NO `set -e` (a `grep -c` returning 1 when the pod was fully down once aborted the script
#    before it could restart — a prolonged outage).
#  - 2026-10-10: made boot-tolerant + single-instance. The old version could `podman pod restart`
#    a rails that was merely still BOOTING (slow boot), turning a blip into a permanent flap.
#  - Pairs with the fast-boot entrypoint change (docker/entrypoints/rails.sh) so rails is healthy
#    quickly and this watchdog essentially never needs to escalate.
# The unit sets TimeoutStartSec=infinity so systemd won't kill a long recovery run.
exec >> /var/log/chatwoot-artal-watchdog.log 2>&1
TS() { date '+[%Y-%m-%d %H:%M:%S]'; }

# --- single instance: skip this tick if a previous run is still working ---
exec 9>/run/artal-watchdog.lock
if ! flock -n 9; then
    echo "$(TS) another watchdog run in progress; skipping."
    exit 0
fi

healthy() {
    local code
    code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 15 http://127.0.0.1:3003/ 2>/dev/null || echo "000")
    [ "$code" = "200" ] || [ "$code" = "302" ]
}

running_count() {
    podman ps --filter "pod=chatwoot-artal" --filter "status=running" --format '{{.Names}}' 2>/dev/null | grep -c . || true
}

running=$(running_count); running=${running:-0}

# --- fast path: everything up and serving -> nothing to do ---
if [ "$running" -ge 4 ] && healthy; then
    exit 0
fi

# --- 1) containers down -> start the pod ---
if [ "$running" -lt 4 ]; then
    echo "$(TS) Only $running/4 containers running. Starting pod..."
    podman pod start chatwoot-artal 2>&1 || true
fi

# --- 2) boot-tolerant health wait: up to ~150s before concluding unhealthy ---
ok=0
for i in $(seq 1 10); do
    sleep 15
    if healthy; then ok=1; echo "$(TS) healthy after ~$((i * 15))s."; break; fi
done
[ "$ok" = 1 ] && exit 0

# --- 3) still unhealthy after the generous window -> heavier recovery ---
echo "$(TS) still unhealthy after ~150s. Restarting pod..."
podman pod restart chatwoot-artal 2>&1 || podman pod start chatwoot-artal 2>&1 || true
sleep 45
if ! healthy; then
    echo "$(TS) still unhealthy after restart. Recreating from current_image..."
    IMG=$(cat /opt/chatwoot-artal/current_image 2>/dev/null || echo "ghcr.io/mohammedalrabeai/chatwoot:artal")
    bash /opt/chatwoot-artal/deploy.sh "$IMG" 2>&1 || true
fi

# --- trim the log so it doesn't grow unbounded ---
if [ -f /var/log/chatwoot-artal-watchdog.log ] && [ "$(wc -l < /var/log/chatwoot-artal-watchdog.log)" -gt 800 ]; then
    tail -800 /var/log/chatwoot-artal-watchdog.log > /tmp/awd.tmp && mv /tmp/awd.tmp /var/log/chatwoot-artal-watchdog.log
fi
