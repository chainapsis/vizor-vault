/**
 * Bounded binary QR frame codec (`vizor.qr.Frame`).
 * Matches `crates/vizor-vault-protocol/src/{frame.rs,lib.rs}` bit-for-bit, including
 * `MixedSession` rejection and per-kind admission / cumulative cost budgets.
 */

import { parity, restore } from './erasure';

export enum MessageKind {
  Unknown = 0,
  Account = 1,
  RoundRequest = 4,
  RoundResponse = 5,
}

export const MAX_FRAGMENT_DATA_BYTES = 1536;
export const MAX_QR_OVERHEAD = 32;
export const MAX_QR_FRAME_BYTES = MAX_FRAGMENT_DATA_BYTES + MAX_QR_OVERHEAD;
export const MAX_COARSE_FRAGMENT_COUNT = 128;
export const MAX_SOURCE_PARTS = 256;
export const MAX_FRAGMENT_COUNT = MAX_SOURCE_PARTS;
export const RESPONSE_FRAGMENT_BYTES = 882;
export const MAX_ACCOUNT_BODY_BYTES = 2048;
export const ORDINARY_RESPONSE_ENVELOPE_BYTES = 57_570;
export const MAX_ENVELOPE_BYTES = 131_072;

export const MAX_UNIQUE_FRAGMENTS = 256;
export const MAX_INGEST_ATTEMPTS = 512;
export const MAX_CUMULATIVE_QR_COST = 512 * 1024;
export const MAX_UNIFIED_UNIQUE_FRAGMENTS = 512;
export const MAX_UNIFIED_INGEST_ATTEMPTS = 1024;
export const MAX_UNIFIED_CUMULATIVE_QR_COST = 1_572_864;

export interface QrAdmissionLimits {
  envelopeBytes: number;
  sourceParts: number;
  uniqueFragments: number;
  ingestAttempts: number;
  cumulativeQrCost: number;
}

const STANDARD_QR_ADMISSION: QrAdmissionLimits = {
  envelopeBytes: MAX_ACCOUNT_BODY_BYTES,
  sourceParts: MAX_COARSE_FRAGMENT_COUNT,
  uniqueFragments: MAX_UNIQUE_FRAGMENTS,
  ingestAttempts: MAX_INGEST_ATTEMPTS,
  cumulativeQrCost: MAX_CUMULATIVE_QR_COST,
};

const UNIFIED_TRANSPORT: QrAdmissionLimits = {
  envelopeBytes: MAX_ENVELOPE_BYTES,
  sourceParts: MAX_SOURCE_PARTS,
  uniqueFragments: MAX_UNIFIED_UNIQUE_FRAGMENTS,
  ingestAttempts: MAX_UNIFIED_INGEST_ATTEMPTS,
  cumulativeQrCost: MAX_UNIFIED_CUMULATIVE_QR_COST,
};

const ROUND_RESPONSE_TRANSPORT: QrAdmissionLimits = {
  ...UNIFIED_TRANSPORT,
  envelopeBytes: ORDINARY_RESPONSE_ENVELOPE_BYTES,
};

export function frameCost(len: number): number {
  return len * 2 + 3;
}

export function getQrAdmissionLimits(kind: MessageKind, pendingBonsai = false): QrAdmissionLimits {
  switch (kind) {
    case MessageKind.RoundRequest:
      return UNIFIED_TRANSPORT;
    case MessageKind.RoundResponse:
      return pendingBonsai ? UNIFIED_TRANSPORT : ROUND_RESPONSE_TRANSPORT;
    case MessageKind.Account:
    case MessageKind.Unknown:
      return STANDARD_QR_ADMISSION;
  }
}

