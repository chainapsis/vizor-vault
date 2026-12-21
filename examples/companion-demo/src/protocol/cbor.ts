/**
 * Deterministic CBOR encoder and strict canonical decoder matching
 * `crates/vault-protocol` (`minicbor` 0.19.1 canonical integer/map/array/bytes/text).
 */

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder('utf-8', { fatal: true });

export class CborError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'CborError';
  }
}

export class CborWriter {
  private chunks: Uint8Array[] = [];
  private totalLength = 0;

  private push(bytes: Uint8Array): void {
    this.chunks.push(bytes);
    this.totalLength += bytes.length;
  }

  private writeHead(major: number, value: number): void {
    if (!Number.isInteger(value) || value < 0 || value > Number.MAX_SAFE_INTEGER) {
      throw new CborError(`Invalid CBOR unsigned integer: ${value}`);
    }
    const prefix = major << 5;
    if (value < 24) {
      this.push(new Uint8Array([prefix | value]));
    } else if (value <= 0xff) {
      this.push(new Uint8Array([prefix | 24, value]));
    } else if (value <= 0xffff) {
      const buf = new Uint8Array(3);
      buf[0] = prefix | 25;
      buf[1] = (value >>> 8) & 0xff;
      buf[2] = value & 0xff;
      this.push(buf);
    } else if (value <= 0xffffffff) {
      const buf = new Uint8Array(5);
      buf[0] = prefix | 26;
      new DataView(buf.buffer).setUint32(1, value, false);
      this.push(buf);
    } else {
      const buf = new Uint8Array(9);
      buf[0] = prefix | 27;
      new DataView(buf.buffer).setBigUint64(1, BigInt(value), false);
      this.push(buf);
    }
  }

  uint(value: number): this {
    this.writeHead(0, value);
    return this;
  }

  bytes(value: Uint8Array): this {
    this.writeHead(2, value.length);
    this.push(value);
    return this;
  }

  text(value: string): this {
    const encoded = textEncoder.encode(value);
    this.writeHead(3, encoded.length);
    this.push(encoded);
    return this;
  }

  array(length: number): this {
    this.writeHead(4, length);
    return this;
  }

  map(length: number): this {
    this.writeHead(5, length);
    return this;
  }

  raw(encodedCbor: Uint8Array): this {
    this.push(encodedCbor);
    return this;
  }

  finish(): Uint8Array {
    const out = new Uint8Array(this.totalLength);
    let offset = 0;
    for (const chunk of this.chunks) {
      out.set(chunk, offset);
      offset += chunk.length;
    }
    return out;
  }
}

export class CborReader {
  private pos = 0;
  private readonly view: DataView;

  constructor(private readonly data: Uint8Array) {
    this.view = new DataView(data.buffer, data.byteOffset, data.byteLength);
  }

  get position(): number {
    return this.pos;
  }

  get remaining(): number {
    return this.data.length - this.pos;
  }

  private readHead(expectedMajor?: number): { major: number; value: number } {
    if (this.pos >= this.data.length) {
      throw new CborError('Unexpected end of CBOR input');
    }
    const initial = this.data[this.pos++];
    const major = initial >>> 5;
    const ai = initial & 0x1f;
    if (expectedMajor !== undefined && major !== expectedMajor) {
      throw new CborError(`Expected CBOR major type ${expectedMajor}, got ${major}`);
    }
    if (ai === 31) {
      throw new CborError('Indefinite-length CBOR is forbidden');
    }
    if (ai < 24) {
      return { major, value: ai };
    }
    if (ai === 24) {
      if (this.pos + 1 > this.data.length) throw new CborError('Truncated u8');
      const v = this.data[this.pos++];
      if (v < 24) throw new CborError('Non-canonical CBOR u8');
      return { major, value: v };
    }
    if (ai === 25) {
      if (this.pos + 2 > this.data.length) throw new CborError('Truncated u16');
      const v = this.view.getUint16(this.pos, false);
      this.pos += 2;
      if (v <= 0xff) throw new CborError('Non-canonical CBOR u16');
      return { major, value: v };
    }
    if (ai === 26) {
      if (this.pos + 4 > this.data.length) throw new CborError('Truncated u32');
      const v = this.view.getUint32(this.pos, false);
      this.pos += 4;
      if (v <= 0xffff) throw new CborError('Non-canonical CBOR u32');
      return { major, value: v };
    }
    if (ai === 27) {
      if (this.pos + 8 > this.data.length) throw new CborError('Truncated u64');
      const big = this.view.getBigUint64(this.pos, false);
      this.pos += 8;
      if (big <= 0xffffffffn) throw new CborError('Non-canonical CBOR u64');
      if (big > BigInt(Number.MAX_SAFE_INTEGER)) {
        throw new CborError('CBOR u64 exceeds JS safe integer');
      }
      return { major, value: Number(big) };
    }
    throw new CborError(`Unsupported CBOR additional info: ${ai}`);
  }

