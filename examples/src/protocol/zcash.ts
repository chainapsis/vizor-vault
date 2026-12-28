/**
 * ZIP 316 UFVK decoding (Bech32m + F4Jumble), BIP32 non-hardened transparent
 * key derivation (external child 0/0), P2PKH Base58Check address encoding,
 * and low-S secp256k1 ECDSA verification for `vv-account` PQ key bindings.
 */

import { secp256k1 } from '@noble/curves/secp256k1';
import { blake2b } from '@noble/hashes/blake2b';
import { hmac } from '@noble/hashes/hmac';
import { ripemd160 } from '@noble/hashes/ripemd160';
import { sha256 } from '@noble/hashes/sha256';
import { sha512 } from '@noble/hashes/sha512';

const BECH32_CHARSET = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
const BECH32M_CONST = 0x2bc830a3;
const BASE58_ALPHABET = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';

function bech32Polymod(values: number[]): number {
  const GEN = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  let chk = 1;
  for (const v of values) {
    const b = chk >>> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (let i = 0; i < 5; i++) {
      if (((b >>> i) & 1) !== 0) chk ^= GEN[i];
    }
  }
  return chk >>> 0;
}

function bech32HrpExpand(hrp: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < hrp.length; i++) out.push(hrp.charCodeAt(i) >>> 5);
  out.push(0);
  for (let i = 0; i < hrp.length; i++) out.push(hrp.charCodeAt(i) & 31);
  return out;
}

function convertBits(data: number[], fromBits: number, toBits: number, pad: boolean): Uint8Array {
  let acc = 0;
  let bits = 0;
  const maxv = (1 << toBits) - 1;
  const out: number[] = [];
  for (const value of data) {
    if (value < 0 || value >>> fromBits !== 0) throw new Error('Invalid bit group');
    acc = (acc << fromBits) | value;
    bits += fromBits;
    while (bits >= toBits) {
      bits -= toBits;
      out.push((acc >>> bits) & maxv);
    }
  }
  if (pad) {
    if (bits > 0) out.push((acc << (toBits - bits)) & maxv);
  } else if (bits >= fromBits || ((acc << (toBits - bits)) & maxv) !== 0) {
    throw new Error('Invalid Bech32m padding');
  }
  return new Uint8Array(out);
}

export function decodeBech32m(encoded: string): { hrp: string; data: Uint8Array } {
  const lower = encoded.toLowerCase();
  if (encoded !== lower && encoded !== encoded.toUpperCase()) {
    throw new Error('Mixed-case Bech32m string');
  }
  const pos = lower.lastIndexOf('1');
  if (pos < 1 || pos + 7 > lower.length) {
    throw new Error('Invalid Bech32m separator');
  }
  const hrp = lower.slice(0, pos);
  const values: number[] = [];
  for (let i = pos + 1; i < lower.length; i++) {
    const idx = BECH32_CHARSET.indexOf(lower[i]);
    if (idx === -1) throw new Error('Invalid Bech32m character');
    values.push(idx);
  }
  if (bech32Polymod([...bech32HrpExpand(hrp), ...values]) !== BECH32M_CONST) {
    throw new Error('Bech32m checksum verification failed');
  }
  const payload5 = values.slice(0, -6);
  return { hrp, data: convertBits(payload5, 5, 8, false) };
}

