# A Chat — Artal self-hosted Chatwoot (ops & architecture)

This folder documents and version-controls the **operations** of Artal's self-hosted,
**forked** Chatwoot ("A Chat") so the system is reproducible, upgradeable, and shareable.

- **App repo / branch:** `mohammedALrabeai/chatwoot`, branch **`artal`** (fork of `chatwoot/chatwoot`).
- **Our app-code customizations:** see [CUSTOMIZATIONS.md](CUSTOMIZATIONS.md).
- **How to pull new upstream Chatwoot releases without losing our work:** see [UPGRADING.md](UPGRADING.md).
- **How to develop (humans & AI agents):** see [CONTRIBUTING.md](CONTRIBUTING.md).

> ⚠️ **No secrets live in this folder.** Real passwords/keys stay on the server in
> `/opt/chatwoot-artal/deploy.env` and `/opt/chatwoot-artal/.env` (never committed).

---

## 1. What it is

A single-tenant-per-account SaaS running Chatwoot for Artal and a few customers, at
**https://app.chat.artal.cloud** (primary account id `4`). It is a **fork** with custom
WhatsApp provider support (**Zernio**, alongside Twilio) and a few operational tweaks.

## 2. Architecture

```
Internet ──► Apache/cPanel vhost (app.chat.artal.cloud, TLS)
                   │  reverse proxy
                   ▼
            127.0.0.1:3003 ──► podman pod "chatwoot-artal" ──► rails :3000
                                   ├── artal-rails     (Chatwoot web)
                                   ├── artal-sidekiq   (jobs)
                                   ├── artal-postgres  (pgvector:pg16)  ◄─ 127.0.0.1:5434
                                   └── artal-redis     (redis:alpine)
```

- **Host:** `187.124.170.18` (root SSH). Shared cPanel/CloudLinux box that also runs other
  podman pods (n8n, etc.) — so host-level changes (firewall, ports) must be surgical.
- **Runtime:** rootful **podman**, pod `chatwoot-artal`, cgroup `machine.slice`.
- **Published ports:** `127.0.0.1:3003 → rails:3000`, `127.0.0.1:5434 → postgres:5432`.
- **Named volumes (data survives recreation):** `artal_postgres_data`, `artal_redis_data`,
  `artal_storage_data`.
- **Image:** `ghcr.io/mohammedalrabeai/chatwoot:artal` (built by CI from the `artal` branch).

## 3. Server layout (`/opt/chatwoot-artal/`)

| Path | Purpose | In git? |
|---|---|---|
| `deploy.sh` | (re)create the pod from an image | ✅ (this folder) |
| `deploy-trigger.sh` | webhook entrypoint: pull → deploy → migrate → restart → brand | ✅ |
| `watchdog.sh` | 5-min health self-heal | ✅ |
| `port-cleanup.sh` | clear stale port-forward cruft on recreate | ✅ |
| `deploy.env` | `POSTGRES_PASSWORD`, `REDIS_PASSWORD` | ❌ secrets (see `deploy.env.example`) |
| `.env` | Rails/Sidekiq env (`SECRET_KEY_BASE`, SMTP, Twilio…) | ❌ secrets |
| `current_image` | last-deployed image ref | ❌ runtime state |

Also on the host (templated in this folder):
- `systemd/artal-watchdog.{service,timer}` → `/etc/systemd/system/`
- `containers.conf.d/99-netfix.conf` → `/etc/containers/containers.conf.d/` (forces nftables
  firewall driver — see its header).
- `artal-webhook.service` — the deploy webhook listener (`webhook` v2.8.1) on `127.0.0.1:9002`,
  exposed by Apache at `https://app.chat.artal.cloud/hooks/deploy-artal`.

## 4. CI/CD — how a change ships

```
git push origin artal
   └─► GitHub Actions (.github/workflows/deploy-artal.yml)
         ├─ build image, push to ghcr.io/mohammedalrabeai/chatwoot:artal
         └─ curl the deploy webhook ──► artal-webhook.service ──► deploy-trigger.sh <image>
                                               ├─ pause watchdog (trap re-arms on exit)
                                               ├─ podman pull + record current_image
                                               ├─ deploy.sh  (pod rm -f → port-cleanup → recreate)
                                               ├─ rails db:migrate
                                               ├─ restart rails+sidekiq (load migrated schema)
                                               └─ re-apply "A Chat" branding
```

