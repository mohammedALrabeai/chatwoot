#!/bin/bash
# deploy/artal/port-cleanup.sh — clears stale port-forward cruft (orphan listeners + stale
# netavark DNAT rules) for the chatwoot-artal published host ports 3003/5434, left behind by
# abnormal pod teardowns. Such stale rules shadow the new pod's forward (host:port -> a DEAD
# container IP => HTTP 000), which caused the 2026-10-17 outage. Only touches chatwoot's own
# ports (3003/5434); n8n and other services on the host are never affected.
#
# SAFETY: this is a no-op while the chatwoot-artal pod exists, so it can only ever delete rules
# when the pod is truly gone (i.e. every remaining 3003/5434 DNAT rule is stale by definition).
# Intended to run inside deploy.sh AFTER `podman pod rm -f` and BEFORE `podman pod create`.
# Live copy: /opt/chatwoot-artal/port-cleanup.sh.
set +e

if podman pod exists chatwoot-artal 2>/dev/null; then
    echo "[port-cleanup] chatwoot-artal pod exists; skipping (nothing to clean)."
    exit 0
fi

for port in 3003 5434; do
    # 1) kill orphan userspace listeners (stale conmon) still holding 127.0.0.1:<port>
    for pid in $(ss -ltnpH 2>/dev/null | awk -v p=":${port}\$" '$4 ~ p' | grep -oE 'pid=[0-9]+' | cut -d= -f2 | sort -u); do
        echo "[port-cleanup] killing stale listener pid $pid on :$port"
        kill -9 "$pid" 2>/dev/null
    done
    # 2) delete stale DNAT rules for this dport across ALL nft tables (pod gone => all stale)
    for _ in $(seq 1 30); do
        info=$(nft -a list ruleset 2>/dev/null | awk -v p="$port" '
            /^table /{fam=$2; tbl=$3}
            /^[[:space:]]*chain /{chn=$2}
            ($0 ~ ("tcp dport " p " ")) && /dnat/ {print fam, tbl, chn, $NF; exit}')
        [ -z "$info" ] && break
        set -- $info
        echo "[port-cleanup] deleting stale DNAT: $1 $2 chain $3 handle $4 (dport $port)"
        nft delete rule "$1" "$2" "$3" handle "$4" 2>/dev/null || break
    done
done
echo "[port-cleanup] done."
exit 0
