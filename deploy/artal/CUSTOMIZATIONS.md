# Artal customizations vs upstream Chatwoot

This is the authoritative list of what the `artal` branch changes on top of upstream
`chatwoot/chatwoot`. **Read this before every upstream upgrade** — the NEW files are
merge-safe; the MODIFIED files are where merge conflicts (and silent loss of our work) happen.

Regenerate the current diff at any time:

```bash
# all app-code changes since the last upstream release merge:
git diff --name-status <last-upstream-tag>..artal        # e.g. v4.17.1..artal
# or just the files, grouped:
git diff --name-status <last-upstream-tag>..artal | sort
```

## NEW files — merge-safe (upstream never touches these)

| File | Purpose |
|---|---|
| `app/services/whatsapp/providers/zernio_service.rb` | Zernio outbound provider: send text/media/templates; flattens Meta components → Zernio `templateParams`. |
| `app/services/whatsapp/incoming_message_zernio_service.rb` | Zernio inbound: maps webhooks (text, **media**, **delivery/read/failed status**) to the Meta shape the base service understands. |
| `app/jobs/webhooks/zernio_events_job.rb` | Routes a Zernio webhook to the right inbox by `account.accountId`. |
| `app/controllers/webhooks/zernio_controller.rb` | `POST /webhooks/zernio` endpoint (optional HMAC). |
| `app/javascript/dashboard/routes/dashboard/settings/inbox/channels/Zernio.vue` | "Add Zernio inbox" UI. |
| `docs/ZERNIO_INTEGRATION.md` | Full Zernio integration spec/reference. |

## MODIFIED upstream files — ⚠️ conflict watch-list (re-verify on every upgrade)

| File | What we changed |
|---|---|
| `app/models/channel/whatsapp.rb` | `PROVIDERS` includes `zernio`; `provider_service` returns `ZernioService` for it; `media_url`/`api_headers` delegated to the provider. |
| `config/routes.rb` | Added `post 'webhooks/zernio'`. |
| `config/features.yml` | Added the `whatsapp_zernio` feature flag (per-account gate). |
| `app/javascript/dashboard/featureFlags.js` | Added `WHATSAPP_ZERNIO`. |
| `app/javascript/dashboard/routes/dashboard/settings/inbox/channels/Whatsapp.vue` | Added the Zernio provider card (feature-gated) + template branch. |
| `app/javascript/dashboard/i18n/locale/en/inboxMgmt.json` | Zernio i18n strings. |
| `docker/entrypoints/rails.sh` | **Fast boot:** run `bundle install` only if `bundle check` fails (gems are baked). Prevents slow-boot → watchdog-recreate outages. |

## Fork-setup / ops changes (outside the app code)

- `.github/workflows/deploy-artal.yml` — builds the `:artal` image and calls the deploy webhook.
  (Upstream may add/trim workflows; keep ours.)
- `.github/workflows/run_foss_spec.yml` — **deleted** on `artal` (conflicts with our flow). On an
  upstream merge that re-adds it, keep it deleted.
- `VERSION_CW` — bumped per upstream release we merge.
- Branding ("A Chat") — not in code; stored in the DB and re-applied by `deploy-trigger.sh`.
- Everything under `deploy/artal/` (this folder) — our ops scripts & docs.

## Convention for FUTURE edits to upstream files

When you must modify an upstream file, keep the change **minimal and marked** so the next
upgrade is easy:

```ruby
# [artal] why this exists …
```

…and add the file to the MODIFIED table above in the same PR. Prefer adding a NEW file over
editing an upstream one whenever possible (see CONTRIBUTING.md).
