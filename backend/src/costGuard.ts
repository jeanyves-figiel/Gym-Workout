import { costUsd } from './coach/models.ts';
import type { DB } from './db.ts';
import type { Mailer } from './mailer.ts';

export interface CostBudget {
  /** AI_DAILY_BUDGET_USD: estimated US$ of paid calls (Claude + Polly) per UTC day; 0 = no $ cap. */
  dailyUsd: number;
  /** AI_MONTHLY_BUDGET_USD: same per UTC calendar month; 0 = no $ cap. */
  monthlyUsd: number;
  /** AI_DAILY_LIMIT, for the call-count alerts. */
  dailyCalls: number;
  /** COST_ALERT_EMAIL (else the legal email): who gets the alerts. Unset = log only. */
  alertTo?: string;
  /** Server name in the alert subject (FLY_APP_NAME, e.g. monkeyworkout-prod). */
  env: string;
}

/** Shares of a budget that send one alert each per period. */
const USD_STEPS = [0.5, 0.8, 1] as const;
const CALL_STEPS = [0.8, 1] as const;
/** Spend is summed again at most this often (and after every recorded call). */
const CACHE_MS = 15_000;

/** Estimated US$ of every call recorded in `ai_call_log` on days `from`…`to` (inclusive, YYYY-MM-DD). */
export const spendUsd = (db: DB, from: string, to: string): number =>
  (
    db
      .prepare(
        `SELECT model, SUM(input) AS i, SUM(output) AS o, SUM(cache_read) AS r, SUM(cache_write) AS w
         FROM ai_call_log WHERE day >= ? AND day <= ? GROUP BY model`,
      )
      .all(from, to) as { model: string; i: number; o: number; r: number; w: number }[]
  ).reduce((s, m) => s + costUsd(m.model, m.i, m.o, m.r, m.w), 0);

/**
 * Cost guardrails (#1168): a US$ circuit breaker on top of the call caps, and email alerts before and when a budget
 * is spent. `blocked()` is true once today's or this month's estimated spend reaches its budget; every paid call then
 * answers "busy" (quota.ts) until the next UTC day or month. `afterCall()` runs after each recorded call.
 */
export const costGuard = (db: DB, budget: CostBudget, mailer: Mailer | undefined, now: () => Date, log: (msg: string) => void) => {
  let cache: { at: number; day: number; month: number } | undefined;
  const spent = () => {
    const t = now();
    if (cache && t.getTime() - cache.at < CACHE_MS) return cache;
    const day = t.toISOString().slice(0, 10);
    cache = { at: t.getTime(), day: spendUsd(db, day, day), month: spendUsd(db, `${day.slice(0, 7)}-01`, day) };
    return cache;
  };
  const blocked = (): boolean => {
    const s = spent();
    return (budget.dailyUsd > 0 && s.day >= budget.dailyUsd) || (budget.monthlyUsd > 0 && s.month >= budget.monthlyUsd);
  };
  /** True the first time `key` is claimed (one alert per threshold per period, across restarts). */
  const claim = (key: string): boolean => db.prepare('INSERT INTO cost_alerts (key, at) VALUES (?, ?) ON CONFLICT(key) DO NOTHING').run(key, now().toISOString()).changes > 0;

  const alert = async (key: string, subject: string, text: string) => {
    if (!claim(key)) return;
    log(`cost alert: ${subject}`);
    if (!mailer || !budget.alertTo) return;
    try {
      await mailer.send({ to: budget.alertTo, subject: `[${budget.env}] ${subject}`, text });
    } catch (e) {
      log(`cost alert email failed: ${String(e)}`);
    }
  };

  const usd = (v: number) => `$${v.toFixed(2)}`;
  const check = async () => {
    const t = now();
    const day = t.toISOString().slice(0, 10);
    const month = day.slice(0, 7);
    const s = spent();
    const footer =
      '\n\nPaid AI calls (Ask Coach, scans, meal ideas, voices) stop at 100 % until the next UTC day/month.' +
      '\nRaise AI_DAILY_BUDGET_USD / AI_MONTHLY_BUDGET_USD in fly.*.toml if this is real growth.' +
      '\nDetails: Actions → "AI usage". Docs: docs/cost-guardrails.md';
    const steps: [string, string, number, number, readonly number[]][] = [
      [`day:${day}`, `today (${day})`, s.day, budget.dailyUsd, USD_STEPS],
      [`month:${month}`, `this month (${month})`, s.month, budget.monthlyUsd, USD_STEPS],
    ];
    for (const [key, label, value, cap] of steps) {
      if (cap <= 0) continue;
      const hit = USD_STEPS.filter((p) => value >= cap * p).pop();
      if (hit === undefined) continue;
      const pct = Math.round(hit * 100);
      await alert(
        `${key}:${pct}`,
        hit >= 1 ? `AI budget spent ${label}: paid AI paused` : `AI spend at ${pct} % of budget ${label}`,
        `Estimated AI spend ${label}: ${usd(value)} of ${usd(cap)} (${Math.round((value / cap) * 100)} %).${footer}`,
      );
    }
    if (budget.dailyCalls > 0) {
      const row = db.prepare('SELECT count FROM ai_daily_usage WHERE day = ?').get(day) as { count: number } | undefined;
      const calls = row?.count ?? 0;
      const hit = CALL_STEPS.filter((p) => calls >= budget.dailyCalls * p).pop();
      if (hit !== undefined) {
        const pct = Math.round(hit * 100);
        await alert(
          `calls:${day}:${pct}`,
          hit >= 1 ? `AI_DAILY_LIMIT reached today (${day}): paid AI paused` : `AI calls at ${pct} % of AI_DAILY_LIMIT today (${day})`,
          `Paid AI calls today: ${calls} of ${budget.dailyCalls}.${footer}`,
        );
      }
    }
  };

  return {
    spent,
    blocked,
    check,
    /** After a recorded call: sum again and send any alert now due (never throws). */
    afterCall: () => {
      cache = undefined;
      check().catch((e) => log(`cost check failed: ${String(e)}`));
    },
  };
};
