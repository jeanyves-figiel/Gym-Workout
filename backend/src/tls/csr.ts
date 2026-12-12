import { createPublicKey, sign, type KeyObject } from 'node:crypto';
import { bits, ctx, int, octets, oid, seq, set, tlv, utf8 } from './der.ts';

/**
 * PKCS#10 request for `hosts` (first one is the subject CN), every host in subjectAltName, signed ECDSA-SHA256
 * with an EC P-256 key. Node has no CSR API and the ACME client stays dependency-free (#1159).
 */
export const makeCsr = (hosts: string[], key: KeyObject): Buffer => {
  if (!hosts.length) throw new Error('CSR needs at least one host');
  const spki = createPublicKey(key).export({ type: 'spki', format: 'der' });
  const subject = seq(set(seq(oid('2.5.4.3'), utf8(hosts[0]!))));
  const san = seq(...hosts.map((h) => tlv(0x82, Buffer.from(h, 'ascii'))));
  const extReq = seq(oid('1.2.840.113549.1.9.14'), set(seq(seq(oid('2.5.29.17'), octets(san)))));
  const info = seq(int(0), subject, spki, ctx(0, extReq));
  const sig = sign('sha256', info, key); // DER ECDSA-Sig-Value
  return seq(info, seq(oid('1.2.840.10045.4.3.2')), bits(sig));
};
