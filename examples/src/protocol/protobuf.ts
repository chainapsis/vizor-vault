/**
 * Minimal canonical Protobuf (proto3) encoder & decoder.
 * Matches `crates/vizor-vault-protocol/src/protobuf.rs` rules:
 * - Fields in strictly numeric order
 * - Shortest varints only
 * - Scalar zeros and empty byte/string fields omitted
 * - UTF-8 strings preserve leading U+FEFF (BOM) verbatim like `std::str::from_utf8`
 * - Unknown fields, duplicate singular fields, wrong wire types, and trailing bytes fail closed
 */

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

export const WIRE_VARINT = 0;
export const WIRE_BYTES = 2;
export const WIRE_FIXED32 = 5;

export class ProtoError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ProtoError';
  }
}

export function decodeUtf8(bytes: Uint8Array): string {
  try {
    return textDecoder.decode(bytes);
  } catch {
    throw new ProtoError('Invalid UTF-8 in string field');
  }
}

export function encodeVarint(value: number): Uint8Array {
  if (!Number.isInteger(value) || value < 0 || value > 0xffffffff) {
    throw new ProtoError(`Invalid uint32 varint: ${value}`);
  }
  const out: number[] = [];
  let v = value >>> 0;
  while (v >= 0x80) {
    out.push((v & 0x7f) | 0x80);
    v >>>= 7;
  }
  out.push(v);
  return Uint8Array.from(out);
}

export class ProtoWriter {
  private chunks: Uint8Array[] = [];
  private total = 0;

  private push(bytes: Uint8Array): void {
    this.chunks.push(bytes);
    this.total += bytes.length;
  }

  private pushTag(fieldNumber: number, wireType: number): void {
    this.push(encodeVarint((fieldNumber << 3) | wireType));
  }

  uint32(fieldNumber: number, value: number): this {
    if (value === 0) return this;
    this.pushTag(fieldNumber, WIRE_VARINT);
    this.push(encodeVarint(value));
    return this;
  }

  bytes(fieldNumber: number, data: Uint8Array): this {
    if (data.length === 0) return this;
    this.pushTag(fieldNumber, WIRE_BYTES);
    this.push(encodeVarint(data.length));
    this.push(data);
    return this;
  }

  string(fieldNumber: number, text: string): this {
    if (text.length === 0) return this;
    return this.bytes(fieldNumber, textEncoder.encode(text));
  }

  packedUint32(fieldNumber: number, values: readonly number[]): this {
    if (values.length === 0) return this;
    const inner = new ProtoWriter();
    for (const v of values) {
      inner.push(encodeVarint(v));
    }
    return this.bytes(fieldNumber, inner.finish());
  }

  finish(): Uint8Array {
    const out = new Uint8Array(this.total);
    let offset = 0;
    for (const c of this.chunks) {
      out.set(c, offset);
      offset += c.length;
    }
    return out;
  }
}

export class ProtoReader {
  private pos = 0;

  constructor(private readonly data: Uint8Array) {}

  get done(): boolean {
    return this.pos >= this.data.length;
  }

  readVarint(): number {
    let value = 0;
    let shift = 0;
    for (let i = 0; i < 5; i++) {
      if (this.pos >= this.data.length) {
        throw new ProtoError('Truncated varint');
      }
      const b = this.data[this.pos++];
      if (i === 4 && (b & 0xf0) !== 0) {
        throw new ProtoError('Varint overflows u32');
      }
      value |= (b & 0x7f) << shift;
      if ((b & 0x80) === 0) {
        if (i > 0 && b === 0) {
          throw new ProtoError('Non-canonical overlong varint');
        }
        return value >>> 0;
      }
      shift += 7;
    }
    throw new ProtoError('Varint exceeds 5 bytes');
  }

  readTag(): { fieldNumber: number; wireType: number } {
    const key = this.readVarint();
    const fieldNumber = key >>> 3;
    const wireType = key & 7;
    if (fieldNumber === 0) {
      throw new ProtoError('Invalid field number 0');
    }
    return { fieldNumber, wireType };
  }

  readBytes(): Uint8Array {
    const len = this.readVarint();
    if (this.pos + len > this.data.length) {
      throw new ProtoError('Truncated length-delimited field');
    }
    const slice = this.data.subarray(this.pos, this.pos + len);
    this.pos += len;
    return slice;
  }

  readString(): string {
    return decodeUtf8(this.readBytes());
  }

  readSizedString(maxBytes: number, label: string): string {
    const raw = this.readBytes();
    if (raw.length > maxBytes) {
      throw new Error(`${label} exceeds ${maxBytes} bytes`);
    }
    return decodeUtf8(raw);
  }

  readPackedUint32(): number[] {
    const raw = this.readBytes();
    const sub = new ProtoReader(raw);
    const out: number[] = [];
    while (!sub.done) {
      out.push(sub.readVarint());
    }
    return out;
  }

  expectEnd(): void {
    if (this.pos !== this.data.length) {
      throw new ProtoError(`Trailing Protobuf bytes: ${this.data.length - this.pos}`);
    }
  }
}
