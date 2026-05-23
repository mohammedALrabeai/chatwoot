# Setup Guide — One Time Configuration

## 1. Create GitHub Private Repository

Go to github.com/new and create a **private** repository named `chatwoot`.

Then connect it to your local code:
```bash
git remote add origin https://github.com/mohammedALrabeei/chatwoot.git
git push -u origin main
```

## 2. Add GitHub Secrets

Go to your repo → Settings → Secrets and variables → Actions → New repository secret

| Secret Name | Value |
|-------------|-------|
| `SERVER_HOST` | `187.124.170.18` |
| `SERVER_USER` | `root` |
| `SERVER_SSH_KEY` | (see below) |
| `GHCR_TOKEN` | GitHub Personal Access Token with `read:packages` scope |

### SERVER_SSH_KEY value:
```
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACCXjE0d79OerEDSeRqLo2PLhvPkcdV1v2usXdJeyeLz8AAAAJjTzjGm084x
pgAAAAtzc2gtZWQyNTUxOQAAACCXjE0d79OerEDSeRqLo2PLhvPkcdV1v2usXdJeyeLz8A
AAAECrpUkfhaeIamYGqUADdj1DhNtPEFmYZWSuxui0cHzcWJeMTR3v056sQNJ5GoujY8uG
8+Rx1XW/a6xd0l7J4vPwAAAAFWdpdGh1Yi1hY3Rpb25zLWRlcGxveQ==
-----END OPENSSH PRIVATE KEY-----
```

### GHCR_TOKEN:
Go to github.com → Settings → Developer settings → Personal access tokens → Tokens (classic)
Create token with scopes: `read:packages`, `write:packages`

## 3. Enable GitHub Packages (ghcr.io)

Go to repo Settings → Actions → General → Allow GitHub Actions to create packages ✓

## 4. Deploy Flow After Setup

Every `git push origin main` will automatically:
1. Build Docker image (~15 min first time, ~5 min with cache)
2. Push to ghcr.io/mohammedalrabeei/chatwoot:latest
3. SSH to server and deploy
4. Run database migrations

## 5. Pull Upstream Chatwoot Updates

```bash
git fetch upstream
git merge upstream/develop
# Resolve any conflicts
git push origin main
```

Or just wait for the automatic weekly PR on Mondays.

## 6. Local Development

```bash
cp .env.example .env.development.local
# Edit .env.development.local with local settings
docker compose up  # Uses docker-compose.yml already in repo
```