export class MixedSessionError extends Error {
  constructor(message = 'MixedSession: QR frame does not match active reassembly session') {
    super(message);
    this.name = 'MixedSessionError';
  }
}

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

  constructor(
    kind: MessageKind,
    body: Uint8Array,
    piece: number,
    accountFrames?: number,
    options?: { pendingBonsai?: boolean }
  ) {
    if (piece < 2 || piece > MAX_FRAGMENT_DATA_BYTES) {
      throw new Error(`Invalid fragment size: ${piece}`);
    }
    if (kind === MessageKind.Account && body.length > MAX_ACCOUNT_BODY_BYTES) {
      throw new Error('Account body exceeds 2048-byte limit');
    }
    if (
      kind === MessageKind.RoundResponse &&
      options?.pendingBonsai === false &&
      body.length > ORDINARY_RESPONSE_ENVELOPE_BYTES
    ) {
      throw new Error(
        `Ordinary response body exceeds ${ORDINARY_RESPONSE_ENVELOPE_BYTES}-byte limit`
      );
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
  duplicate?: boolean;
  kind: MessageKind;
  received: number;
  expected: number;
  payload?: Uint8Array;
}

function readFrameKind(raw: Uint8Array): MessageKind {
  if (raw.length < 4 || raw[0] !== 8 || raw[1] !== 1 || raw[2] !== 16) {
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
  return kind;
}

export function parseFrame(
  raw: Uint8Array,
  limitsOverride?: QrAdmissionLimits
): {
  kind: MessageKind;
  meta: FrameMeta;
  first: number;
  payload: Uint8Array;
} {
  if (raw.length > MAX_QR_FRAME_BYTES) {
    throw new Error(`QR frame exceeds ${MAX_QR_FRAME_BYTES}-byte limit: ${raw.length}`);
  }
  if (raw.length < 18) {
    throw new Error('Not a valid v1 Vizor QR binary frame');
  }
  const kind = readFrameKind(raw);
  const limits = limitsOverride ?? getQrAdmissionLimits(kind, false);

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
      (raw[pos + 1] | (raw[pos + 2] << 8) | (raw[pos + 3] << 16) | (raw[pos + 4] << 24)) >>> 0;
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
    len > limits.envelopeBytes ||
    (kind === MessageKind.Account && len > MAX_ACCOUNT_BODY_BYTES)
  ) {
    throw new Error(`Claimed message length out of bounds: ${len}`);
  }
  if (k === 0 || k > limits.sourceParts || k > Math.ceil(len / 2)) {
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
  private pendingBonsai: boolean;
  private activeKind: MessageKind | null = null;
  private limits: QrAdmissionLimits = STANDARD_QR_ADMISSION;
  private meta: FrameMeta | null = null;
  private rows = new Map<number, Uint8Array>();
  private uniqueFragments = 0;
  private attempts = 0;
  private cumulativeCost = 0;

  constructor(allowedKinds?: MessageKind[], options?: { pendingBonsai?: boolean }) {
    if (allowedKinds) {
      this.allowedKinds = new Set(allowedKinds);
    }
    this.pendingBonsai = options?.pendingBonsai ?? false;
  }

  setPendingBonsai(pendingBonsai: boolean): void {
    this.pendingBonsai = pendingBonsai;
    this.reset();
  }

  reset(): void {
    this.activeKind = null;
    this.limits = STANDARD_QR_ADMISSION;
    this.meta = null;
    this.rows.clear();
    this.uniqueFragments = 0;
    this.attempts = 0;
    this.cumulativeCost = 0;
  }

  receive(rawFrame: Uint8Array): FrameReassemblyProgress {
    try {
      return this.receiveInner(rawFrame);
    } catch (err) {
      this.reset();
      throw err;
    }
  }

  private receiveInner(rawFrame: Uint8Array): FrameReassemblyProgress {
    if (rawFrame.length > MAX_QR_FRAME_BYTES) {
      throw new Error(`QR frame exceeds ${MAX_QR_FRAME_BYTES}-byte limit: ${rawFrame.length}`);
    }
    const kind = readFrameKind(rawFrame);
    if (this.allowedKinds && !this.allowedKinds.has(kind)) {
      throw new Error(`Unexpected QR frame kind: ${kind}`);
    }
    if (this.activeKind !== null && this.activeKind !== kind) {
      throw new MixedSessionError('MixedSession: QR frame kind does not match active session');
    }
    if (this.activeKind === null) {
      this.activeKind = kind;
      this.limits = getQrAdmissionLimits(kind, this.pendingBonsai);
    }

    if (this.attempts >= this.limits.ingestAttempts) {
      throw new Error(
        `IngestAttemptLimit: QR reassembly exceeded ${this.limits.ingestAttempts} frame attempts`
      );
    }
    const nextCost = this.cumulativeCost + frameCost(rawFrame.length);
    if (!Number.isSafeInteger(nextCost) || nextCost > this.limits.cumulativeQrCost) {
      throw new Error(
        `CumulativeByteLimit: QR reassembly exceeded ${this.limits.cumulativeQrCost} cost units`
      );
    }
    this.attempts += 1;
    this.cumulativeCost = nextCost;

    const { meta, first, payload } = parseFrame(rawFrame, this.limits);
    if (
      this.meta !== null &&
      (this.meta.len !== meta.len || this.meta.checksum !== meta.checksum || this.meta.k !== meta.k)
    ) {
      throw new MixedSessionError('MixedSession: QR frame metadata does not match active session');
    }
    this.meta = meta;

    const prevRows = this.rows.size;
    const size = shardSize(meta);
    const packing = payload.length / size;
    for (let i = 0; i < packing; i++) {
      const id = first + i;
      const shard = payload.subarray(i * size, (i + 1) * size);
      const existing = this.rows.get(id);
      if (existing) {
        if (existing.length !== shard.length) {
          throw new MixedSessionError('MixedSession: conflicting shard length in session');
        }
        for (let j = 0; j < shard.length; j++) {
          if (existing[j] !== shard[j]) {
            throw new MixedSessionError('MixedSession: conflicting shard bytes in session');
          }
        }
      } else if (this.rows.size < meta.k) {
        this.rows.set(id, shard.slice());
      }
    }

    if (this.rows.size === prevRows) {
      return {
        status: 'pending',
        duplicate: true,
        kind,
        received: prevRows,
        expected: meta.k,
      };
    }

    this.uniqueFragments += 1;
    if (this.uniqueFragments > this.limits.uniqueFragments) {
      throw new Error(
        `UniqueFragmentLimit: QR reassembly exceeded ${this.limits.uniqueFragments} unique fragments`
      );
    }

    if (this.rows.size < meta.k) {
      return {
        status: 'pending',
        duplicate: false,
        kind,
        received: this.rows.size,
        expected: meta.k,
      };
    }

    const restored = restore(this.rows, meta.k, size);
    // Verify any extra shards carried in the final packed frame.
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
          throw new MixedSessionError('MixedSession: conflicting extra shard in completing frame');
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
      throw new MixedSessionError('MixedSession: restored message CRC-32 mismatch');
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
