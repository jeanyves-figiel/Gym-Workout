import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { GymScanModel, GymWalkModel } from '../coach/gymScan.ts';
import type { DB } from '../db.ts';
import { ApiError } from '../errors.ts';
import { inFlight, refundAiCall, refundGlobal, reserveAiCall, reserveGlobal, trustedAccount } from '../quota.ts';

const MAX_PHOTO = 1_500_000;

const catalog = z
  .array(z.object({ id: z.string().regex(/^[a-z0-9-]{1,32}$/), label: z.string().trim().min(1).max(60) }))
  .min(1)
  .max(150);

const MAX_FRAME = 400_000;
/** Batches of one walk that share a daily scan (#1180): a whole gym takes a few scans, not the day's 30. */
export const WALK_BATCHES_PER_SCAN = 4;
const walkBody = z.object({
  /** One id per walk; batches of the same walk share daily scans. Apps before build 118 send none: one scan each. */
  walkId: z.string().uuid().optional(),
  /** Up to 6 JPEG frames, base64, each ≤ 400 KB. */
  frames: z.array(z.string().min(100).max(Math.ceil((MAX_FRAME * 4) / 3) + 4)).min(1).max(6),
  catalog,
});

const body = z.object({
  /** JPEG, base64. */
  photo: z.string().min(100).max(Math.ceil((MAX_PHOTO * 4) / 3) + 4),
  catalog,
});

/**
 * Gym scan (#406): POST /v1/me/gym-scan with one photo of an area; answers the equipment ids seen on it. Pro once
 * subscriptions are enforced; daily cap per member bounds the spend.
 */
export const gymScanRoutes = (
  r: FastifyInstance,
  db: DB,
  now: () => Date,
  scan: GymScanModel | undefined,
  dailyLimit: number,
  hasAccess: (userId: string) => boolean,
  globalLimit: number,
  walk?: GymWalkModel,
) => {
  const busy = inFlight(2);
  /** Batches left on the last scan each member's walk took. In memory: a restart only costs that walk one more scan. */
  const paid = new Map<string, { walkId: string; left: number }>();

  r.post('/me/gym-scan', { bodyLimit: 2_200_000 }, async (req) => {
    if (!scan) throw new ApiError(503, 'scan_unavailable', 'Gym scan is not available right now.');
    if (!hasAccess(req.userId!)) throw new ApiError(402, 'pro_required', 'Gym scan is part of MonkeyWorkout Pro.');
    if (!trustedAccount(db, req.userId!, now()))
      throw new ApiError(403, 'verification_required', 'Verify your email to scan, or try again tomorrow.');
    const b = body.parse(req.body);
    const jpeg = Buffer.from(b.photo, 'base64');
    if (jpeg.length > MAX_PHOTO || jpeg[0] !== 0xff || jpeg[1] !== 0xd8) throw new ApiError(400, 'bad_photo', 'Send one JPEG photo up to 1.5 MB.');
    const day = now().toISOString().slice(0, 10);
    if (!busy.enter(req.userId!)) throw new ApiError(429, 'busy', 'Still reading your last photos.');
    let items: string[];
    let count: number | undefined;
    try {
      const slot = reserveAiCall(db, 'gym_scan_usage', req.userId!, day, dailyLimit, globalLimit);
      if (slot === 'member') throw new ApiError(429, 'daily_limit', `That's ${dailyLimit} scans today. Scan more tomorrow!`);
      if (slot === 'all') throw new ApiError(429, 'daily_limit', 'Scanning is very busy today. Try again tomorrow!');
      count = slot;
      try {
        items = await scan(jpeg, b.catalog);
      } catch (e) {
        refundAiCall(db, 'gym_scan_usage', req.userId!, day);
        req.log.warn(`gym scan failed: ${(e as Error).message}`);
        throw new ApiError(502, 'scan_failed', "Couldn't read that photo. Try again in a moment.");
      }
    } finally {
      busy.leave(req.userId!);
    }
    return { items, remainingToday: Math.max(0, dailyLimit - count) };
  });

  /**
   * Walk & film (#1171): a batch of up to 6 frames filmed while walking; answers per frame the equipment ids and
   * counts. `WALK_BATCHES_PER_SCAN` batches of one walk = one scan off the same daily count; each still counts for the
   * global daily limit and the US$ budget.
   */
  r.post('/me/gym-walk', { bodyLimit: 3_400_000 }, async (req) => {
    if (!walk) throw new ApiError(503, 'scan_unavailable', 'Gym scan is not available right now.');
    if (!hasAccess(req.userId!)) throw new ApiError(402, 'pro_required', 'Gym scan is part of MonkeyWorkout Pro.');
    if (!trustedAccount(db, req.userId!, now()))
      throw new ApiError(403, 'verification_required', 'Verify your email to scan, or try again tomorrow.');
    const b = walkBody.parse(req.body);
    const jpegs = b.frames.map((f) => Buffer.from(f, 'base64'));
    if (jpegs.some((j) => j.length > MAX_FRAME || j[0] !== 0xff || j[1] !== 0xd8))
      throw new ApiError(400, 'bad_photo', 'Send JPEG frames up to 400 KB each.');
    const day = now().toISOString().slice(0, 10);
    if (!busy.enter(req.userId!)) throw new ApiError(429, 'busy', 'Still reading your last photos.');
    let frames: { id: string; count: number }[][];
    let count: number;
    try {
      const left = paid.get(req.userId!);
      const shared = !!b.walkId && left?.walkId === b.walkId && left.left > 0;
      if (shared) {
        if (!reserveGlobal(db, day, globalLimit)) throw new ApiError(429, 'daily_limit', 'Scanning is very busy today. Try again tomorrow!');
        left!.left -= 1;
        count = (db.prepare('SELECT count FROM gym_scan_usage WHERE user_id = ? AND day = ?').get(req.userId!, day) as { count: number } | undefined)?.count ?? 0;
      } else {
        const slot = reserveAiCall(db, 'gym_scan_usage', req.userId!, day, dailyLimit, globalLimit);
        if (slot === 'member') throw new ApiError(429, 'daily_limit', `That's ${dailyLimit} scans today. Scan more tomorrow!`);
        if (slot === 'all') throw new ApiError(429, 'daily_limit', 'Scanning is very busy today. Try again tomorrow!');
        count = slot;
      }
      try {
        frames = await walk(jpegs, b.catalog);
        if (!shared && b.walkId) {
          paid.delete(req.userId!);
          paid.set(req.userId!, { walkId: b.walkId, left: WALK_BATCHES_PER_SCAN - 1 });
          while (paid.size > 1000) paid.delete(paid.keys().next().value as string);
        }
      } catch (e) {
        if (shared) {
          left!.left += 1;
          refundGlobal(db, day);
        } else refundAiCall(db, 'gym_scan_usage', req.userId!, day);
        req.log.warn(`gym walk failed: ${(e as Error).message}`);
        throw new ApiError(502, 'scan_failed', "Couldn't read those frames. Keep walking, we'll try the next ones.");
      }
    } finally {
      busy.leave(req.userId!);
    }
    return { frames, remainingToday: Math.max(0, dailyLimit - count) };
  });
};
