import { createPublicKey, type KeyObject } from 'node:crypto';
import { calculateJwkThumbprint, exportJWK, FlattenedSign, type JWK } from 'jose';

/** Let's Encrypt production directory. */
export const LETS_ENCRYPT = 'https://acme-v02.api.letsencrypt.org/directory';

type Fetch = (input: string, init?: RequestInit) => Promise<Response>;
type Directory = { newNonce: string; newAccount: string; newOrder: string };
type Order = { status: string; authorizations: string[]; finalize: string; certificate?: string; error?: unknown };
type Challenge = { type: string; url: string; token: string; status: string };
type Authz = { status: string; identifier: { value: string }; challenges: Challenge[] };

export type AcmeOptions = {
  directory: string;
  /** EC P-256 account key (kept on the volume so the account is reused). */
  accountKey: KeyObject;
  /** HTTP-01: publish `keyAuth` at /.well-known/acme-challenge/<token>; `undefined` removes it. */
  publish: (token: string, keyAuth: string | undefined) => void;
  fetch?: Fetch;
  /** Wait between status polls (tests use 0). */
  pollMs?: number;
  /** Give up on a pending authorization or order after this many polls. */
  maxPolls?: number;
};

const b64u = (b: Buffer | string) => Buffer.from(b).toString('base64url');

/**
 * Minimal RFC 8555 client (#1159): one account, HTTP-01 only, ES256. Enough for Let's Encrypt to issue our
 * server certificate without a new npm dependency.
 */
export class AcmeClient {
  private dir?: Directory;
  private nonce?: string;
  private kid?: string;
  private jwk?: JWK;
  private readonly fetch: Fetch;
  private readonly o: AcmeOptions;

  constructor(o: AcmeOptions) {
    this.o = o;
    this.fetch = o.fetch ?? ((u, i) => globalThis.fetch(u, i));
  }

  private async directory(): Promise<Directory> {
    if (this.dir) return this.dir;
    const r = await this.fetch(this.o.directory);
    if (!r.ok) throw new Error(`ACME directory ${r.status}`);
    return (this.dir = (await r.json()) as Directory);
  }

  private async freshNonce(): Promise<string> {
    if (this.nonce) {
      const n = this.nonce;
      this.nonce = undefined;
      return n;
    }
    const r = await this.fetch((await this.directory()).newNonce, { method: 'HEAD' });
    const n = r.headers.get('replay-nonce');
    if (!n) throw new Error('ACME: no nonce');
    return n;
  }

  /** Signed POST; `payload` undefined = POST-as-GET. Retries once on badNonce. */
  async post(url: string, payload: unknown, retry = true): Promise<Response> {
    this.jwk ??= await exportJWK(createPublicKey(this.o.accountKey));
    const header: Record<string, unknown> = { alg: 'ES256', nonce: await this.freshNonce(), url };
    if (this.kid) header.kid = this.kid;
    else header.jwk = this.jwk;
    const body = payload === undefined ? new Uint8Array() : new TextEncoder().encode(JSON.stringify(payload));
    const jws = await new FlattenedSign(body).setProtectedHeader(header).sign(this.o.accountKey);
    const r = await this.fetch(url, { method: 'POST', headers: { 'content-type': 'application/jose+json' }, body: JSON.stringify(jws) });
    const n = r.headers.get('replay-nonce');
    if (n) this.nonce = n;
    if (!r.ok) {
      const text = await r.text();
      if (retry && r.status === 400 && text.includes('badNonce')) return this.post(url, payload, false);
      throw new Error(`ACME ${new URL(url).pathname} ${r.status}: ${text.slice(0, 300)}`);
    }
    return r;
  }

  private async json<T>(url: string, payload?: unknown): Promise<{ body: T; location: string | null }> {
    const r = await this.post(url, payload);
    return { body: (await r.json()) as T, location: r.headers.get('location') };
  }

  private async account(): Promise<void> {
    if (this.kid) return;
    const r = await this.post((await this.directory()).newAccount, { termsOfServiceAgreed: true });
    this.kid = r.headers.get('location') ?? undefined;
    if (!this.kid) throw new Error('ACME: account has no URL');
  }

  private async poll<T extends { status: string }>(url: string, done: (s: string) => boolean): Promise<T> {
    for (let i = 0; i < (this.o.maxPolls ?? 30); i++) {
      const { body } = await this.json<T>(url);
      if (done(body.status)) return body;
      if (body.status === 'invalid') throw new Error(`ACME ${url} invalid: ${JSON.stringify(body).slice(0, 300)}`);
      await new Promise((go) => setTimeout(go, this.o.pollMs ?? 2000));
    }
    throw new Error(`ACME ${url} still pending`);
  }

  /** Issues a certificate for `hosts` from `csrDer`; returns the PEM chain (leaf first). */
  async issue(hosts: string[], csrDer: Buffer): Promise<string> {
    await this.account();
    const thumb = await calculateJwkThumbprint(this.jwk!, 'sha256');
    const { body: order, location } = await this.json<Order>((await this.directory()).newOrder, {
      identifiers: hosts.map((value) => ({ type: 'dns', value })),
    });
    if (!location) throw new Error('ACME: order has no URL');
    const tokens: string[] = [];
    try {
      for (const a of order.authorizations) {
        const { body: authz } = await this.json<Authz>(a);
        if (authz.status === 'valid') continue;
        const ch = authz.challenges.find((c) => c.type === 'http-01');
        if (!ch) throw new Error(`ACME: no http-01 challenge for ${authz.identifier.value}`);
        this.o.publish(ch.token, `${ch.token}.${thumb}`);
        tokens.push(ch.token);
        await this.post(ch.url, {});
        await this.poll<Authz>(a, (s) => s === 'valid');
      }
      await this.poll<Order>(location, (s) => s === 'ready' || s === 'valid');
      await this.post(order.finalize, { csr: b64u(csrDer) });
      const done = await this.poll<Order>(location, (s) => s === 'valid');
      if (!done.certificate) throw new Error('ACME: valid order without certificate');
      return await (await this.post(done.certificate, undefined)).text();
    } finally {
      for (const t of tokens) this.o.publish(t, undefined);
    }
  }
}
