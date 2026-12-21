import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.ts';
import { cleanScan, cleanWalk } from '../src/coach/gymScan.ts';
import { loadConfig } from '../src/config.ts';
import { type DB, openDb } from '../src/db.ts';
import { ConsoleMailer } from '../src/mailer.ts';
import { agreement, consensus } from '../src/routes/gyms.ts';

const PW = 'correct-horse-battery';

let app: FastifyInstance;
let mailer: ConsoleMailer;
let clock: Date;
let db: DB;
let scanned: string[];

beforeEach(() => {
  clock = new Date('2026-10-07T10:00:00Z');
  mailer = new ConsoleMailer(() => {});
  db = openDb(':memory:');
  scanned = [];
  app = buildApp({
    config: loadConfig({ NODE_ENV: 'test', AUTH_RATE_LIMIT_PER_MIN: '1000' }),
    db,
    mailer,
    apple: async () => {
      throw new Error('unused');
    },
    now: () => clock,
    gymScan: async (_jpeg, catalog) => cleanScan(['rack', 'unicorn', 'bench', 'rack'], catalog).concat(scanned),
    gymWalk: async (jpegs, catalog) => cleanWalk(jpegs.map((_, i) => ({ items: i ? [{ id: 'bench', count: 3 }] : [{ id: 'rack', count: 1 }, { id: 'unicorn', count: 2 }] })), jpegs.length, catalog),
  });
});
afterEach(() => app.close());

const auth = (token: string) => ({ authorization: `Bearer ${token}` });
const send = (method: 'PUT' | 'POST', url: string, payload: object, token: string) => app.inject({ method, url, payload, headers: auth(token) });
const get = (url: string, token: string) => app.inject({ method: 'GET', url, headers: auth(token) });

const signUp = async (email: string) => {
  expect((await app.inject({ method: 'POST', url: '/v1/auth/register', payload: { email, password: PW, acceptedTerms: true } })).statusCode).toBe(202);
  const code = [...mailer.outbox].reverse().find((m) => /\d{6} is your code/.test(m.subject))!.subject.match(/(\d{6})/)![1]!;
  const res = await app.inject({ method: 'POST', url: '/v1/auth/verify-email', payload: { email, code } });
  expect(res.statusCode).toBe(200);
  return (res.json() as { tokens: { accessToken: string } }).tokens.accessToken;
};

const gym = { id: 'map:47.37800,8.53000', name: 'Puls 5', latitude: 47.378, longitude: 8.53 };
const rect = { x: 0, y: 0, w: 0.5, h: 0.5 };
const plan = (benchIn: string) => ({
  zones: [
    { id: 'fw', name: 'Free weights', color: 0, items: benchIn === 'Free weights' ? ['rack', 'bench'] : ['rack'], rect },
    { id: 'm', name: 'Machines', color: 1, items: benchIn === 'Machines' ? ['leg-press', 'bench'] : ['leg-press'], rect: { ...rect, x: 0.5 } },
  ],
  door: { x: 0.5, y: 1 },
});
const mapsUrl = `/v1/gyms/maps?id=${encodeURIComponent(gym.id)}&name=${encodeURIComponent(gym.name)}`;

