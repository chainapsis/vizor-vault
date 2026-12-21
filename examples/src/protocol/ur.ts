/**
 * BCR-2020-005 Uniform Resources (UR v2) single-part and multi-part fountain
 * encoder & reassembler matching `keystone-ur = 0.1.1` in `crates/vault-protocol`.
 */

import { sha256 } from '@noble/hashes/sha256';
import { crc32, decodeMinimalBytewords, encodeMinimalBytewords } from './bytewords';
import { CborReader, CborWriter } from './cbor';

export const MAX_UR_FRAGMENT_BYTES = 4096;
export const MAX_SEQUENCE_NUMBER = 1024;
export const MAX_SOURCE_PARTS = 256;

const MASK_64 = 0xffffffffffffffffn;

function rotl64(x: bigint, k: bigint): bigint {
  return ((x << k) | (x >> (64n - k))) & MASK_64;
}

/**
 * xoshiro256** PRNG matching BCR-2020-005 / `keystone-ur`.
 */
class Xoshiro256 {
  private s: [bigint, bigint, bigint, bigint];

  constructor(seedHash: Uint8Array) {
    const view = new DataView(seedHash.buffer, seedHash.byteOffset, seedHash.byteLength);
    this.s = [
      view.getBigUint64(0, false),
      view.getBigUint64(8, false),
      view.getBigUint64(16, false),
      view.getBigUint64(24, false),
    ];
  }

  next(): bigint {
    const result = (rotl64((this.s[1] * 5n) & MASK_64, 7n) * 9n) & MASK_64;
    const t = (this.s[1] << 17n) & MASK_64;
    this.s[2] ^= this.s[0];
    this.s[3] ^= this.s[1];
    this.s[1] ^= this.s[2];
    this.s[0] ^= this.s[3];
    this.s[2] ^= t;
    this.s[3] = rotl64(this.s[3], 45n);
    return result;
  }

  nextDouble(): number {
    // BCR-2020-005: next() / (2^64 - 1)
    return Number(this.next()) / 18446744073709551615;
  }

  nextInt(low: number, high: number): number {
    return Math.floor(this.nextDouble() * (high - low + 1) + low);
  }
}

/** Walker's alias method sampler matching BCR-2020-005 `RandomSampler`. */
class RandomSampler {
  private readonly probs: number[];
  private readonly aliases: number[];

  constructor(probs: number[]) {
    const n = probs.length;
    const sum = probs.reduce((a, b) => a + b, 0);
    const P = probs.map((p) => (p * n) / sum);
    const S: number[] = [];
    const L: number[] = [];
    for (let i = n - 1; i >= 0; i--) {
      if (P[i] < 1) S.push(i);
      else L.push(i);
    }
    this.probs = new Array<number>(n).fill(0);
    this.aliases = new Array<number>(n).fill(0);

    while (S.length > 0 && L.length > 0) {
      const a = S.pop()!;
      const g = L.pop()!;
      this.probs[a] = P[a];
      this.aliases[a] = g;
      P[g] = P[g] + P[a] - 1;
      if (P[g] < 1) S.push(g);
      else L.push(g);
    }
    while (L.length > 0) {
      this.probs[L.pop()!] = 1;
    }
    while (S.length > 0) {
      this.probs[S.pop()!] = 1;
    }
  }

  next(rng: Xoshiro256): number {
    const r1 = rng.nextDouble();
    const r2 = rng.nextDouble();
    const n = this.probs.length;
    const i = Math.min(n - 1, Math.floor(n * r1));
    return r2 < this.probs[i] ? i : this.aliases[i];
  }
}

function chooseDegree(seqLen: number, rng: Xoshiro256): number {
  const weights: number[] = [];
  for (let i = 1; i <= seqLen; i++) {
    weights.push(1 / i);
  }
  const sampler = new RandomSampler(weights);
  return sampler.next(rng) + 1;
}

function shuffle<T>(items: T[], rng: Xoshiro256): T[] {
  const remaining = items.slice();
  const result: T[] = [];
  while (remaining.length > 0) {
    const index = rng.nextInt(0, remaining.length - 1);
    result.push(remaining.splice(index, 1)[0]);
  }
  return result;
}

export function chooseFragments(seqNum: number, seqLen: number, checksum: number): number[] {
  if (seqNum <= seqLen) {
    return [seqNum - 1];
  }
  const seedBuf = new Uint8Array(8);
  const view = new DataView(seedBuf.buffer);
  view.setUint32(0, seqNum, false);
  view.setUint32(4, checksum, false);
  const rng = new Xoshiro256(sha256(seedBuf));
  const degree = chooseDegree(seqLen, rng);
  const indexes: number[] = [];
  for (let i = 0; i < seqLen; i++) indexes.push(i);
  const shuffled = shuffle(indexes, rng);
  return shuffled.slice(0, degree).sort((a, b) => a - b);
}