/** ZIP 316 F4Jumble inverse (4-round unbalanced Feistel using BLAKE2b). */
function f4JumbleInv(message: Uint8Array): Uint8Array {
  const len = message.length;
  if (len < 48 || len > 4194368) {
    throw new Error(`Invalid F4Jumble length: ${len}`);
  }
  const lL = Math.min(64, Math.floor(len / 2));
  const lR = len - lL;
  const buf = message.slice();
  const left = buf.subarray(0, lL);
  const right = buf.subarray(lL);

  const personalH = (round: number): Uint8Array => {
    const p = new Uint8Array(16);
    p.set([0x55, 0x41, 0x5f, 0x46, 0x34, 0x4a, 0x75, 0x6d, 0x62, 0x6c, 0x65, 0x5f, 0x48, round, 0, 0]);
    return p;
  };
  const personalG = (round: number, j: number): Uint8Array => {
    const p = new Uint8Array(16);
    p.set([0x55, 0x41, 0x5f, 0x46, 0x34, 0x4a, 0x75, 0x6d, 0x62, 0x6c, 0x65, 0x5f, 0x47, round, j & 0xff, (j >>> 8) & 0xff]);
    return p;
  };

  const applyH = (round: number) => {
    const mask = blake2b(right, { dkLen: lL, personalization: personalH(round) });
    for (let i = 0; i < lL; i++) left[i] ^= mask[i];
  };
  const applyG = (round: number) => {
    const chunks = Math.ceil(lR / 64);
    for (let j = 0; j < chunks; j++) {
      const start = j * 64;
      const chunkLen = Math.min(64, lR - start);
      const mask = blake2b(left, { dkLen: 64, personalization: personalG(round, j) });
      for (let k = 0; k < chunkLen; k++) right[start + k] ^= mask[k];
    }
  };

  applyH(1);
  applyG(1);
  applyH(0);
  applyG(0);
  return buf;
}

function readCompactSize(bytes: Uint8Array, offset: number): { value: number; next: number } {
  if (offset >= bytes.length) throw new Error('Truncated CompactSize');
  const first = bytes[offset];
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (first < 253) return { value: first, next: offset + 1 };
  if (first === 253) return { value: view.getUint16(offset + 1, true), next: offset + 3 };
  if (first === 254) return { value: view.getUint32(offset + 1, true), next: offset + 5 };
  throw new Error('CompactSize u64 not supported in UFVK');
}

export interface DecodedUfvk {
  hrp: string;
  network: 'mainnet' | 'testnet';
  hasTransparent: boolean;
  hasSapling: boolean;
  hasOrchard: boolean;
  transparentAccountPubKey?: Uint8Array; // 65 bytes: 32B chain_code || 33B compressed pubkey
}

export function decodeUfvk(ufvk: string): DecodedUfvk {
  const { hrp, data } = decodeBech32m(ufvk);
  if (hrp !== 'uview' && hrp !== 'uviewtest') {
    throw new Error(`Unsupported UFVK HRP: ${hrp}`);
  }
  const raw = f4JumbleInv(data);
  if (raw.length < 16) throw new Error('UFVK too short');
  // Last 16 bytes are zero-padded HRP
  const pad = raw.subarray(raw.length - 16);
  for (let i = 0; i < 16; i++) {
    const expected = i < hrp.length ? hrp.charCodeAt(i) : 0;
    if (pad[i] !== expected) {
      throw new Error('UFVK trailing HRP padding mismatch');
    }
  }
  const tlv = raw.subarray(0, raw.length - 16);
  let pos = 0;
  let transparentAccountPubKey: Uint8Array | undefined;
  let hasSapling = false;
  let hasOrchard = false;

  while (pos < tlv.length) {
    const tc = readCompactSize(tlv, pos);
    const lc = readCompactSize(tlv, tc.next);
    const valStart = lc.next;
    const valEnd = valStart + lc.value;
    if (valEnd > tlv.length) throw new Error('Truncated UFVK item');
    const itemVal = tlv.subarray(valStart, valEnd);
    if (tc.value === 0x00 && itemVal.length === 65) {
      transparentAccountPubKey = itemVal.slice();
    } else if (tc.value === 0x02) {
      hasSapling = true;
    } else if (tc.value === 0x03) {
      hasOrchard = true;
    }
    pos = valEnd;
  }

  return {
    hrp,
    network: hrp === 'uview' ? 'mainnet' : 'testnet',
    hasTransparent: transparentAccountPubKey !== undefined,
    hasSapling,
    hasOrchard,
    transparentAccountPubKey,
  };
}

