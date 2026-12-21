import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { Fetch } from '../appleTokens.ts';
import { ApiError } from '../errors.ts';

/**
 * Piste map (#1132) and trails (#1133): ski pistes and lifts (`piste:type=downhill`, `aerialway=*`), cross-country
 * trails (`piste:type=nordic`), hiking paths by SAC scale (`sac_scale`) and MTB trails (`mtb:scale`) from OpenStreetMap
 * (ODbL), for the iPhone's sport session map. The app asks for the box around a day's track only after the member said yes; this server
 * asks Overpass on its behalf so the member's IP never reaches a third party, and serves the same 0.1° tiles to
 * everyone from a cache (Overpass asks for light use). Nothing about the request is stored.
 *
 * `GET /v1/me/pistes?s=&w=&n=&e=&kind=downhill|nordic|hike|mtb` → `{pistes: [{name?, ref?, difficulty?, pts}], lifts: [{name?, kind, pts}], attribution}`,
 * `pts` = flat `[lat, lon, …]` with 5 decimals.
 */

export const OVERPASS_URL = 'https://overpass-api.de/api/interpreter';
const TILE = 0.1;
/** Biggest box served: a resort, not a region (2 × 2 tiles of about 11 km). */
const MAX_TILES = 4;
const TTL_MS = 7 * 24 * 3600 * 1000;
/** Cached tiles are kept as JSON up to this many characters in all (#1181): the server has 256 MB. */
const CACHE_CHARS = 16_000_000;
/** An area with nothing on it may be Overpass's data lagging: asked again after a day. */
const EMPTY_TTL_MS = 24 * 3600 * 1000;

export type PisteLine = { name?: string; ref?: string; difficulty?: string; pts: number[] };
export type LiftLine = { name?: string; kind: string; pts: number[] };
type Tile = { pistes: PisteLine[]; lifts: LiftLine[] };

const query = z.object({
  s: z.coerce.number().min(-90).max(90),
  w: z.coerce.number().min(-180).max(180),
  n: z.coerce.number().min(-90).max(90),
  e: z.coerce.number().min(-180).max(180),
  kind: z.enum(['downhill', 'nordic', 'hike', 'mtb']).default('downhill'),
});

export type TrailKind = 'downhill' | 'nordic' | 'hike' | 'mtb';

/** Overpass filter per kind; lifts only matter on a ski day. */
const FILTERS: Record<TrailKind, string[]> = {
  downhill: ['way["piste:type"="downhill"]', 'way["aerialway"]'],
  nordic: ['way["piste:type"="nordic"]'],
  hike: ['way["sac_scale"]'],
  mtb: ['way["mtb:scale"]'],
};

const SAC: Record<string, string> = {
  hiking: 'T1', mountain_hiking: 'T2', demanding_mountain_hiking: 'T3',
  alpine_hiking: 'T4', demanding_alpine_hiking: 'T5', difficult_alpine_hiking: 'T6',
};

const DIFFICULTIES = new Set(['novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride', 'extreme']);
const text = (v: unknown, max = 60) => (typeof v === 'string' && v.trim() ? v.trim().slice(0, max) : undefined);
const round = (v: number) => Math.round(v * 1e5) / 1e5;

/** Overpass `out geom` ways → compact pistes and lifts. Unknown shapes are skipped, never trusted. */
export const parseOverpass = (json: unknown, kind: TrailKind = 'downhill'): { pistes: PisteLine[]; lifts: LiftLine[] } => {
  const pistes: PisteLine[] = [];
  const lifts: LiftLine[] = [];
  const elements = (json as { elements?: unknown })?.elements;
  if (!Array.isArray(elements)) return { pistes, lifts };
  for (const el of elements) {
    const tags = (el as { tags?: Record<string, unknown> }).tags ?? {};
    const geom = (el as { geometry?: unknown }).geometry;
    if (!Array.isArray(geom) || geom.length < 2) continue;
    const pts: number[] = [];
    for (const g of geom) {
      const { lat, lon } = g as { lat?: unknown; lon?: unknown };
      if (typeof lat === 'number' && typeof lon === 'number') pts.push(round(lat), round(lon));
    }
    if (pts.length < 4) continue;
    const name = text(tags.name) ?? text(tags['piste:name']);
    if (kind === 'hike' && typeof tags.sac_scale === 'string') {
      pistes.push({ name, difficulty: SAC[tags.sac_scale], pts });
    } else if (kind === 'mtb' && typeof tags['mtb:scale'] === 'string') {
      const m = /^([0-6])/.exec(tags['mtb:scale']);
      pistes.push({ name, difficulty: m ? `S${m[1]}` : undefined, pts });
    } else if (kind === 'nordic' && tags['piste:type'] === 'nordic') {
      const d = text(tags['piste:difficulty'], 20);
      pistes.push({ name, ref: text(tags['piste:ref'] ?? tags.ref, 10), difficulty: d && DIFFICULTIES.has(d) ? d : undefined, pts });
    } else if (kind !== 'downhill') {
      continue;
    } else if (tags['piste:type'] === 'downhill') {
      const d = text(tags['piste:difficulty'], 20);
      pistes.push({ name, ref: text(tags['piste:ref'] ?? tags.ref, 10), difficulty: d && DIFFICULTIES.has(d) ? d : undefined, pts });
    } else if (typeof tags.aerialway === 'string' && !['station', 'pylon', 'goods', 'zip_line'].includes(tags.aerialway)) {
      lifts.push({ name, kind: tags.aerialway.slice(0, 20), pts });
    }
  }
  return { pistes, lifts };
};

