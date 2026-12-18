# Infrastructure

Nothing runs on a laptop: hosting is Fly.io, setup and operations are GitHub Actions workflows. Server env reference and first-time setup: [`backend/README.md`](../backend/README.md#hosting-flyio).

## Environments

| | staging | production |
|---|---|---|
| Fly app | `monkeyworkout-staging` | `monkeyworkout-prod` |
| Config | `backend/fly.staging.toml` | `backend/fly.production.toml` |
| URL | `https://workout-staging.monkeygrade.cloud` | `https://workout.monkeygrade.cloud` |
| Deployed by | **Deploy staging** on every push to `main` | **Promote to production**, manual, same image digest |
| Used by | TestFlight builds, App Store sandbox notifications | App Store builds |
| Pro test mode | `SUBSCRIPTION_TESTS=on` | off |

Each: region `fra`, one `shared-cpu-1x` machine, volume at `/data` (SQLite, backups, voice cache), `/healthz` check every 30 s. Production (#923): 1 GB RAM, always on (no cold start), 10 GB volume that grows by 2 GB at 80 % full up to 50 GB. Staging: 256 MB, 1 GB volume (grows by 1 GB up to 5 GB), stops when idle and starts on request. Image: `ghcr.io/jeanyves-figiel/gym-workout-api:sha-<sha>` (Node 24, runs as `node`; the entrypoint only fixes `/data` ownership as root).

```mermaid
flowchart LR
  Dev["Member device"] -- HTTPS --> CF["Cloudflare DNS<br/>CNAME, DNS only"] --> Edge["Fly edge<br/>TLS"] --> M["Fly machine (fra)<br/>API container"]
  M --- V[("Volume /data<br/>app.db · backups/ · voices/")]
  V -. daily snapshot .-> Snap[("Fly snapshots 14 d")]
  M -. encrypted daily + hourly copy .-> T[("Tigris bucket 30 d · hourly 48 h")]
```

## DNS

Domain `monkeygrade.cloud` in Cloudflare (shared with the owner's other apps: add only, never change other records). `workout` and `workout-staging` are DNS-only CNAMEs to the Fly apps; Fly issues the TLS certificates for its edge.

## Third-party services

| Service | Use | Notes |
|---|---|---|
| Fly.io | Hosting, volumes, snapshots, Tigris object storage | Paid account; `FLY_API_TOKEN` in GitHub |
| Amazon SES (eu-central-2, Zurich) | Email codes and notices from `no-reply@monkeygrade.cloud` | HTTPS API with SigV4 (Zurich has no SMTP endpoint); dedicated IAM user; `SMTP_URL` alternative; without either, codes go to logs (DEV) |
| Amazon Polly (neural) | Studio coach voices | Each line synthesized once per voice, cached on the volume |
| Anthropic API | Coach chat, gym scan, food scan | Daily caps per member and global, US$ day/month budget + email alerts ([cost-guardrails.md](cost-guardrails.md)) |
| Apple | Sign in with Apple (token, revoke), APNs push, App Store Server Notifications V2, StoreKit 2 | Keys as Fly secrets |
| Have I Been Pwned | Breached-password check | k-anonymity, fails open |
| Open Food Facts | Barcode lookups from the app | Called from the device |
| GitHub | Code, CI/CD, container registry, issues (member problem reports, without personal data) | |
| Garmin Connect IQ | Garmin watch app distribution | Developer key made by a workflow |
| Cloudflare | DNS | |

## Configuration

Non-secret settings are `[env]` in `fly.*.toml` (e.g. `NODE_ENV`, `DB_PATH`, `MAIL_FROM`, `APPLE_TEAM_ID`, `WEBAUTHN_RP_ID`, `LEGAL_*`, `SUBSCRIPTIONS`). Secrets are Fly secrets set by **Fly setup** from GitHub secrets (names in [security.md](security.md#secrets)). Every env variable the server reads is in `backend/src/config.ts`; optional ones are listed in `backend/README.md`.

## Monitoring and operations

- `/healthz` checked by Fly; **Staging smoke test** runs after each staging deploy (and on demand against production).
- **Fly logs** workflow pulls recent logs (machine auto-stop limits history to the last start).
- **Hourly off-site copies** (#923): with the Tigris bucket set, the API also uploads an encrypted copy every hour (`hourly/app-<YYYY-MM-DDTHH>.db.enc`, same `BACKUP_KEY`, kept 48 h, `BACKUP_OFFSITE_HOURS`, `0` = off), so a lost volume costs at most an hour. Uploads stream (file → gzip → AES-256-GCM → temp file beside it → 16 MB multipart parts), so RAM use does not grow with the database. **Fly backups** → offsite-fetch takes `YYYY-MM-DDTHH` too.
- **Fly backups** runs daily at 04:30 UTC (snapshot check) and on demand: status, backup-now, snapshot-now, verify, retention, restore, member-restore, member-delete, off-site setup / rotate / fetch.
- Crash reports: **TestFlight crashes** and **Symbolicate crash** workflows.

## Post-quantum TLS (#1159)

Fly's edge only does classical X25519 key exchange, so the server terminates TLS itself with hybrid `X25519MLKEM768` first (`backend/src/tls/`, groups `TLS_GROUPS`).

| Part | How |
|---|---|
| Certificate | `CertManager`: own minimal ACME client (no npm dependency), Let's Encrypt HTTP-01 via `GET /.well-known/acme-challenge/:token` on port 80, EC P-256 key. Account key, key and chain in `/data/tls` (0600). Checked at start and every 12 h, renewed 30 days before expiry, 1 h retry after a failure; renewals swap in without a restart. `TLS_HOSTS` turns it on. |
| Listener | `startDirectTls` on `TLS_PORT` (8443): PROXY protocol v1/v2 header first (`TLS_PROXY_PROTOCOL=off` only for local tests), then TLS 1.2+ into the same Fastify app over HTTP/1.1. Client IP = PROXY header address; client-written `Fly-Client-IP` / `X-Forwarded-*` are dropped. |
| Plain port | 8080 keeps health checks and HTTP-01; with `TLS_HOSTS`, requests Fly forwards as plain `http` get 308 to https. |

Rollout, staging first, prod only with the owner's promote OK:
1. Deploy with `TLS_HOSTS` (fly.*.toml): Fly still terminates 443; the app gets its certificate (log `tls: certificate for … valid until …`).
2. Dedicated IPv4 per app (Fly passes raw TCP only on dedicated IPs; ~$2/month each, owner OK 2026-12-12): **Fly setup** with `dedicated_ipv4` (allocates it, releases the shared IPv4). Then replace `[http_service]` with two `[[services]]`: port 80 `handlers=['http']`, `force_https=false` → 8080 (with the `/healthz` check); port 443 `handlers=['proxy_proto']` → 8443, `concurrency type='connections'`, TCP check. Staging done in #1159 step 2; production follows after staging is verified. Verify with **PQ TLS check**.
3. Back out: restore `[http_service]` and deploy; Fly's own certificate (`flyctl certs`) stays in place for that.