function xorInto(target: Uint8Array, source: Uint8Array): void {
  for (let i = 0; i < target.length; i++) {
    target[i] ^= source[i];
  }
}

export function encodeSingleUr(urType: string, payload: Uint8Array): string {
  return `ur:${urType}/${encodeMinimalBytewords(payload)}`;
}

export class UrEncoder {
  readonly urType: string;
  readonly fragmentCount: number;
  readonly fragmentLength: number;
  readonly messageLength: number;
  readonly checksum: number;
  private readonly fragments: Uint8Array[];
  private seqNum = 0;

  constructor(urType: string, payload: Uint8Array, maxFragmentLen: number) {
    if (payload.length === 0) throw new Error('UR payload cannot be empty');
    if (maxFragmentLen <= 0) throw new Error('maxFragmentLen must be positive');
    this.urType = urType.toLowerCase();
    this.messageLength = payload.length;
    this.checksum = crc32(payload);

    if (payload.length <= maxFragmentLen) {
      this.fragmentCount = 1;
      this.fragmentLength = payload.length;
      this.fragments = [payload.slice()];
    } else {
      this.fragmentCount = Math.ceil(payload.length / maxFragmentLen);
      if (this.fragmentCount > MAX_SOURCE_PARTS) {
        throw new Error(`Too many UR fragments: ${this.fragmentCount}`);
      }
      this.fragmentLength = Math.ceil(payload.length / this.fragmentCount);
      this.fragments = [];
      for (let i = 0; i < this.fragmentCount; i++) {
        const chunk = new Uint8Array(this.fragmentLength);
        const start = i * this.fragmentLength;
        const end = Math.min(start + this.fragmentLength, payload.length);
        if (start < payload.length) {
          chunk.set(payload.subarray(start, end), 0);
        }
        this.fragments.push(chunk);
      }
    }
  }

  fragmentAt(seqNum: number): string {
    if (this.fragmentCount === 1) {
      return encodeSingleUr(this.urType, this.fragments[0]);
    }
    if (seqNum < 1 || seqNum > MAX_SEQUENCE_NUMBER) {
      throw new Error(`Sequence number out of bounds: ${seqNum}`);
    }
    const indexes = chooseFragments(seqNum, this.fragmentCount, this.checksum);
    const mixed = new Uint8Array(this.fragmentLength);
    for (const idx of indexes) {
      xorInto(mixed, this.fragments[idx]);
    }
    const cbor = new CborWriter()
      .array(5)
      .uint(seqNum)
      .uint(this.fragmentCount)
      .uint(this.messageLength)
      .uint(this.checksum)
      .bytes(mixed)
      .finish();
    return `ur:${this.urType}/${seqNum}-${this.fragmentCount}/${encodeMinimalBytewords(cbor)}`;
  }

  nextPart(): string {
    this.seqNum = this.seqNum >= MAX_SEQUENCE_NUMBER ? 1 : this.seqNum + 1;
    return this.fragmentAt(this.seqNum);
  }
}

export interface UrReceiveProgress {
  status: 'pending' | 'duplicate' | 'complete';
  urType: string;
  receivedCount: number;
  expectedCount: number;
  payload?: Uint8Array;
}

interface FountainPart {
  indexes: Set<number>;
  data: Uint8Array;
}

function isStrictSubset(small: Set<number>, big: Set<number>): boolean {
  if (small.size >= big.size) return false;
  for (const x of small) {
    if (!big.has(x)) return false;
  }
  return true;
}

function setKey(s: Set<number>): string {
  return [...s].sort((a, b) => a - b).join(',');
}

export class UrReassembler {
  private expectedType: string | null = null;
  private seqLen = 0;
  private messageLength = 0;
  private checksum = 0;
  private fragmentLength = 0;
  private simpleParts = new Map<number, Uint8Array>();
  private mixedParts = new Map<string, FountainPart>();
  private seenSeq = new Set<number>();

  constructor(private readonly allowedTypes?: readonly string[]) {}

  reset(): void {
    this.expectedType = null;
    this.seqLen = 0;
    this.messageLength = 0;
    this.checksum = 0;
    this.fragmentLength = 0;
    this.simpleParts.clear();
    this.mixedParts.clear();
    this.seenSeq.clear();
  }

