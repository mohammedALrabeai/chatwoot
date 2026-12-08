# Handoff — deploy this Chatwoot fork on a new server

This fork = **Chatwoot v4.17.1 + custom work** (a native **Zernio** WhatsApp provider, and a
fast-boot tweak). All custom work lives on branch **`artal`**. Deeper docs in this folder:
`README.md` (architecture/runbook), `CUSTOMIZATIONS.md` (new vs modified files), `UPGRADING.md`
(pull newer Chatwoot releases safely), `CONTRIBUTING.md` (how to extend).

> No secrets are in this repo. You create your own (step 3). The scripts in `deploy/artal/` are
> the ORIGINAL server's setup — use them as a **template** and adapt paths/ports/host to yours.

## 1. Get the code
```bash
git clone -b artal https://github.com/mohammedALrabeai/chatwoot.git && cd chatwoot
```

## 2. Build the image
```bash
docker build -f docker/Dockerfile -t <your-registry>/chatwoot:artal .
```
(`.github/workflows/deploy-artal.yml` builds + pushes to GHCR and calls a deploy webhook that
points at the ORIGINAL server — set up your own build/deploy for your server instead.)

## 3. Secrets you must create (NOT in the repo)
- **Chatwoot app env** (`.env`): `SECRET_KEY_BASE` (generate), `FRONTEND_URL`, `POSTGRES_*`,
  `REDIS_URL`, `SMTP_*`, and Twilio creds if you use Twilio. See `.env.example` for the full list.
- **`deploy.env`** (only if you reuse `deploy/artal/deploy.sh`): `POSTGRES_PASSWORD`,
  `REDIS_PASSWORD` — see `deploy.env.example`.
- **Zernio**: not in files — added from the Chatwoot UI; its `api_key` + internal `account_id`
  are stored per-inbox in the database.

## 4. Run
Chatwoot = **rails** (web) + **sidekiq** (jobs) + **postgres** (pgvector image) + **redis**.
- Fresh DB: `bundle exec rails db:chatwoot_prepare`. After upgrades: `rails db:migrate`, then
  restart rails + sidekiq (so the new schema loads).
- `deploy/artal/` has a reference **podman** setup (`deploy.sh`, systemd units, watchdog) — adapt
  the host, pod name, ports (reference used `127.0.0.1:3003→rails`, `5434→postgres`) and
  `/opt/...` paths to your server. Put a reverse proxy (Apache/nginx) in front with TLS.

## 5. WhatsApp via Zernio (the main customization)
- Enable the `whatsapp_zernio` feature flag for the account.
- Add a **Zernio** inbox (UI) with that account's Zernio `api_key` + internal `account_id`
  (the 24-hex `_id` from Zernio `GET /accounts`, NOT the Meta wabaId).
- Set the Zernio webhook to: `https://<your-domain>/webhooks/zernio`
- Full API behavior + gotchas: `docs/ZERNIO_INTEGRATION.md`.

## Keeping up with upstream Chatwoot
Only 6 new files + 7 small edits to upstream files (all listed in `CUSTOMIZATIONS.md`). To merge
a new Chatwoot release without losing them, follow `UPGRADING.md`.
