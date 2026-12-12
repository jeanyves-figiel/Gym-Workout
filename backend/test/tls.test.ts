import { execFileSync } from 'node:child_process';
import { generateKeyPairSync } from 'node:crypto';
import { mkdtempSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { createServer, type IncomingMessage, type Server } from 'node:http';
import { connect as netConnect } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { connect as tlsConnect } from 'node:tls';
import { decodeProtectedHeader, flattenedVerify, importJWK, type FlattenedJWS, type JWK } from 'jose';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { buildApp, clientIp } from '../src/app.ts';
import { loadConfig } from '../src/config.ts';
import { openDb } from '../src/db.ts';
import { ConsoleMailer } from '../src/mailer.ts';
import { CertManager } from '../src/tls/certs.ts';
import { makeCsr } from '../src/tls/csr.ts';
import { startDirectTls } from '../src/tls/direct.ts';
import { parseProxyHeader } from '../src/tls/proxyProtocol.ts';

/** Post-quantum TLS in our own process (#1159): PROXY protocol, ACME issuance, direct TLS with ML-KEM. */
const tmp = () => mkdtempSync(join(tmpdir(), 'tls-'));
const openssl = (args: string[], cwd: string) => execFileSync('openssl', args, { cwd, stdio: ['ignore', 'pipe', 'pipe'] });

/** Test CA that signs CSRs with the openssl CLI (also proves our hand-built CSR is valid). */
const makeCa = () => {
  const dir = tmp();
  openssl(['req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-nodes', '-keyout', 'ca.key', '-out', 'ca.pem', '-days', '2', '-subj', '/CN=Test CA'], dir);
  let serial = 1;
  return {
    pem: readFileSync(join(dir, 'ca.pem'), 'utf8'),
    sign: (csrDer: Buffer, days = 90) => {
      writeFileSync(join(dir, 'req.der'), csrDer);
      openssl(['req', '-inform', 'DER', '-in', 'req.der', '-noout', '-verify'], dir);
      writeFileSync(join(dir, 'ext.cnf'), 'subjectAltName=@a\n[a]\n' + 'DNS.1=workout.example.test\n');
      openssl(['x509', '-req', '-inform', 'DER', '-in', 'req.der', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-set_serial', String(serial++), '-days', String(days), '-copy_extensions', 'copy', '-out', 'leaf.pem'], dir);
      return readFileSync(join(dir, 'leaf.pem'), 'utf8') + readFileSync(join(dir, 'ca.pem'), 'utf8');
    },
  };
};

describe('PROXY protocol header (#1159)', () => {
  it('reads v1 TCP4 / TCP6 / UNKNOWN and waits for the line end', () => {
    expect(parseProxyHeader(Buffer.from('PROXY TCP4 203.0.113.7 10.0.0.1 51234 443\r\nGET'))).toEqual({ address: '203.0.113.7', port: 51234, length: 43 });
    expect(parseProxyHeader(Buffer.from('PROXY TCP6 2001:db8::1 ::1 5 443\r\n'))?.address).toBe('2001:db8::1');
    expect(parseProxyHeader(Buffer.from('PROXY UNKNOWN\r\n'))).toEqual({ length: 15 });
    expect(parseProxyHeader(Buffer.from('PROXY TCP4 203.0'))).toBeUndefined();
    expect(parseProxyHeader(Buffer.from('PRO'))).toBeUndefined();
  });

  it('reads v2 IPv4, IPv6 and LOCAL', () => {
    const sig = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
    const v4 = Buffer.concat([sig, Buffer.from([0x21, 0x11, 0, 12, 198, 51, 100, 9, 10, 0, 0, 1, 0x1f, 0x90, 1, 0xbb]), Buffer.from([0x16])]);
    expect(parseProxyHeader(v4)).toEqual({ address: '198.51.100.9', port: 8080, length: 28 });
    const a6 = Buffer.alloc(36);
    a6.writeUInt16BE(0x2001, 0);
    a6.writeUInt16BE(0x0db8, 2);
    a6.writeUInt16BE(7, 14);
    a6.writeUInt16BE(4000, 32);
    const v6 = Buffer.concat([sig, Buffer.from([0x21, 0x21, 0, 36]), a6]);
    expect(parseProxyHeader(v6)).toEqual({ address: '2001:db8::7', port: 4000, length: 52 });
    expect(parseProxyHeader(Buffer.concat([sig, Buffer.from([0x20, 0x00, 0, 0])]))).toEqual({ length: 16 });
    expect(parseProxyHeader(v4.subarray(0, 20))).toBeUndefined();
  });

  it('refuses anything else (a client talking TLS or HTTP straight away)', () => {
    expect(() => parseProxyHeader(Buffer.from([0x16, 0x03, 0x01, 0x00]))).toThrow();
    expect(() => parseProxyHeader(Buffer.from('GET / HTTP/1.1\r\n'))).toThrow();
    expect(() => parseProxyHeader(Buffer.from('PROXY TCP4 1.2.3.4\r\n'))).toThrow();
  });
});

/** In-test ACME server (RFC 8555 subset) that checks JWS signatures and fetches the HTTP-01 answer. */
const mockAcme = (ca: ReturnType<typeof makeCa>, challenge: (token: string) => Promise<string | undefined>) => {
  let base = '';
  let n = 0;
  const accounts = new Map<string, JWK>();
  const order = { status: 'pending', validated: false, cert: '' };
  let thumbJwk: JWK | undefined;
  const stats = { badNonceSent: false, orders: 0 };
  const nonces = new Set<string>();
  const nonce = () => {
    const v = `n${++n}`;
    nonces.add(v);
    return v;
  };
  const server: Server = createServer(async (req: IncomingMessage, res) => {
    const send = (status: number, body: unknown, headers: Record<string, string> = {}) => {
      res.writeHead(status, { 'replay-nonce': nonce(), 'content-type': 'application/json', ...headers });
      res.end(typeof body === 'string' ? body : JSON.stringify(body));
    };
    const url = req.url!;
    if (url === '/dir') return send(200, { newNonce: `${base}/nonce`, newAccount: `${base}/acct`, newOrder: `${base}/order` });
    if (url === '/nonce') return send(200, '');
    const chunks: Buffer[] = [];
    for await (const c of req) chunks.push(c as Buffer);
    const jws = JSON.parse(Buffer.concat(chunks).toString()) as FlattenedJWS;
    const h = decodeProtectedHeader(jws) as { nonce: string; url: string; jwk?: JWK; kid?: string; alg: string };
    if (!stats.badNonceSent) {
      stats.badNonceSent = true;
      return send(400, { type: 'urn:ietf:params:acme:error:badNonce' });
    }
    if (!nonces.delete(h.nonce)) return send(400, { type: 'urn:ietf:params:acme:error:badNonce' });
    if (h.url !== `${base}${url}`) return send(400, { type: 'malformed', detail: 'url' });
    const jwk = h.jwk ?? accounts.get(h.kid!);
    if (!jwk || h.alg !== 'ES256') return send(401, { type: 'unauthorized' });
    const { payload } = await flattenedVerify(jws, await importJWK(jwk, 'ES256'));
    const body = payload.length ? JSON.parse(Buffer.from(payload).toString()) : undefined;
    if (url === '/acct') {
      expect(body).toEqual({ termsOfServiceAgreed: true });
      expect(jwk.d).toBeUndefined();
      accounts.set(`${base}/acct/1`, jwk);
      thumbJwk = jwk;
      return send(201, { status: 'valid' }, { location: `${base}/acct/1` });
    }
    if (url === '/order') {
      stats.orders++;
      order.status = 'pending';
      order.validated = false;
      return send(201, { status: 'pending', authorizations: [`${base}/authz/1`], finalize: `${base}/finalize` }, { location: `${base}/order/1` });
    }
    if (url === '/authz/1')
      return send(200, {
        status: order.validated ? 'valid' : 'pending',
        identifier: { type: 'dns', value: 'workout.example.test' },
        challenges: [
          { type: 'dns-01', url: `${base}/chall/dns`, token: 'nope', status: 'pending' },
          { type: 'http-01', url: `${base}/chall/1`, token: 'tok123', status: 'pending' },
        ],
      });
    if (url === '/chall/1') {
      const { calculateJwkThumbprint } = await import('jose');
      const got = await challenge('tok123');
      order.validated = got === `tok123.${await calculateJwkThumbprint(thumbJwk!, 'sha256')}`;
      if (order.validated) order.status = 'ready';
      return send(200, { status: order.validated ? 'valid' : 'invalid' });
    }
    if (url === '/order/1')
      return send(200, { status: order.status, authorizations: [`${base}/authz/1`], finalize: `${base}/finalize`, ...(order.cert ? { certificate: `${base}/cert/1` } : {}) });
    if (url === '/finalize') {
      order.cert = ca.sign(Buffer.from(body.csr, 'base64url'));
      order.status = 'valid';
      return send(200, { status: 'processing' });
    }
    if (url === '/cert/1') {
      res.writeHead(200, { 'replay-nonce': nonce(), 'content-type': 'application/pem-certificate-chain' });
      return res.end(order.cert);
    }
    send(404, { type: 'notFound' });
  });
  return {
    stats,
    listen: () =>
      new Promise<string>((ok) =>
        server.listen(0, '127.0.0.1', () => {
          base = `http://127.0.0.1:${(server.address() as { port: number }).port}`;
          ok(`${base}/dir`);
        }),
      ),
    close: () => new Promise<void>((ok) => server.close(() => ok())),
  };
};

describe('certificate issuance and direct TLS (#1159)', () => {
  const ca = makeCa();
  const dir = tmp();
  const config = loadConfig({ NODE_ENV: 'test', TLS_HOSTS: 'workout.example.test', TLS_DIR: dir });
  let clock = new Date();
  let certs: CertManager;
  const app = buildApp({
    config,
    db: openDb(':memory:'),
    mailer: new ConsoleMailer(() => {}),
    apple: async () => {
      throw new Error('unused');
    },
    acmeTokens: { get: (t: string) => certs?.tokens.get(t) } as ReadonlyMap<string, string>,
  });
  app.get('/test-ip', async (req) => ({ ip: clientIp(req), proto: req.protocol }));
  const acme = mockAcme(ca, async (t) => {
    const r = await app.inject({ method: 'GET', url: `/.well-known/acme-challenge/${t}` });
    return r.statusCode === 200 ? r.body : undefined;
  });
  const logs: string[] = [];
  let direct: Awaited<ReturnType<typeof startDirectTls>>;

  beforeAll(async () => {
    certs = new CertManager({ ...config.tls!, directory: await acme.listen(), log: (m) => logs.push(m), now: () => clock, pollMs: 0 });
    direct = await startDirectTls({ app, host: '127.0.0.1', port: 0, context: () => certs.context, proxyProtocol: true, log: () => {} });
  });
  afterAll(async () => {
    await direct.close();
    await app.close();
    await acme.close();
  });

  it('builds a CSR openssl accepts', () => {
    const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
    expect(() => ca.sign(makeCsr(['workout.example.test'], privateKey))).not.toThrow();
  });

  it('issues over HTTP-01, stores key + cert 0600, and skips renewal while valid', async () => {
    expect(certs.needsRenewal()).toBe(true);
    expect((await app.inject({ method: 'GET', url: '/.well-known/acme-challenge/tok123' })).statusCode).toBe(404);
    await certs.ensure();
    expect(acme.stats.badNonceSent).toBe(true);
    expect(certs.context).toBeDefined();
    expect(certs.needsRenewal()).toBe(false);
    expect(certs.tokens.size).toBe(0);
    for (const f of ['account.pem', 'key.pem', 'cert.pem']) expect(statSync(join(dir, f)).mode & 0o777).toBe(0o600);
    expect(logs.some((l) => l.includes('certificate for workout.example.test'))).toBe(true);
    // A restart reads the stored certificate instead of ordering another one.
    expect(new CertManager({ ...config.tls!, log: () => {} }).needsRenewal()).toBe(false);
    clock = new Date(clock.getTime() + 70 * 86_400_000);
    expect(certs.needsRenewal()).toBe(true);
    await certs.ensure();
    expect(acme.stats.orders).toBe(2);
  });

  const request = (proxyLine: string | undefined, groups: string, headers = '') =>
    new Promise<{ body: string; group?: string }>((resolve, reject) => {
      const raw = netConnect(direct.port(), '127.0.0.1', () => {
        if (proxyLine) raw.write(proxyLine);
        const s = tlsConnect({ socket: raw, servername: 'workout.example.test', ca: ca.pem, ecdhCurve: groups }, () => {
          const group = (s.getEphemeralKeyInfo() as { name?: string }).name;
          s.write(`GET /test-ip HTTP/1.1\r\nHost: workout.example.test\r\n${headers}Connection: close\r\n\r\n`);
          let data = '';
          s.on('data', (d) => (data += d));
          s.on('end', () => resolve({ body: data.slice(data.indexOf('\r\n\r\n') + 4), group }));
        });
        s.on('error', reject);
      });
      raw.on('error', reject);
    });

  it('negotiates hybrid X25519MLKEM768 and takes the client IP from the PROXY header only', async () => {
    const r = await request('PROXY TCP4 203.0.113.7 10.0.0.1 51234 443\r\n', 'X25519MLKEM768:X25519', 'Fly-Client-IP: 6.6.6.6\r\nX-Forwarded-For: 6.6.6.6\r\nX-Forwarded-Proto: http\r\n');
    expect(r.group).toBe('X25519MLKEM768');
    expect(JSON.parse(r.body)).toEqual({ ip: '203.0.113.7', proto: 'https' });
  });

  it('still serves classical-only clients (iOS before 26)', async () => {
    const r = await request('PROXY TCP4 203.0.113.8 10.0.0.1 1 443\r\n', 'X25519');
    expect(r.group).toBe('X25519');
    expect(JSON.parse(r.body).ip).toBe('203.0.113.8');
  });

  it('drops connections without a PROXY header', async () => {
    await expect(request(undefined, 'X25519MLKEM768')).rejects.toThrow();
  });

  it('redirects plain port-80 requests to https, but not health checks or challenges', async () => {
    const r = await app.inject({ method: 'GET', url: '/v1/me?x=1', headers: { host: 'workout.example.test', 'x-forwarded-proto': 'http' } });
    expect(r.statusCode).toBe(308);
    expect(r.headers.location).toBe('https://workout.example.test/v1/me?x=1');
    expect((await app.inject({ method: 'GET', url: '/healthz', headers: { 'x-forwarded-proto': 'http' } })).statusCode).toBe(200);
    // Fly's edge still terminating TLS (before the switch): forwarded https is served as before.
    expect((await app.inject({ method: 'GET', url: '/healthz', headers: { 'x-forwarded-proto': 'https' } })).statusCode).toBe(200);
  });
});