  receive(rawFragment: string): UrReceiveProgress {
    const trimmed = rawFragment.trim();
    if (trimmed.length === 0 || trimmed.length > MAX_UR_FRAGMENT_BYTES) {
      throw new Error('UR fragment length out of bounds');
    }
    const lower = trimmed.toLowerCase();
    if (!lower.startsWith('ur:')) {
      throw new Error('Not a UR string');
    }
    const parts = lower.slice(3).split('/');
    if (parts.length !== 2 && parts.length !== 3) {
      throw new Error('Invalid UR framing');
    }
    const urType = parts[0];
    if (this.allowedTypes && !this.allowedTypes.includes(urType)) {
      throw new Error(`Unexpected UR type: ${urType}`);
    }

    // Single-part UR
    if (parts.length === 2) {
      const payload = decodeMinimalBytewords(parts[1]);
      this.reset();
      return {
        status: 'complete',
        urType,
        receivedCount: 1,
        expectedCount: 1,
        payload,
      };
    }

    // Multi-part UR: ur:<type>/<seq>-<len>/<minimal-bytewords>
    const seqMatch = /^(\d+)-(\d+)$/.exec(parts[1]);
    if (!seqMatch) {
      throw new Error('Invalid UR sequence header');
    }
    const headerSeq = Number(seqMatch[1]);
    const headerLen = Number(seqMatch[2]);
    if (headerSeq < 1 || headerSeq > MAX_SEQUENCE_NUMBER || headerLen < 2 || headerLen > MAX_SOURCE_PARTS) {
      throw new Error('UR sequence bounds exceeded');
    }

    const cborBytes = decodeMinimalBytewords(parts[2]);
    const reader = new CborReader(cborBytes);
    if (reader.array() !== 5) throw new Error('Invalid fountain CBOR shape');
    const seqNum = reader.uint();
    const seqLen = reader.uint();
    const messageLength = reader.uint();
    const checksum = reader.uint();
    const data = reader.bytes().slice();
    reader.expectEnd();

    if (seqNum !== headerSeq || seqLen !== headerLen) {
      throw new Error('UR header/body sequence mismatch');
    }

    if (this.expectedType === null) {
      this.expectedType = urType;
      this.seqLen = seqLen;
      this.messageLength = messageLength;
      this.checksum = checksum;
      this.fragmentLength = data.length;
    } else if (
      this.expectedType !== urType ||
      this.seqLen !== seqLen ||
      this.messageLength !== messageLength ||
      this.checksum !== checksum ||
      this.fragmentLength !== data.length
    ) {
      throw new Error('Fragment does not belong to the active UR session');
    }

    if (this.seenSeq.has(seqNum)) {
      return {
        status: 'duplicate',
        urType,
        receivedCount: this.simpleParts.size,
        expectedCount: this.seqLen,
      };
    }
    this.seenSeq.add(seqNum);

    const indexes = new Set(chooseFragments(seqNum, seqLen, checksum));
    this.processPart({ indexes, data });

    if (this.simpleParts.size === this.seqLen) {
      const assembled = new Uint8Array(this.seqLen * this.fragmentLength);
      for (let i = 0; i < this.seqLen; i++) {
        assembled.set(this.simpleParts.get(i)!, i * this.fragmentLength);
      }
      const payload = assembled.subarray(0, this.messageLength).slice();
      if (crc32(payload) !== this.checksum) {
        this.reset();
        throw new Error('Reassembled UR payload CRC-32 mismatch');
      }
      const completedType = this.expectedType;
      const expectedCount = this.seqLen;
      this.reset();
      return {
        status: 'complete',
        urType: completedType,
        receivedCount: expectedCount,
        expectedCount,
        payload,
      };
    }

    return {
      status: 'pending',
      urType,
      receivedCount: this.simpleParts.size,
      expectedCount: this.seqLen,
    };
  }

  private processPart(initial: FountainPart): void {
    const queue: FountainPart[] = [initial];
    while (queue.length > 0) {
      const part = queue.shift()!;
      // Reduce against all known simple parts
      for (const idx of [...part.indexes]) {
        const known = this.simpleParts.get(idx);
        if (known) {
          xorInto(part.data, known);
          part.indexes.delete(idx);
        }
      }
      if (part.indexes.size === 0) continue;

      if (part.indexes.size === 1) {
        const [onlyIdx] = part.indexes;
        if (this.simpleParts.has(onlyIdx)) continue;
        this.simpleParts.set(onlyIdx, part.data);
        // Re-reduce any mixed parts that contain onlyIdx
        for (const [key, mixed] of [...this.mixedParts.entries()]) {
          if (mixed.indexes.has(onlyIdx)) {
            this.mixedParts.delete(key);
            queue.push(mixed);
          }
        }
        continue;
      }

      // Reduce against existing mixed parts
      for (const mixed of this.mixedParts.values()) {
        if (isStrictSubset(mixed.indexes, part.indexes)) {
          xorInto(part.data, mixed.data);
          for (const idx of mixed.indexes) part.indexes.delete(idx);
        }
      }
      if (part.indexes.size === 1) {
        queue.push(part);
        continue;
      }
      const key = setKey(part.indexes);
      if (this.mixedParts.has(key)) continue;

      // Reduce existing mixed parts that are supersets of `part`
      for (const [mKey, mixed] of [...this.mixedParts.entries()]) {
        if (isStrictSubset(part.indexes, mixed.indexes)) {
          this.mixedParts.delete(mKey);
          xorInto(mixed.data, part.data);
          for (const idx of part.indexes) mixed.indexes.delete(idx);
          queue.push(mixed);
        }
      }
      this.mixedParts.set(key, part);
    }
  }
}
