import { createServer as createHttpServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { createServer as createNetServer, type Server, type Socket } from 'node:net';
import { TLSSocket } from 'node:tls';
import type { FastifyInstance } from 'fastify';
import { readProxyHeader } from './proxyProtocol.ts';

/** Client address from the PROXY header, set on sockets this server terminated TLS for. */
export const kClientIp = Symbol.for('monkeyworkout.clientIp');

/** Headers only Fly's HTTP proxy may set: on a direct TLS connection the client wrote them, so they go. */
const PROXY_HEADERS = ['fly-client-ip', 'fly-forwarded-port', 'fly-forwarded-proto', 'fly-forwarded-ssl', 'x-forwarded-for', 'x-forwarded-proto', 'x-forwarded-host', 'x-forwarded-port', 'x-forwarded-ssl', 'x-real-ip', 'forwarded'];

export type DirectTlsOptions = {
  app: FastifyInstance;
  host: string;
  port: number;
  /** Current certificate; read per connection so renewals apply without a restart. */
  context: () => import('node:tls').SecureContext | undefined;
  /** Expect a PROXY protocol header first (Fly `proxy_proto` handler). */
  proxyProtocol: boolean;
  log: (m: string) => void;
  handshakeTimeoutMs?: number;
};

export type DirectTls = { server: Server; close: () => Promise<void>; port: () => number };

/**
 * TLS terminated in this process instead of at Fly's edge (#1159), so the key exchange is ours: hybrid
 * post-quantum X25519MLKEM768 first (`TLS_GROUPS`). Fly passes raw TCP through with a PROXY header carrying the
 * client address; requests then go into the same Fastify app as the plain port.
 */
export const startDirectTls = async (o: DirectTlsOptions): Promise<DirectTls> => {
  await o.app.ready();
  const http = createHttpServer({ keepAliveTimeout: 75_000, headersTimeout: 30_000, requestTimeout: 120_000 }, (req: IncomingMessage, res: ServerResponse) => {
    for (const h of PROXY_HEADERS) delete req.headers[h];
    o.app.routing(req, res);
  });
  const sockets = new Set<Socket>();
  const server = createNetServer({ pauseOnConnect: true }, async (raw) => {
    sockets.add(raw);
    raw.once('close', () => sockets.delete(raw));
    raw.on('error', () => raw.destroy());
    let ip = raw.remoteAddress;
    if (o.proxyProtocol) {
      try {
        ip = (await readProxyHeader(raw)).address ?? ip;
      } catch {
        raw.destroy();
        return;
      }
    }
    const ctx = o.context();
    if (!ctx) {
      raw.destroy();
      return;
    }
    const s = new TLSSocket(raw, {
      isServer: true,
      secureContext: ctx,
      SNICallback: (_name, cb) => cb(null, o.context() ?? ctx),
      ALPNProtocols: ['http/1.1'],
    });
    (s as unknown as Record<symbol, string | undefined>)[kClientIp] = ip;
    const t = setTimeout(() => s.destroy(), o.handshakeTimeoutMs ?? 10_000);
    s.once('secure', () => {
      clearTimeout(t);
      http.emit('connection', s);
    });
    s.on('error', () => {
      clearTimeout(t);
      s.destroy();
    });
    raw.resume();
  });
  await new Promise<void>((ok, fail) => {
    server.once('error', fail);
    server.listen(o.port, o.host, () => ok());
  });
  o.log(`tls: direct TLS on ${o.host}:${(server.address() as { port: number }).port}${o.proxyProtocol ? ' (PROXY protocol)' : ''}`);
  return {
    server,
    port: () => (server.address() as { port: number }).port,
    close: async () => {
      await new Promise<void>((done) => server.close(() => done()));
      http.closeAllConnections();
      for (const s of sockets) s.destroy();
    },
  };
};