/** BIP32 non-hardened public child derivation on secp256k1. */
function deriveBip32PublicChild(
  chainCode: Uint8Array,
  compressedPubKey: Uint8Array,
  index: number
): { chainCode: Uint8Array; pubKey: Uint8Array } {
  if (index < 0 || index >= 0x80000000) {
    throw new Error('Only non-hardened BIP32 derivation is supported');
  }
  const data = new Uint8Array(37);
  data.set(compressedPubKey, 0);
  new DataView(data.buffer).setUint32(33, index, false);
  const I = hmac(sha512, chainCode, data);
  const il = I.subarray(0, 32);
  const ir = I.subarray(32, 64);

  let tweak = 0n;
  for (let i = 0; i < 32; i++) tweak = (tweak << 8n) | BigInt(il[i]);
  if (tweak === 0n || tweak >= secp256k1.CURVE.n) {
    throw new Error('Invalid BIP32 tweak');
  }

  const parentPoint = secp256k1.ProjectivePoint.fromHex(compressedPubKey);
  const childPoint = secp256k1.ProjectivePoint.BASE.multiply(tweak).add(parentPoint);
  return {
    chainCode: ir.slice(),
    pubKey: childPoint.toRawBytes(true),
  };
}

/** Derive transparent external child 0/0 compressed pubkey (33 bytes) from UFVK item 0x00. */
export function deriveTransparentExternalChild0(transparentAccountPubKey: Uint8Array): Uint8Array {
  if (transparentAccountPubKey.length !== 65) {
    throw new Error('Expected 65-byte transparent account public key');
  }
  const chainCode = transparentAccountPubKey.subarray(0, 32);
  const pubKey = transparentAccountPubKey.subarray(32, 65);
  const externalScope = deriveBip32PublicChild(chainCode, pubKey, 0);
  const child0 = deriveBip32PublicChild(externalScope.chainCode, externalScope.pubKey, 0);
  return child0.pubKey;
}

function encodeBase58Check(payload: Uint8Array): string {
  const checksum = sha256(sha256(payload)).subarray(0, 4);
  const full = new Uint8Array(payload.length + 4);
  full.set(payload, 0);
  full.set(checksum, payload.length);

  let num = 0n;
  for (const b of full) num = (num << 8n) | BigInt(b);
  let out = '';
  while (num > 0n) {
    const rem = Number(num % 58n);
    num /= 58n;
    out = BASE58_ALPHABET[rem] + out;
  }
  for (const b of full) {
    if (b === 0) out = '1' + out;
    else break;
  }
  return out;
}

/** Derive a real Zcash Transparent P2PKH address (`tm...` / `t1...`) for external index 0/0. */
export function deriveTransparentP2pkhAddress(
  transparentAccountPubKey: Uint8Array,
  network: 'mainnet' | 'testnet'
): string {
  const childPubKey = deriveTransparentExternalChild0(transparentAccountPubKey);
  const pubKeyHash = ripemd160(sha256(childPubKey));
  const payload = new Uint8Array(22);
  if (network === 'mainnet') {
    payload[0] = 0x1c;
    payload[1] = 0xb8;
  } else {
    payload[0] = 0x1d;
    payload[1] = 0x25;
  }
  payload.set(pubKeyHash, 2);
  return encodeBase58Check(payload);
}

/**
 * Verify low-S compact secp256k1 ECDSA signature over a 32-byte digest
 * using the account's transparent external child 0/0 pubkey
 * (`crates/vizor-vault-protocol/src/pq_keys.rs`).
 */
export function verifyPqBindingSignature(
  digest32: Uint8Array,
  signature64: Uint8Array,
  transparentAccountPubKey: Uint8Array
): boolean {
  try {
    const childPubKey = deriveTransparentExternalChild0(transparentAccountPubKey);
    return secp256k1.verify(signature64, digest32, childPubKey, {
      lowS: true,
      prehash: false,
    });
  } catch {
    return false;
  }
}
