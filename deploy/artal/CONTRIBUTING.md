# Developing on the Artal fork (humans & AI agents)

Read this before changing code. The guiding goal: **add value without making future upstream
upgrades painful.** Also see [CUSTOMIZATIONS.md](CUSTOMIZATIONS.md) and [UPGRADING.md](UPGRADING.md).

## Golden rules

1. **Branch:** all work targets **`artal`**. A push to `artal` builds and deploys to production
   (see README §4), so land risky work on a feature branch and open a PR into `artal`.
2. **Prefer NEW files over editing upstream files.** New files never conflict on upgrade. The
   Zernio integration is the model: a self-contained provider service, inbound service, job,
   controller, and Vue view — with only tiny hooks added to upstream files.
3. **When you must edit an upstream file, keep it minimal and mark it:**
   ```ruby
   # [artal] why this exists …
   ```
   and add the file to the MODIFIED table in `CUSTOMIZATIONS.md` in the same change.
4. **Gate new behavior behind a feature flag** (`config/features.yml` + `featureFlags.js`) so it
   can be enabled per account and is off by default — like `whatsapp_zernio`.
5. **Never commit secrets.** App secrets live in `/opt/chatwoot-artal/.env`; pod secrets in
   `/opt/chatwoot-artal/deploy.env`. Per-tenant keys live in the DB (`channel.provider_config`).

## How the WhatsApp provider extension works (reference pattern)

A WhatsApp channel picks its provider via `Channel::Whatsapp#provider_service`. To add/extend a
provider you touch exactly these seams:

- **Outbound:** `app/services/whatsapp/providers/<name>_service.rb` implementing
  `send_message`, `send_template`, `sync_templates`, `validate_provider_config?`,
  `api_headers`, `media_url`. (Chatwoot builds template params in **Meta component** shape; your
  provider translates to whatever the vendor API wants — e.g. Zernio wants a flat
  `templateParams` array, not `components`.)
- **Inbound:** `app/services/whatsapp/incoming_message_<name>_service.rb` extending
  `Whatsapp::IncomingMessageBaseService`. Shape the vendor webhook into the Meta-style
  `processed_params` (`messages`/`contacts` for inbound, `statuses` for delivery/read/failed)
  and the base class reuses all contact/conversation/message/dedup logic.
- **Routing:** a `Webhooks::<Name>Controller` + `Webhooks::<Name>EventsJob` that resolves the
  tenant (for Zernio, by `account.accountId` → the inbox whose `provider_config['account_id']`
  matches), keeping tenants isolated.
- **UI:** a `channels/<Name>.vue` add-inbox view + a feature-gated card in `Whatsapp.vue`.

Per-tenant credentials go in `provider_config` (`api_key`, `account_id`, …) — **per inbox**, so
each account/customer is isolated; there is no central key.

## Testing & verification

- `ruby -c <file>` for syntax. Run focused specs where they exist.
- There is **no staging WhatsApp number** — a "real" send bills and messages a real phone. When
  testing live sends, use an explicitly agreed test number and send one message, then read back
  the message `status`/`external_error` to confirm. Prefer `rails runner` on the server over
  poking production via the UI.
- A WhatsApp **template** send to a new contact needs an approved template; **free-form** replies
  only work inside the 24h service window.

## Shipping

- Push to `artal` → CI builds `ghcr.io/mohammedalrabeai/chatwoot:artal` → webhook →
  `deploy-trigger.sh` (migrates, restarts, re-brands). Watch `/var/log/chatwoot-artal-deploy.log`.
- End commit messages with the project's standard attribution line.

## Ops scripts

The scripts in this folder are the **canonical** copies of what runs at
`/opt/chatwoot-artal/` on the server. If you change deploy/watchdog/cleanup behavior, change it
**here and on the server** (and keep a `*.bak-<date>` on the server). They are plain bash; test
with `bash -n` and, for the watchdog, confirm it fast-paths (exits ~0s) while the pod is healthy.

## Gotchas that have bitten us (don't rediscover them)

- **Slow boot → watchdog recreate loop.** The image entrypoint must not run `bundle install`
  every boot; keep the `bundle check` guard.
- **Stale netavark DNAT rules** from repeated pod recreates hijack `host:3003` to a dead IP
  (app looks down but is fine internally). `port-cleanup.sh` handles this on recreate.
- **Migrations vs stale schema cache:** always restart rails+sidekiq *after* `db:migrate`.
- **netavark firewall driver** must be `nftables` on this host (the `99-netfix.conf` drop-in),
  or pod recreates fail with "Chain already exists".
