# Cost guardrails (#1168)

How MonkeyWorkout avoids overspending on paid services, and who gets told when costs climb.

## In the server (automatic)

| Guard | Setting | Default (prod / staging) | What happens |
|---|---|---|---|
| Per-member daily caps | per route (Ask Coach `COACH_CHAT_DAILY_LIMIT`, scans 20, …) | 20 chat / 20 scans | 429 `daily_limit` for that member |
| Global call cap | `AI_DAILY_LIMIT` | 500 / 150 | Paid AI answers "busy" (429) for everyone until 00:00 UTC |
| **US$ day budget** | `AI_DAILY_BUDGET_USD` | 25 / 5 | Estimated spend (Claude + Polly) ≥ budget → paid AI paused until 00:00 UTC |
| **US$ month budget** | `AI_MONTHLY_BUDGET_USD` | 300 / 50 | Same until the 1st of next month (UTC) |
| **Polly characters** | `POLLY_DAILY_CHARS` | 300 000 (≈ US$4.80) | New voice recordings fail (cached ones keep playing) |
| Moderation pool | `MODERATION_DAILY_LIMIT` | 1000 | Own pool, not paused by the US$ budget (safety); falls back to word filter + hold queue |
| Concurrency | `inFlight` per route | 1–2 per member | 429 `busy` |

`0` turns a US$ budget off. Spend is estimated from token counts in `ai_call_log` × `PRICES` (`backend/src/coach/models.ts`); keep prices current when models change. Polly is logged as feature `voice`, model `polly-neural` (US$16 per million characters).

## Alerts (email)

`costGuard.ts` checks after every paid call and emails `COST_ALERT_EMAIL` (else `LEGAL_EMAIL`, i.e. contact@monkeygrade.cloud) once per threshold per period:

- 50 %, 80 %, 100 % of the day budget and of the month budget
- 80 %, 100 % of `AI_DAILY_LIMIT`

Subject starts with the Fly app name (`[monkeyworkout-prod] …`). Sent thresholds are kept in table `cost_alerts`, so restarts don't repeat them. Details per feature: Actions → **AI usage** (shows budget use too).

Raise a budget: edit `[env]` in `backend/fly.production.toml` / `fly.staging.toml` → PR → deploy. No secret needed.

## In vendor consoles (owner only, one-time)

The server can only cap what it calls. These caps sit at the vendor, so a leaked key or a bug still can't run up the bill.

| Vendor | What to set | Where |
|---|---|---|
| Anthropic | Org monthly spend limit (hard stop) + notification below it; workspace limit for the MonkeyWorkout workspace (`ANTHROPIC_WORKSPACE_ID`) | console.anthropic.com → Settings → Limits / Workspaces → Spend limits |
| AWS (Polly, SES) | Monthly cost budget with email at 50/80/100 % (add only: shared account) + Cost Anomaly Detection monitor | console.aws.amazon.com/billing/home#/budgets · /costmanagement/home#/anomaly-detection |
| GitHub | Actions budget with "Stop usage when budget limit is reached" (larger macOS runner is billed even on a public repo) | github.com/settings/billing/budgets |
| Fly.io (+ Tigris) | Check org billing for budget/alerts; no hard cap today, so watch the monthly invoice | fly.io/dashboard → Billing |
| Cloudflare | Nothing: DNS-only on free plan | — |
