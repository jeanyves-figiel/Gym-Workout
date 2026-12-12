import { createPrivateKey, generateKeyPairSync, type KeyObject, X509Certificate } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { createSecureContext, type SecureContext } from 'node:tls';
import { AcmeClient, type AcmeOptions } from './acme.ts';
import { makeCsr } from './csr.ts';

/**
 * Key exchange groups, most preferred first (#1159): hybrid post-quantum X25519MLKEM768 (OpenSSL 3.5, Node 24),
 * then classical groups for clients that don't offer it (iOS < 26, older tools).
 */
export const TLS_GROUPS = 'X25519MLKEM768:X25519:P-256:P-384';

export type CertOptions = {
  hosts: string[];
  /** On the volume: account.pem, key.pem, cert.pem. */
  dir: string;
  directory: string;
  /** Renew when fewer days than this are left (Let's Encrypt certificates last 90 days or less). */
  renewDays?: number;
  log: (m: string) => void;
  now?: () => Date;
  fetch?: AcmeOptions['fetch'];
  pollMs?: number;
};

type Current = { notAfter: Date; hosts: string[]; context: SecureContext };

const writePrivate = (path: string, data: string) => {
  writeFileSync(`${path}.tmp`, data, { mode: 0o600 });
  chmodSync(`${path}.tmp`, 0o600);
  renameSync(`${path}.tmp`, path);
};

export const contextFor = (cert: string, key: string): SecureContext =>
  createSecureContext({ cert, key, ecdhCurve: TLS_GROUPS, minVersion: 'TLSv1.2' });

/** Server certificate from Let's Encrypt (HTTP-01), kept on the volume and renewed in the background (#1159). */
export class CertManager {
  /** HTTP-01 tokens being validated: token → key authorization. */
  readonly tokens = new Map<string, string>();
  private current?: Current;
  private running?: Promise<void>;
  private timer?: NodeJS.Timeout;
  private readonly changed: (() => void)[] = [];
  private readonly now: () => Date;
  private readonly o: CertOptions;

  constructor(o: CertOptions) {
    this.o = o;
    this.now = o.now ?? (() => new Date());
    mkdirSync(o.dir, { recursive: true, mode: 0o700 });
    this.load();
  }

  /** The certificate to serve, if there is one yet. */
  get context(): SecureContext | undefined {
    return this.current?.context;
  }

  get notAfter(): Date | undefined {
    return this.current?.notAfter;
  }

  onChange(f: () => void) {
    this.changed.push(f);
  }

  private load() {
    const certPath = join(this.o.dir, 'cert.pem');
    const keyPath = join(this.o.dir, 'key.pem');
    if (!existsSync(certPath) || !existsSync(keyPath)) return;
    try {
      const cert = readFileSync(certPath, 'utf8');
      const key = readFileSync(keyPath, 'utf8');
      const x = new X509Certificate(cert);
      const hosts = (x.subjectAltName ?? '')
        .split(',')
        .map((s) => s.trim())
        .filter((s) => s.startsWith('DNS:'))
        .map((s) => s.slice(4));
      this.current = { notAfter: new Date(x.validTo), hosts, context: contextFor(cert, key) };
    } catch (e) {
      this.o.log(`tls: stored certificate unreadable, will issue a new one (${(e as Error).message})`);
    }
  }

  /** True when the stored certificate is missing, near expiry or doesn't cover every host. */
  needsRenewal(): boolean {
    const c = this.current;
    if (!c) return true;
    if (this.o.hosts.some((h) => !c.hosts.includes(h))) return true;
    return c.notAfter.getTime() - this.now().getTime() < (this.o.renewDays ?? 30) * 86_400_000;
  }

  private accountKey(): KeyObject {
    const path = join(this.o.dir, 'account.pem');
    if (existsSync(path)) return createPrivateKey(readFileSync(path, 'utf8'));
    const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
    writePrivate(path, privateKey.export({ type: 'pkcs8', format: 'pem' }) as string);
    return privateKey;
  }

  /** Issues or renews when needed. Concurrent calls share one run. */
  ensure(): Promise<void> {
    if (!this.needsRenewal()) return Promise.resolve();
    this.running ??= this.issue().finally(() => (this.running = undefined));
    return this.running;
  }

  private async issue() {
    const acme = new AcmeClient({
      directory: this.o.directory,
      accountKey: this.accountKey(),
      fetch: this.o.fetch,
      pollMs: this.o.pollMs,
      publish: (t, v) => (v === undefined ? this.tokens.delete(t) : this.tokens.set(t, v)),
    });
    const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
    const chain = await acme.issue(this.o.hosts, makeCsr(this.o.hosts, privateKey));
    const keyPem = privateKey.export({ type: 'pkcs8', format: 'pem' }) as string;
    contextFor(chain, keyPem); // refuse a chain that doesn't match the key before it replaces a working one
    writePrivate(join(this.o.dir, 'key.pem'), keyPem);
    writePrivate(join(this.o.dir, 'cert.pem'), chain);
    this.load();
    this.o.log(`tls: certificate for ${this.o.hosts.join(', ')} valid until ${this.current?.notAfter.toISOString()}`);
    for (const f of this.changed) f();
  }

  /** Checks now, then every 12 h (1 h after a failure, inside Let's Encrypt's failed-validation limit). */
  start() {
    const run = () =>
      this.ensure().then(
        () => schedule(12 * 3_600_000),
        (e: Error) => {
          this.o.log(`tls: certificate renewal failed: ${e.message}`);
          schedule(3_600_000);
        },
      );
    const schedule = (ms: number) => {
      this.timer = setTimeout(run, ms);
      this.timer.unref();
    };
    void run();
  }

  stop() {
    clearTimeout(this.timer);
  }
}
