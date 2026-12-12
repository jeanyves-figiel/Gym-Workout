import type { Socket } from 'node:net';

const V2_SIG = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
const V1_MAX = 107;

export type ProxyResult = { address?: string; port?: number };

/**
 * Parses a PROXY protocol v1 or v2 header at the start of `buf` (Fly `proxy_proto` handler, #1159).
 * Returns the client address and how many bytes the header took, `undefined` when more bytes are needed,
 * or throws when the bytes are not a PROXY header.
 */
export const parseProxyHeader = (buf: Buffer): (ProxyResult & { length: number }) | undefined => {
  if (buf.length >= 1 && buf[0] === 0x0d) {
    if (buf.length < 16) return V2_SIG.subarray(0, buf.length).equals(buf.subarray(0, Math.min(buf.length, 12))) ? undefined : bad();
    if (!buf.subarray(0, 12).equals(V2_SIG)) bad();
    const verCmd = buf[12]!;
    if (verCmd >> 4 !== 2) bad();
    const fam = buf[13]!;
    const len = buf.readUInt16BE(14);
    if (buf.length < 16 + len) return undefined;
    const a = buf.subarray(16, 16 + len);
    // LOCAL command (health checks from the proxy itself): no address.
    if ((verCmd & 0x0f) === 0) return { length: 16 + len };
    if (fam >> 4 === 1 && a.length >= 12) return { address: [...a.subarray(0, 4)].join('.'), port: a.readUInt16BE(8), length: 16 + len };
    if (fam >> 4 === 2 && a.length >= 36) {
      const parts: string[] = [];
      for (let i = 0; i < 16; i += 2) parts.push(a.readUInt16BE(i).toString(16));
      return { address: compactV6(parts.join(':')), port: a.readUInt16BE(32), length: 16 + len };
    }
    return { length: 16 + len };
  }
  const head = buf.subarray(0, Math.min(buf.length, 6)).toString('latin1');
  if (!'PROXY '.startsWith(head)) bad();
  const end = buf.indexOf('\r\n');
  if (end < 0) return buf.length > V1_MAX ? bad() : undefined;
  const f = buf.subarray(0, end).toString('latin1').split(' ');
  if (f[1] === 'UNKNOWN') return { length: end + 2 };
  if ((f[1] !== 'TCP4' && f[1] !== 'TCP6') || f.length !== 6) bad();
  return { address: f[2], port: Number(f[4]), length: end + 2 };
};

const bad = (): never => {
  throw new Error('not a PROXY protocol header');
};

const compactV6 = (full: string): string => {
  const v4 = /^0:0:0:0:0:ffff:([0-9a-f]+):([0-9a-f]+)$/.exec(full);
  if (v4) {
    const n = (parseInt(v4[1]!, 16) << 16) | parseInt(v4[2]!, 16);
    return [(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255].join('.');
  }
  return new URL(`http://[${full}]`).hostname.slice(1, -1);
};

/** Reads the PROXY header off a fresh socket, puts the bytes after it back, and resolves with the client. */
export const readProxyHeader = (socket: Socket, timeoutMs = 5000): Promise<ProxyResult> =>
  new Promise((resolve, reject) => {
    let buf = Buffer.alloc(0);
    const done = (err?: Error, r?: ProxyResult & { length: number }) => {
      clearTimeout(timer);
      socket.off('data', onData);
      socket.off('error', onErr);
      socket.off('end', onEnd);
      socket.pause();
      if (err) return reject(err);
      const rest = buf.subarray(r!.length);
      if (rest.length) socket.unshift(rest);
      resolve({ address: r!.address, port: r!.port });
    };
    const onData = (chunk: Buffer) => {
      buf = Buffer.concat([buf, chunk]);
      try {
        const r = parseProxyHeader(buf);
        if (r) done(undefined, r);
        else if (buf.length > 600) done(new Error('PROXY header too long'));
      } catch (e) {
        done(e as Error);
      }
    };
    const onErr = (e: Error) => done(e);
    const onEnd = () => done(new Error('closed before PROXY header'));
    const timer = setTimeout(() => done(new Error('PROXY header timeout')), timeoutMs);
    socket.on('data', onData);
    socket.on('error', onErr);
    socket.on('end', onEnd);
    socket.resume();
  });
