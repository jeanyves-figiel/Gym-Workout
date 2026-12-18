import { afterEach, describe, expect, it } from 'vitest';
import { aiCallRecorder } from '../src/aiUsage.ts';
import { costUsd, onAiCall, recordAiCall, tracked } from '../src/coach/models.ts';
import { costGuard, spendUsd } from '../src/costGuard.ts';
import { openDb } from '../src/db.ts';
import { ConsoleMailer } from '../src/mailer.ts';
import { onSpendGate, reserveAiCall, reserveAmount, reserveGlobal } from '../src/quota.ts';

const settle = () => new Promise((r) => setTimeout(r, 10));

describe('Cost guardrails (#1168)', () => {
  afterEach(() => {
    onAiCall(undefined);
    onSpendGate(undefined);
  });

  const setup = (budget: { dailyUsd: number; monthlyUsd: number; dailyCalls?: number }) => {
    const db = openDb(':memory:');
    db.prepare("INSERT INTO users (id, email, password_hash, created_at, updated_at) VALUES ('u1', 'a@b.c', 'x', '2026-01-01', '2026-01-01')").run();
    const at = { now: new Date('2026-12-18T10:00:00Z') };
    const mailer = new ConsoleMailer(() => undefined);
    const logs: string[] = [];
    const guard = costGuard(db, { dailyCalls: 0, ...budget, alertTo: 'owner@example.com', env: 'monkeyworkout-test' }, mailer, () => at.now, (m) => logs.push(m));
    const record = aiCallRecorder(db, () => at.now);
    onAiCall((c) => {
      record(c);
      guard.afterCall();
    });
    onSpendGate(guard.blocked);
    return { db, at, mailer, logs, guard };
  };

  // One Opus call with 1M input tokens = US$4.
  const fourDollars = () => tracked('chat', 'claude-opus-5-5', async () => ({ usage: { input_tokens: 1_000_000, output_tokens: 0 } }));

  it('sums estimated spend per day and month from the call log', async () => {
    const { db, at } = setup({ dailyUsd: 0, monthlyUsd: 0 });
    await fourDollars();
    at.now = new Date('2026-12-19T10:00:00Z');
    await fourDollars();
    expect(spendUsd(db, '2026-12-19', '2026-12-19')).toBeCloseTo(4);
    expect(spendUsd(db, '2026-12-01', '2026-12-19')).toBeCloseTo(8);
  });

  it('emails once per threshold at 50 / 80 / 100 % and then blocks paid calls until the next day', async () => {
    const { db, at, mailer, guard } = setup({ dailyUsd: 10, monthlyUsd: 0 });
    await fourDollars();
    await settle();
    expect(mailer.outbox).toHaveLength(0);
    await fourDollars(); // $8 = 80 % (50 % passed too: only the highest is sent)
    await settle();
    expect(mailer.outbox.map((m) => m.subject)).toEqual(['[monkeyworkout-test] AI spend at 80 % of budget today (2026-12-18)']);
    expect(mailer.outbox[0]!.to).toBe('owner@example.com');
    expect(guard.blocked()).toBe(false);
    expect(reserveAiCall(db, 'coach_chat_usage', 'u1', '2026-12-18', 20, 500)).toBe(1);
    await fourDollars(); // $12 ≥ budget
    await settle();
    expect(mailer.outbox.at(-1)!.subject).toContain('AI budget spent today');
    expect(guard.blocked()).toBe(true);
    expect(reserveAiCall(db, 'coach_chat_usage', 'u1', '2026-12-18', 20, 500)).toBe('all');
    // Moderation keeps its own pool.
    expect(reserveGlobal(db, 'moderation:2026-12-18', 1000)).toBe(true);
    // No repeat alert for the same threshold.
    await fourDollars();
    await settle();
    expect(mailer.outbox).toHaveLength(2);
    at.now = new Date('2026-12-19T00:01:00Z');
    expect(guard.blocked()).toBe(false);
  });

  it('month budget blocks across days', async () => {
    const { at, guard, mailer } = setup({ dailyUsd: 0, monthlyUsd: 8 });
    await fourDollars();
    at.now = new Date('2026-12-19T10:00:00Z');
    await fourDollars();
    await settle();
    expect(guard.blocked()).toBe(true);
    expect(mailer.outbox.at(-1)!.subject).toContain('this month (2026-12)');
    at.now = new Date('2027-01-01T00:00:00Z');
    expect(guard.blocked()).toBe(false);
  });

  it('alerts at 80 % and 100 % of AI_DAILY_LIMIT calls', async () => {
    const { db, mailer } = setup({ dailyUsd: 0, monthlyUsd: 0, dailyCalls: 5 });
    for (let i = 0; i < 5; i += 1) {
      reserveGlobal(db, '2026-12-18', 5);
      await tracked('chat', 'claude-haiku-5-5', async () => ({ usage: { input_tokens: 10, output_tokens: 10 } }));
      await settle();
    }
    expect(mailer.outbox.map((m) => m.subject)).toEqual([
      '[monkeyworkout-test] AI calls at 80 % of AI_DAILY_LIMIT today (2026-12-18)',
      '[monkeyworkout-test] AI_DAILY_LIMIT reached today (2026-12-18): paid AI paused',
    ]);
  });

  it('prices Polly characters and caps them per day', () => {
    const { db } = setup({ dailyUsd: 0, monthlyUsd: 0 });
    recordAiCall({ feature: 'voice', model: 'polly-neural', ok: true, input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0 });
    expect(spendUsd(db, '2026-12-18', '2026-12-18')).toBeCloseTo(16);
    expect(costUsd('polly-neural', 500, 0, 0, 0)).toBeCloseTo(0.008);
    expect(reserveAmount(db, 'polly-chars:2026-12-18', 600, 1000)).toBe(true);
    expect(reserveAmount(db, 'polly-chars:2026-12-18', 600, 1000)).toBe(false);
    expect(reserveAmount(db, 'polly-chars:2026-12-18', 400, 1000)).toBe(true);
  });
});
