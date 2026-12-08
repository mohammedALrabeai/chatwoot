# Upgrading to a new upstream Chatwoot release (without losing Artal customizations)

Our customizations are deliberately isolated (mostly NEW files + a short list of small edits —
see [CUSTOMIZATIONS.md](CUSTOMIZATIONS.md)), so upgrades are a normal git merge plus a focused
conflict review. Do it in a clone, test, then let CI deploy.

## 0. Prerequisites (one-time)

```bash
git clone https://github.com/mohammedALrabeai/chatwoot.git && cd chatwoot
git remote add upstream https://github.com/chatwoot/chatwoot.git   # if not already present
git checkout artal
```

## 1. Back up first (production safety)

On the server, before anything deploys:
```bash
podman exec artal-postgres pg_dump -U postgres -Fc chatwoot > /root/backups/chatwoot-pre-upgrade-$(date +%F).dump
```

## 2. Fetch upstream and start the merge

```bash
git fetch upstream --tags
git checkout artal && git pull origin artal
git checkout -b upgrade/vX.Y.Z                 # work on a branch, not artal directly
git merge vX.Y.Z                               # the target upstream release tag
```

## 3. Resolve conflicts — focus on the watch-list

Conflicts will almost always be only in the **7 MODIFIED files** in
[CUSTOMIZATIONS.md](CUSTOMIZATIONS.md). For each:

- **Keep upstream's new structure, re-apply our small change on top.** Our edits are additive
  (a new `zernio` enum value, one route, one feature flag, one Vue card, the fast-boot guard).
- `app/models/channel/whatsapp.rb` — ensure `zernio` is still in `PROVIDERS`, the
  `provider_service` `case` still returns `ZernioService`, and `media_url`/`api_headers` are
  still delegated.
- `config/routes.rb` — ensure `post 'webhooks/zernio'` survived.
- `config/features.yml` — ensure the `whatsapp_zernio` flag survived (and its `column:` mapping).
- `docker/entrypoints/rails.sh` — re-apply the fast-boot guard if upstream rewrote the file
  (only run `bundle install` when `bundle check` fails).
- The 3 frontend files — re-apply the Zernio card / flag / i18n keys.
- Known deletion: if the merge re-introduces `.github/workflows/run_foss_spec.yml`,
  `git rm` it again. Keep `.github/workflows/deploy-artal.yml`.

The NEW files (Zernio service/job/controller/Vue/docs) should merge cleanly — just confirm
they still reference symbols that upstream didn't rename (e.g. the base
`Whatsapp::IncomingMessageBaseService` methods `process_statuses`, `attach_files`).

## 4. Bump version & sanity-check

```bash
# set VERSION_CW to the release you merged (match upstream's version)
git grep -n "zernio" config/ app/models/channel/whatsapp.rb   # our hooks still present?
ruby -c app/services/whatsapp/providers/zernio_service.rb      # syntax
ruby -c app/services/whatsapp/incoming_message_zernio_service.rb
git commit                                                     # finish the merge
```

If you can, boot it locally (`docker compose` or a scratch pod) and confirm it starts and the
Zernio provider loads. Pay attention to upstream changes in:
`app/services/whatsapp/` (template processing, the base incoming service) and
`app/models/message.rb` (status enum) — our Zernio code depends on those shapes.

## 5. Ship it

```bash
git checkout artal && git merge --ff-only upgrade/vX.Y.Z
git push origin artal        # CI builds the image and triggers the deploy webhook
```

`deploy-trigger.sh` runs migrations, restarts the app (loads the new schema), and re-applies
branding automatically. Watch the deploy:
```bash
ssh root@YOUR_SERVER_IP 'tail -f /var/log/chatwoot-artal-deploy.log'
```
If the webhook doesn't fire, run the manual deploy (see README §4).

## 6. Verify customizations survived (post-deploy)

```bash
curl -s -o /dev/null -w "%{http_code}\n" https://app.chat.artal.cloud/      # 200
# Zernio provider still wired up:
ssh root@YOUR_SERVER_IP "podman exec artal-rails bundle exec rails runner \
  'puts Channel::Whatsapp::PROVIDERS.inspect; puts Channel::Whatsapp.where(provider:\"zernio\").count'"
```
Then do a real send/receive test on a Zernio inbox (template + inbound media), and confirm the
"A Chat" branding/name is intact.

## 7. Rollback (if needed)

```bash
# redeploy the previous image tag, and if migrations must be undone, restore the pre-upgrade dump:
bash /opt/chatwoot-artal/deploy-trigger.sh ghcr.io/mohammedalrabeai/chatwoot:artal-<oldversion>
```

> Tip: keep each release merge as its own commit/PR so a bad upgrade is a clean `git revert`.