The webhook has been occasionally flaky. **Manual deploy (fallback)** on the server:

```bash
systemctl stop artal-watchdog.timer
bash /opt/chatwoot-artal/deploy-trigger.sh ghcr.io/mohammedalrabeai/chatwoot:artal
# (deploy-trigger re-arms the watchdog via its EXIT trap)
```

## 5. Health & self-healing

`artal-watchdog.timer` runs `watchdog.sh` every 5 min. It is a **no-op while healthy**
(4/4 containers up and `curl 127.0.0.1:3003` = 200/302), is **single-instance** (flock), and
is **boot-tolerant** (waits ~150s for a cold boot before any restart). Only if still unhealthy
does it restart, then recreate via `deploy.sh` as a last resort.

## 6. Runbook — outage playbooks

Check first:
```bash
podman ps -a --filter name=artal --format "{{.Names}} | {{.Status}}"
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:3003/        # app health (local)
tail -30 /var/log/chatwoot-artal-watchdog.log
systemctl is-active artal-watchdog.timer
```

**A) Pod down / unhealthy.** Usually self-heals. Manual:
`systemctl stop artal-watchdog.timer && podman pod start chatwoot-artal`, wait ~60s,
`curl -sf localhost:3003`, then `systemctl start artal-watchdog.timer`.

**B) `pod recreate` fails with `netavark: iptables: Chain already exists` (503).** Confirm the
drop-in `/etc/containers/containers.conf.d/99-netfix.conf` exists, then
`podman pod rm -f chatwoot-artal && bash /opt/chatwoot-artal/deploy.sh …` and re-arm the watchdog.
*(First seen 2026-09-26.)*

**C) Containers "Up" but `:3003` = 000 and public = 503 (app is actually fine).** Stale
netavark DNAT rules from old pod instances are hijacking host:3003 to a dead container IP.
Verify the app is fine, then delete the stale rules:
```bash
# app healthy internally?  (both should be 200)
podman exec artal-rails ruby -rnet/http -e 'puts Net::HTTP.get_response(URI("http://localhost:3000/")).code'
curl -s -o /dev/null -w "%{http_code}\n" http://$(podman inspect artal-rails --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}'):3000/
# find stale 3003 DNAT rules (target IP != current container) and delete by handle:
nft -a list ruleset | awk '/^table /{t=$2" "$3}/^[[:space:]]*chain /{c=$2}/dport 3003/{print t,c,$0}'
nft delete rule <family> <table> <chain> handle <N>
```
This is now **prevented automatically** by `port-cleanup.sh` (called from `deploy.sh`), which
clears stale 3003/5434 forwarding on every recreate. *(First seen 2026-10-17.)*

**D) After an upgrade, every request 500s with a `NoMethodError` about a new column.** Stale
schema cache — the app booted before migrations. `podman restart artal-rails artal-sidekiq`.
(`deploy-trigger.sh` already does this automatically.)

## 7. Backups

Postgres dump (data is in `artal_postgres_data`):
```bash
podman exec artal-postgres pg_dump -U postgres -Fc chatwoot > /root/backups/chatwoot-$(date +%F).dump
```
Restore into a fresh volume with `pg_restore`. Storage (attachments) is in `artal_storage_data`.

## 8. Rebuild the server from scratch (summary)

1. Install podman; add `containers.conf.d/99-netfix.conf`.
2. Create `/opt/chatwoot-artal/`, add the 4 scripts from this folder + `.env` + `deploy.env`.
3. `podman volume create artal_postgres_data artal_redis_data artal_storage_data` (restore data).
4. Install the systemd units; `systemctl enable --now artal-watchdog.timer`.
5. Set up the webhook listener + Apache vhost → `127.0.0.1:3003`.
6. `bash /opt/chatwoot-artal/deploy-trigger.sh ghcr.io/mohammedalrabeai/chatwoot:artal`.

## 9. Security notes

- Never commit `deploy.env` / `.env`. Rotate any key that leaks.
- `deploy.sh`/`deploy-trigger.sh` on the server are root-run; keep them `root:root 0755`.
- Zernio per-inbox API keys live in the DB (`channel.provider_config`), not in files.