describe('Gym Map (#406)', () => {
  it('agreement compares where shared items sit, by zone name', () => {
    expect(agreement(plan('Free weights'), plan('Free weights'))).toBe(1);
    expect(agreement(plan('Free weights'), plan('Machines'))).toBeCloseTo(2 / 3);
    const c = consensus([
      { layout: plan('Machines'), updatedAt: '2026-10-01' },
      { layout: plan('Free weights'), updatedAt: '2026-10-02' },
      { layout: plan('Free weights'), updatedAt: '2026-10-03' },
    ])!;
    expect(c.layout.zones[0]!.items).toContain('bench');
    expect(c).toMatchObject({ members: 3 });
    expect(c.agreement).toBe(83);
  });

  it('shares the plan others agree with, never your own, and exports yours', async () => {
    const a = await signUp('a@example.com');
    const b = await signUp('b@example.com');
    const c = await signUp('c@example.com');
    expect((await get(mapsUrl, c)).json()).toEqual({ map: null });
    expect((await send('PUT', '/v1/gyms/maps', { gym, layout: plan('Free weights') }, a)).statusCode).toBe(200);
    expect((await send('PUT', '/v1/gyms/maps', { gym, layout: plan('Machines') }, b)).statusCode).toBe(200);
    const seen = (await get(mapsUrl, c)).json() as { map: { members: number; agreement: number | null } };
    expect(seen.map).toMatchObject({ members: 2 });
    // a doesn't see their own plan: only b's.
    expect((await get(mapsUrl, a)).json()).toMatchObject({ map: { members: 1, agreement: null, layout: plan('Machines') } });
    expect((await send('PUT', '/v1/gyms/maps', { gym, layout: { zones: [] } }, a)).statusCode).toBe(400);
    const data = (await get('/v1/me/export', a)).json() as { gymMap: { maps: unknown[] } };
    expect(data.gymMap.maps).toHaveLength(1);
  });

  it('counts busy taps live and per hour on this weekday, once per member every 5 minutes', async () => {
    const a = await signUp('a@example.com');
    const b = await signUp('b@example.com');
    const tap = (t: string) => send('POST', '/v1/gyms/busy', { gym: { id: gym.id }, zone: 'Free weights' }, t);
    await tap(a);
    await tap(a);
    await tap(b);
    const crowd = (await get(`/v1/gyms/crowd?id=${encodeURIComponent(gym.id)}&tz=120`, a)).json() as {
      now: { zone: string; reports: number }[];
      forecast: { zone: string; hours: number[] }[];
    };
    expect(crowd.now).toEqual([{ zone: 'free weights', reports: 2 }]);
    expect(crowd.forecast[0]!.hours[12]).toBe(2); // 10:00 UTC = 12:00 at +2 h
    clock = new Date(clock.getTime() + 30 * 60_000);
    const later = await signUp('c@example.com');
    expect(((await get(`/v1/gyms/crowd?id=${encodeURIComponent(gym.id)}`, later)).json() as { now: unknown[] }).now).toEqual([]);
  });

  it('drops busy taps past 60 an hour per member', async () => {
    const a = await signUp('a@example.com');
    const tap = (zone: string) => send('POST', '/v1/gyms/busy', { gym: { id: gym.id }, zone }, a);
    for (let i = 0; i < 60; i++) expect((await tap(`zone ${i}`)).json()).toEqual({ saved: true });
    expect((await tap('zone 60')).json()).toEqual({ saved: false });
    // a repeat inside 5 minutes is not a new tap
    expect((await tap('zone 1')).json()).toEqual({ saved: true });
    expect(db.prepare('SELECT COUNT(*) AS n FROM gym_busy').get()).toEqual({ n: 60 });
  });

  it('scans a photo into known equipment ids and counts the scans', async () => {
    const a = await signUp('a@example.com');
    const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(200, 1)]).toString('base64');
    const catalog = [
      { id: 'bench', label: 'Bench' },
      { id: 'rack', label: 'Squat rack' },
    ];
    const res = await send('POST', '/v1/me/gym-scan', { photo: jpeg, catalog }, a);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ items: ['bench', 'rack'], remainingToday: 29 });
    const png = Buffer.alloc(200, 1).toString('base64');
    expect((await send('POST', '/v1/me/gym-scan', { photo: png, catalog }, a)).statusCode).toBe(400);
  });

  it('walk & film reads a batch of frames into per-frame ids and counts (#1171)', async () => {
    const a = await signUp('a@example.com');
    const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(200, 1)]).toString('base64');
    const catalog = [
      { id: 'bench', label: 'Bench' },
      { id: 'rack', label: 'Squat rack' },
    ];
    const res = await send('POST', '/v1/me/gym-walk', { frames: [jpeg, jpeg, jpeg], catalog }, a);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({
      frames: [[{ id: 'rack', count: 1 }], [{ id: 'bench', count: 3 }], [{ id: 'bench', count: 3 }]],
      remainingToday: 29,
    });
    const png = Buffer.alloc(200, 1).toString('base64');
    expect((await send('POST', '/v1/me/gym-walk', { frames: [jpeg, png], catalog }, a)).statusCode).toBe(400);
    expect((await send('POST', '/v1/me/gym-walk', { frames: Array(7).fill(jpeg), catalog }, a)).statusCode).toBe(400);
  });

  it('batches of one walk share a daily scan (#1180)', async () => {
    const a = await signUp('a@example.com');
    const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(200, 1)]).toString('base64');
    const catalog = [{ id: 'bench', label: 'Bench' }];
    const walk = async (walkId: string) =>
      ((await send('POST', '/v1/me/gym-walk', { walkId, frames: [jpeg], catalog }, a)).json() as { remainingToday: number }).remainingToday;
    const one = '3f2504e0-4f89-41d3-9a0c-0305e82c3301';
    const two = '3f2504e0-4f89-41d3-9a0c-0305e82c3302';
    expect([await walk(one), await walk(one), await walk(one), await walk(one), await walk(one), await walk(two)]).toEqual([29, 29, 29, 29, 28, 27]);
    expect((db.prepare('SELECT SUM(count) AS n FROM ai_daily_usage').get() as { n: number }).n).toBe(6);
  });

  it('cleanWalk keeps known ids, adds repeats, caps counts and pads missing frames (#1171)', () => {
    const catalog = [{ id: 'treadmill', label: 'Treadmill' }];
    expect(
      cleanWalk([{ items: [{ id: 'treadmill', count: 9 }, { id: 'treadmill', count: 9 }, { id: 'x', count: 1 }] }], 2, catalog),
    ).toEqual([[{ id: 'treadmill', count: 12 }], []]);
  });

  it('stores machines placed by a walk on a shared plan (#1171)', async () => {
    const a = await signUp('a@example.com');
    const layout = { ...plan('Machines'), machines: [{ id: 'm1', item: 'leg-press', at: { x: 0.7, y: 0.2 } }] };
    expect((await send('PUT', '/v1/gyms/maps', { gym, layout }, a)).statusCode).toBeLessThan(300);
    const bad = { ...layout, machines: [{ id: 'm1', item: 'leg-press', at: { x: 2, y: 0.2 } }] };
    expect((await send('PUT', '/v1/gyms/maps', { gym, layout: bad }, a)).statusCode).toBe(400);
  });

  it('parallel scans cannot pass the daily cap (#432)', async () => {
    const a = await signUp('a@example.com');
    const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(200, 1)]).toString('base64');
    const catalog = [{ id: 'bench', label: 'Bench' }];
    const userId = (db.prepare('SELECT id FROM users').get() as { id: string }).id;
    db.prepare("INSERT INTO gym_scan_usage (user_id, day, count) VALUES (?, '2026-10-07', 29)").run(userId);
    const res = await Promise.all([send('POST', '/v1/me/gym-scan', { photo: jpeg, catalog }, a), send('POST', '/v1/me/gym-scan', { photo: jpeg, catalog }, a)]);
    expect(res.map((r) => r.statusCode).sort()).toEqual([200, 429]);
    expect((db.prepare('SELECT count FROM gym_scan_usage').get() as { count: number }).count).toBe(30);
  });

  it('refuses objectionable zone names (#713) and counts one plan per member and place (#712)', async () => {
    const a = await signUp('a@example.com');
    const b = await signUp('b@example.com');
    const rude = { ...plan('Machines'), zones: plan('Machines').zones.map((z, i) => (i ? z : { ...z, name: 'shit corner' })) };
    expect((await send('PUT', '/v1/gyms/maps', { gym, layout: rude }, a)).json().error).toBe('objectionable_content');
    expect((await send('POST', '/v1/gyms/busy', { gym: { id: gym.id }, zone: 'shit corner' }, a)).json().error).toBe('objectionable_content');
    await send('PUT', '/v1/gyms/maps', { gym, layout: plan('Machines') }, a);
    // A plan stored before #712 under another id for the same place: only the latest counts.
    db.prepare("INSERT INTO gym_maps (user_id, gym_id, name, name_key, latitude, longitude, layout, updated_at) SELECT user_id, 'map:47.37801,8.53001', name, name_key, latitude, longitude, layout, '2026-01-01T00:00:00.000Z' FROM gym_maps").run();
    expect((await get(mapsUrl, b)).json().map).toMatchObject({ members: 1, agreement: null });
    clock = new Date(clock.getTime() + 1000);
    await send('PUT', '/v1/gyms/maps', { gym: { ...gym, id: 'map:47.37802,8.53002' }, layout: plan('Free weights') }, a);
    expect((db.prepare('SELECT gym_id FROM gym_maps').all() as { gym_id: string }[]).map((r) => r.gym_id)).toEqual(['map:47.37802,8.53002']);
  });
});