  uint(): number {
    return this.readHead(0).value;
  }

  bytes(): Uint8Array {
    const len = this.readHead(2).value;
    if (this.pos + len > this.data.length) {
      throw new CborError('Truncated CBOR byte string');
    }
    const slice = this.data.subarray(this.pos, this.pos + len);
    this.pos += len;
    return slice;
  }

  text(): string {
    const len = this.readHead(3).value;
    if (this.pos + len > this.data.length) {
      throw new CborError('Truncated CBOR text string');
    }
    const slice = this.data.subarray(this.pos, this.pos + len);
    this.pos += len;
    try {
      return textDecoder.decode(slice);
    } catch {
      throw new CborError('Invalid UTF-8 in CBOR text string');
    }
  }

  array(): number {
    return this.readHead(4).value;
  }

  map(): number {
    return this.readHead(5).value;
  }

  /** Skip one complete CBOR item and return its raw slice. */
  skipSlice(depth = 0): Uint8Array {
    if (depth > 32) throw new CborError('CBOR nesting limit exceeded');
    const start = this.pos;
    const { major, value } = this.readHead();
    switch (major) {
      case 0:
      case 1:
        break;
      case 2:
      case 3:
        if (this.pos + value > this.data.length) {
          throw new CborError('Truncated CBOR string');
        }
        this.pos += value;
        break;
      case 4:
        for (let i = 0; i < value; i++) this.skipSlice(depth + 1);
        break;
      case 5:
        for (let i = 0; i < value; i++) {
          this.skipSlice(depth + 1);
          this.skipSlice(depth + 1);
        }
        break;
      case 6:
        this.skipSlice(depth + 1);
        break;
      case 7:
        break;
      default:
        throw new CborError(`Unsupported CBOR major type: ${major}`);
    }
    return this.data.subarray(start, this.pos);
  }

  expectEnd(): void {
    if (this.pos !== this.data.length) {
      throw new CborError(`Trailing CBOR bytes: ${this.data.length - this.pos}`);
    }
  }
}

/**
 * Decode a canonical CBOR map with strictly ascending integer keys into raw value slices,
 * matching `crates/vault-protocol/src/map_cbor.rs`.
 */
export function decodeIntKeyMap(bytes: Uint8Array): Map<number, Uint8Array> {
  const reader = new CborReader(bytes);
  const count = reader.map();
  const entries = new Map<number, Uint8Array>();
  let prevKey = -1;
  for (let i = 0; i < count; i++) {
    const key = reader.uint();
    if (key <= prevKey) {
      throw new CborError(`Non-canonical map key order or duplicate key: ${key}`);
    }
    prevKey = key;
    entries.set(key, reader.skipSlice());
  }
  reader.expectEnd();
  return entries;
}

export function decodeArraySlices(bytes: Uint8Array, maxCount: number): Uint8Array[] {
  const reader = new CborReader(bytes);
  const count = reader.array();
  if (count > maxCount) {
    throw new CborError(`CBOR array exceeds limit (${count} > ${maxCount})`);
  }
  const items: Uint8Array[] = [];
  for (let i = 0; i < count; i++) {
    items.push(reader.skipSlice());
  }
  reader.expectEnd();
  return items;
}
