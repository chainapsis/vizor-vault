/**
 * Bounded binary QR frame codec (`vizor.qr.Frame`).
 * Matches `crates/vault-protocol/src/frame.rs` bit-for-bit.
 */

import { parity, restore } from './erasure';

export enum MessageKind {
  Unknown = 0,
  Account = 1,
  RoundRequest = 4,
  RoundResponse = 5,
}

export const MAX_FRAGMENT_DATA_BYTES = 1536;
export const MAX_COARSE_FRAGMENT_COUNT = 128;
export const MAX_SOURCE_PARTS = 256;
export const MAX_FRAGMENT_COUNT = MAX_SOURCE_PARTS;
export const RESPONSE_FRAGMENT_BYTES = 882;
const MAX_ACCOUNT_BODY_BYTES = 2048;
const MAX_ENVELOPE_BYTES = 131_072;

// Standard CRC-32/ISO-HDLC (polynomial 0xEDB88320).
const CRC32_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let j = 0; j < 8; j++) {
      c = (c & 1) !== 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c >>> 0;
  }
  return table;
})();

export function crc32(data: Uint8Array): number {
  let crc = 0xffffffff;
  for (let i = 0; i < data.length; i++) {
    crc = CRC32_TABLE[(crc ^ data[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function putVarintField(out: number[], key: number, value: number): void {
  out.push(key);
  let n = value >>> 0;
  while (n >= 128) {
    out.push((n & 0x7f) | 0x80);
    n >>>= 7;
  }
  out.push(n);
}

function putFixed32Field(out: number[], key: number, value: number): void {
  out.push(key);
  out.push(value & 0xff, (value >>> 8) & 0xff, (value >>> 16) & 0xff, (value >>> 24) & 0xff);
}

interface FrameMeta {
  len: number;
  checksum: number;
  k: number;
}

function shardSize(meta: FrameMeta): number {
  return Math.ceil(meta.len / (2 * meta.k)) * 2;
}

export class QrFrameEncoder {
  readonly kind: MessageKind;
  readonly packing: number;
  private readonly meta: FrameMeta;
  private readonly data: Uint8Array;

  constructor(kind: MessageKind, body: Uint8Array, piece: number, accountFrames?: number) {
    if (piece < 2 || piece > MAX_FRAGMENT_DATA_BYTES) {
      throw new Error(`Invalid fragment size: ${piece}`);
    }
    if (kind === MessageKind.Account && body.length > MAX_ACCOUNT_BODY_BYTES) {
      throw new Error('Account body exceeds 2048-byte limit');
    }
    const len = body.length;
    if (len === 0 || len > MAX_ENVELOPE_BYTES) {
      throw new Error(`Invalid message length: ${len}`);
    }

    let count = Math.ceil(len / (piece & ~1));
    let packing = 1;
    if (kind === MessageKind.Account) {
      count = accountFrames ?? 1;
      if (count === 2 || count === 4 || count === 8) {
        packing = 8 / count;
      }
    } else if (kind === MessageKind.RoundResponse && piece === RESPONSE_FRAGMENT_BYTES) {
      count = Math.ceil(len / piece);
      if (count <= MAX_COARSE_FRAGMENT_COUNT / 2) {
        packing = 2;
      }
    } else if (kind === MessageKind.RoundRequest && count > 1 && count <= 128 && piece >= 128) {
      packing = 2;
    }

    const maxShards = kind === MessageKind.Account ? MAX_COARSE_FRAGMENT_COUNT : MAX_SOURCE_PARTS;
    const k = count * packing;
    if (k === 0 || k > maxShards || k > Math.ceil(len / 2)) {
      throw new Error(`Invalid shard count: ${k}`);
    }

    const meta: FrameMeta = { len, checksum: crc32(body), k };
    const size = shardSize(meta);
    if (size * packing > MAX_FRAGMENT_DATA_BYTES) {
      throw new Error(`Packed shard size exceeds limit: ${size * packing}`);
    }

    const data = new Uint8Array(k * size);
    data.set(body, 0);

    this.kind = kind;
    this.meta = meta;
    this.data = data;
    this.packing = packing;
  }

  get fragmentCount(): number {
    return this.meta.k / this.packing;
  }

  get maxSequence(): number {
    const n = this.fragmentCount;
    return n === 1 ? 1 : n * 2;
  }

  frameWithSequence(seq: number): Uint8Array {
    if (!Number.isInteger(seq) || seq < 1 || seq > this.maxSequence) {
      throw new Error(`Sequence ${seq} out of range 1..${this.maxSequence}`);
    }
    const first = (seq - 1) * this.packing;
    const size = shardSize(this.meta);
    const out: number[] = [8, 1, 16, this.kind];
    putVarintField(out, 24, this.meta.len);
    putFixed32Field(out, 37, this.meta.checksum);
    putVarintField(out, 40, this.meta.k);
    putVarintField(out, 48, first);
    putVarintField(out, 58, size * this.packing);

    for (let index = first; index < first + this.packing; index++) {
      if (index < this.meta.k) {
        const start = index * size;
        for (let i = 0; i < size; i++) {
          out.push(this.data[start + i]);
        }
      } else {
        const parityShard = new Uint8Array(size);
        parity(this.data, index, parityShard);
        for (let i = 0; i < size; i++) {
          out.push(parityShard[i]);
        }
      }
    }

    const prefix = Uint8Array.from(out);
    const frameCrc = crc32(prefix);
    const finalBytes = new Uint8Array(prefix.length + 5);
    finalBytes.set(prefix, 0);
    finalBytes[prefix.length] = 69;
    finalBytes[prefix.length + 1] = frameCrc & 0xff;
    finalBytes[prefix.length + 2] = (frameCrc >>> 8) & 0xff;
    finalBytes[prefix.length + 3] = (frameCrc >>> 16) & 0xff;
    finalBytes[prefix.length + 4] = (frameCrc >>> 24) & 0xff;
    return finalBytes;
  }
}

export interface FrameReassemblyProgress {
  status: 'pending' | 'complete';
  kind: MessageKind;
  received: number;
  expected: number;
  payload?: Uint8Array;
}

function parseFrame(raw: Uint8Array): {
  kind: MessageKind;
  meta: FrameMeta;
  first: number;
  payload: Uint8Array;
} {
  if (raw.length < 18 || raw[0] !== 8 || raw[1] !== 1 || raw[2] !== 16) {
    throw new Error('Not a valid v1 Vizor QR binary frame');
  }
  const kind = raw[3] as MessageKind;
  if (
    kind !== MessageKind.Account &&
    kind !== MessageKind.RoundRequest &&
    kind !== MessageKind.RoundResponse
  ) {
    throw new Error(`Unsupported QR frame kind: ${kind}`);
  }

  let pos = 4;
  const takeVarint = (key: number): number => {
    if (pos >= raw.length || raw[pos++] !== key) {
      throw new Error(`Expected frame field key ${key}`);
    }
    let v = 0;
    for (const shift of [0, 7, 14]) {
      if (pos >= raw.length) throw new Error('Truncated frame varint');
      const b = raw[pos++];
      v |= (b & 0x7f) << shift;
      if (b < 128) {
        if (shift > 0 && b === 0) throw new Error('Non-canonical frame varint');
        return v;
      }
    }
    throw new Error('Frame varint overflow');
  };
  const takeFixed32 = (key: number): number => {
    if (pos + 5 > raw.length || raw[pos] !== key) {
      throw new Error(`Expected fixed32 field key ${key}`);
    }
    const v =
      (raw[pos + 1] |
        (raw[pos + 2] << 8) |
        (raw[pos + 3] << 16) |
        (raw[pos + 4] << 24)) >>>
      0;
    pos += 5;
    return v;
  };

  const len = takeVarint(24);
  const checksum = takeFixed32(37);
  const k = takeVarint(40);
  const first = takeVarint(48);
  const payloadLen = takeVarint(58);
  if (payloadLen === 0 || payloadLen > MAX_FRAGMENT_DATA_BYTES) {
    throw new Error(`Invalid frame payload length: ${payloadLen}`);
  }
  if (pos + payloadLen + 5 !== raw.length) {
    throw new Error('Frame length mismatch');
  }
  const payload = raw.subarray(pos, pos + payloadLen);
  const expectedCrc = crc32(raw.subarray(0, raw.length - 5));
  pos += payloadLen;
  const actualCrc = takeFixed32(69);
  if (actualCrc !== expectedCrc) {
    throw new Error('QR frame CRC-32 mismatch');
  }

  if (
    len === 0 ||
    len > MAX_ENVELOPE_BYTES ||
    (kind === MessageKind.Account && len > MAX_ACCOUNT_BODY_BYTES)
  ) {
    throw new Error(`Claimed message length out of bounds: ${len}`);
  }
  const maxShards = kind === MessageKind.Account ? MAX_COARSE_FRAGMENT_COUNT : MAX_SOURCE_PARTS;
  if (k === 0 || k > maxShards || k > Math.ceil(len / 2)) {
    throw new Error(`Invalid source shard count: ${k}`);
  }

  const meta: FrameMeta = { len, checksum, k };
  const size = shardSize(meta);
  const packing = Math.floor(payloadLen / size);
  if (
    (packing !== 1 && packing !== 2 && packing !== 4) ||
    (packing === 4 && kind !== MessageKind.Account) ||
    k % packing !== 0 ||
    first % packing !== 0 ||
    payloadLen % size !== 0 ||
    first >= 2 * k ||
    (first % k) + packing > k ||
    (k === 1 && first > 0)
  ) {
    throw new Error('Invalid frame packing or shard index');
  }

  return { kind, meta, first, payload };
}

export class QrFrameReassembler {
  private readonly allowedKinds?: Set<MessageKind>;
  private activeKind: MessageKind | null = null;
  private meta: FrameMeta | null = null;
  private rows = new Map<number, Uint8Array>();

  constructor(allowedKinds?: MessageKind[]) {
    if (allowedKinds) {
      this.allowedKinds = new Set(allowedKinds);
    }
  }

  reset(): void {
    this.activeKind = null;
    this.meta = null;
    this.rows.clear();
  }

  receive(rawFrame: Uint8Array): FrameReassemblyProgress {
    const { kind, meta, first, payload } = parseFrame(rawFrame);
    if (this.allowedKinds && !this.allowedKinds.has(kind)) {
      throw new Error(`Unexpected QR frame kind: ${kind}`);
    }
    if (
      this.meta !== null &&
      (this.activeKind !== kind ||
        this.meta.len !== meta.len ||
        this.meta.checksum !== meta.checksum ||
        this.meta.k !== meta.k)
    ) {
      // New message session — reset and start fresh cleanly for demo UX
      this.reset();
    }
    this.activeKind = kind;
    this.meta = meta;

    const size = shardSize(meta);
    const packing = payload.length / size;
    for (let i = 0; i < packing; i++) {
      const id = first + i;
      const shard = payload.subarray(i * size, (i + 1) * size);
      const existing = this.rows.get(id);
      if (existing) {
        if (existing.length !== shard.length) {
          throw new Error('Conflicting shard length');
        }
        for (let j = 0; j < shard.length; j++) {
          if (existing[j] !== shard[j]) {
            throw new Error('Conflicting shard bytes in session');
          }
        }
      } else if (this.rows.size < meta.k) {
        this.rows.set(id, shard.slice());
      }
    }

    if (this.rows.size < meta.k) {
      return {
        status: 'pending',
        kind,
        received: this.rows.size,
        expected: meta.k,
      };
    }

    const restored = restore(this.rows, meta.k, size);
    // Verify any extra shards carried in the final packed frame
    for (let i = 0; i < packing; i++) {
      const id = first + i;
      if (this.rows.has(id)) continue;
      const shard = payload.subarray(i * size, (i + 1) * size);
      let check: Uint8Array;
      if (id < meta.k) {
        check = restored.subarray(id * size, (id + 1) * size);
      } else {
        check = new Uint8Array(size);
        parity(restored, id, check);
      }
      for (let j = 0; j < size; j++) {
        if (check[j] !== shard[j]) {
          throw new Error('Conflicting extra shard in completing frame');
        }
      }
    }

    for (let i = meta.len; i < restored.length; i++) {
      if (restored[i] !== 0) {
        throw new Error('Non-zero padding byte in restored payload');
      }
    }
    const body = restored.slice(0, meta.len);
    if (crc32(body) !== meta.checksum) {
      throw new Error('Restored message CRC-32 mismatch');
    }

    this.reset();
    return {
      status: 'complete',
      kind,
      received: meta.k,
      expected: meta.k,
      payload: body,
    };
  }
}