/** A whole answer: Overpass sends 200 with a `remark` and missing elements when it ran out of time or memory. */
export const isComplete = (json: unknown): boolean => {
  const j = json as { elements?: unknown; remark?: unknown } | null;
  return !!j && Array.isArray(j.elements) && !(typeof j.remark === 'string' && /error|timed out|out of memory/i.test(j.remark));
};

export const pisteRoutes = (r: FastifyInstance, fetch: Fetch, now: () => Date = () => new Date(), cacheChars = CACHE_CHARS) => {
  const cache = new Map<string, { json: string; empty: boolean; at: number }>();
  let chars = 0;
  const drop = (key: string) => {
    chars -= cache.get(key)?.json.length ?? 0;
    cache.delete(key);
  };

  const tile = async (lat: number, lon: number, kind: TrailKind): Promise<Tile> => {
    const key = `${kind}:${lat.toFixed(1)},${lon.toFixed(1)}`;
    const hit = cache.get(key);
    if (hit && now().getTime() - hit.at < (hit.empty ? EMPTY_TTL_MS : TTL_MS)) return JSON.parse(hit.json) as Tile;
    const box = `${lat.toFixed(1)},${lon.toFixed(1)},${(lat + TILE).toFixed(1)},${(lon + TILE).toFixed(1)}`;
    const q = `[out:json][timeout:25];(${FILTERS[kind].map((f) => `${f}(${box});`).join('')});out geom tags;`;
    let res: Response;
    try {
      res = await fetch(OVERPASS_URL, {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded', 'user-agent': 'MonkeyWorkout piste map' },
        body: `data=${encodeURIComponent(q)}`,
        signal: AbortSignal.timeout(30_000),
      });
    } catch {
      throw new ApiError(502, 'map_unavailable', 'The piste map could not be loaded. Try again later.');
    }
    if (!res.ok) throw new ApiError(502, 'map_unavailable', 'The piste map could not be loaded. Try again later.');
    const answer: unknown = await res.json().catch(() => null);
    if (!isComplete(answer)) throw new ApiError(502, 'map_unavailable', 'The piste map could not be loaded. Try again later.');
    const t: Tile = parseOverpass(answer, kind);
    const json = JSON.stringify(t);
    drop(key);
    cache.set(key, { json, empty: !t.pistes.length && !t.lifts.length, at: now().getTime() });
    chars += json.length;
    while (chars > cacheChars) drop(cache.keys().next().value as string);
    return t;
  };

  r.get('/me/pistes', { config: { rateLimit: { max: 20, timeWindow: '1 minute' } } }, async (req) => {
    const q = query.safeParse(req.query);
    if (!q.success || q.data.n < q.data.s || q.data.e < q.data.w) throw new ApiError(400, 'invalid_request', 'Give the box as s, w, n, e.');
    const s0 = Math.floor(q.data.s / TILE) * TILE;
    const w0 = Math.floor(q.data.w / TILE) * TILE;
    const rows = Math.floor(q.data.n / TILE) - Math.floor(q.data.s / TILE) + 1;
    const cols = Math.floor(q.data.e / TILE) - Math.floor(q.data.w / TILE) + 1;
    if (rows * cols > MAX_TILES) throw new ApiError(400, 'too_large', 'Pick a smaller area: one resort at a time.');
    const tiles: Tile[] = [];
    for (let i = 0; i < rows; i++) for (let j = 0; j < cols; j++) tiles.push(await tile(s0 + i * TILE, w0 + j * TILE, q.data.kind));
    // A way crossing a tile edge comes back from both tiles: keep it once.
    const seen = new Set<string>();
    const once = <T extends { pts: number[] }>(l: T) => {
      const k = l.pts.slice(0, 4).join(',') + '|' + l.pts.length;
      if (seen.has(k)) return false;
      seen.add(k);
      return true;
    };
    return {
      pistes: tiles.flatMap((t) => t.pistes).filter(once),
      lifts: tiles.flatMap((t) => t.lifts).filter(once),
      attribution: '© OpenStreetMap contributors (ODbL)',
    };
  });
};
