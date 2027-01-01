/**
 * Vizor Vault wire protocol (`crates/vizor-vault-protocol`) in TypeScript.
 *
 * Implements exact canonical Protobuf codecs, SHA-256 domain separation hashes,
 * Vault/Wallet capacity & structural bounds, binary QR framing, PQ key binding
 * enforcement, and request/response verification for:
 *   - Account (kind 1)
 *   - SigningRequest (kind 4)
 *   - SigningResponse (kind 5)
 */

import { sha256 } from '@noble/hashes/sha256';
import {
  MAX_ACCOUNT_BODY_BYTES,
  MAX_CUMULATIVE_QR_COST,
  MAX_INGEST_ATTEMPTS,
  MAX_QR_FRAME_BYTES,
  MAX_UNIFIED_CUMULATIVE_QR_COST,
  MAX_UNIFIED_INGEST_ATTEMPTS,
  MAX_UNIFIED_UNIQUE_FRAGMENTS,
  MAX_UNIQUE_FRAGMENTS,
  MessageKind,
  MixedSessionError,
  ORDINARY_RESPONSE_ENVELOPE_BYTES,
  QrFrameEncoder,
  QrFrameReassembler,
  frameCost,
} from './frame';
import {
  ProtoError,
  ProtoReader,
  ProtoWriter,
  WIRE_BYTES,
  WIRE_VARINT,
  decodeUtf8,
} from './protobuf';
import { decodeUfvk, deriveTransparentP2pkhAddress, verifyPqBindingSignature } from './zcash';

export {
  MAX_ACCOUNT_BODY_BYTES,
  MAX_CUMULATIVE_QR_COST,
  MAX_INGEST_ATTEMPTS,
  MAX_QR_FRAME_BYTES,
  MAX_UNIFIED_CUMULATIVE_QR_COST,
  MAX_UNIFIED_INGEST_ATTEMPTS,
  MAX_UNIFIED_UNIQUE_FRAGMENTS,
  MAX_UNIQUE_FRAGMENTS,
  MessageKind,
  MixedSessionError,
  ORDINARY_RESPONSE_ENVELOPE_BYTES,
  QrFrameEncoder,
  QrFrameReassembler,
  frameCost,
};

const encoder = new TextEncoder();

export const HASH_DOMAINS = {
  ACCOUNT: encoder.encode('vizor-vault/account/v1\0'),
  REQUEST: encoder.encode('vizor-vault/request/v1\0'),
  INDEPENDENT_REQUEST: encoder.encode('vizor-vault/independent-request/v1\0'),
  ACCOUNT_PQ_KEYS: encoder.encode('vizor-vault/account-pq-keys/v1\0'),
  ACCOUNT_SHIELDED_PQ_KEYS: encoder.encode('vizor-vault/account-shielded-pq-keys/v1\0'),
} as const;

export enum NetworkId {
  Mainnet = 1,
  Testnet = 2,
}

export enum PoolId {
  Transparent = 1,
  Sapling = 2,
  Orchard = 3,
  Ironwood = 4,
  QuantumSafe = 5,
}

export enum SaplingProofKeyScope {
  External = 0,
  Internal = 1,
}

export const PQ_PUBLIC_KEY_BYTES = 40;
export const PQ_SIGNATURE_BYTES = 7812;
export const SAPLING_PROOF_KEY_BYTES = 64;
export const MAX_UFVK_BYTES = 1024;
export const MAX_DISPLAY_NAME_BYTES = 64;
export const MAX_PQ_KEYS = 10;
export const MAX_PQ_INPUTS = 16;
export const MAX_MEMBERS = 64;
export const MAX_ACTION_SIGNATURES = 64;
export const MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES = 817;
export const MAX_SIGNING_ENVELOPE_BYTES = 131_072;
export const PENDING_PQ_RESPONSE_ENVELOPE_BYTES = MAX_SIGNING_ENVELOPE_BYTES;
export const MAX_PCZT_BYTES = MAX_SIGNING_ENVELOPE_BYTES / 2; // 65,536
export const MAX_SIGNING_TOTAL_PCZT_BYTES = 130_843;

export const ZATOSHIS_PER_ZEC = 100_000_000n;
export const MAX_ZATOSHIS = 21_000_000n * ZATOSHIS_PER_ZEC; // 2,100,000,000,000,000 zatoshis

export class AmountValidationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'AmountValidationError';
  }
}

/**
 * Strictly parses a human ZEC decimal string into positive zatoshis without
 * floating-point precision loss, silent defaults, or 64-bit wrapping.
 */
export function zecStringToZatoshis(amountZec: string): bigint {
  if (typeof amountZec !== 'string') {
    throw new AmountValidationError('Enter a valid positive ZEC amount.');
  }
  const cleaned = amountZec.trim();
  if (cleaned.length === 0) {
    throw new AmountValidationError('Enter a ZEC amount greater than 0.');
  }
  if (cleaned.startsWith('-')) {
    throw new AmountValidationError('Amount must be greater than 0 ZEC.');
  }
  if (!/^(?:\d+(?:\.\d+)?|\.\d+)$/.test(cleaned)) {
    throw new AmountValidationError('Enter a valid positive ZEC amount (for example, 0.25).');
  }
  const [wholeRaw = '0', fracRaw = ''] = cleaned.split('.');
  if (fracRaw.length > 8) {
    throw new AmountValidationError(
      'ZEC amounts support at most 8 decimal places (1 zatoshi minimum).'
    );
  }
  const zat = BigInt(wholeRaw || '0') * ZATOSHIS_PER_ZEC + BigInt(fracRaw.padEnd(8, '0'));
  if (zat <= 0n) {
    throw new AmountValidationError('Amount must be greater than 0 ZEC.');
  }
  if (zat > MAX_ZATOSHIS) {
    throw new AmountValidationError('Amount exceeds the 21,000,000 ZEC maximum supply.');
  }
  return zat;
}

export function validateZatoshis(amountZat: bigint): bigint {
  if (typeof amountZat !== 'bigint' || amountZat <= 0n) {
    throw new AmountValidationError('Amount must be greater than 0 zatoshis.');
  }
  if (amountZat > MAX_ZATOSHIS) {
    throw new AmountValidationError('Amount exceeds the 21,000,000 ZEC maximum supply.');
  }
  return amountZat;
}

export function formatZatoshisAsZec(zatoshis: bigint): string {
  validateZatoshis(zatoshis);
  const whole = zatoshis / ZATOSHIS_PER_ZEC;
  const rem = zatoshis % ZATOSHIS_PER_ZEC;
  if (rem === 0n) {
    return `${whole}`;
  }
  const padded = rem.toString().padStart(8, '0');
  const trimmed = padded.replace(/0+$/, '');
  const frac = trimmed.length < 2 ? padded.slice(0, 2) : trimmed;
  return `${whole}.${frac}`;
}

export function poolSignatureBytes(pool: PoolId): number {
  return pool === PoolId.QuantumSafe ? PQ_SIGNATURE_BYTES : 64;
}

export function poolLabel(pool: PoolId): string {
  switch (pool) {
    case PoolId.Transparent:
      return 'Transparent';
    case PoolId.Sapling:
      return 'Sapling';
    case PoolId.Orchard:
      return 'Orchard';
    case PoolId.Ironwood:
      return 'Ironwood';
    case PoolId.QuantumSafe:
      return 'Post-quantum';
  }
}

export function networkLabel(network: NetworkId): string {
  return network === NetworkId.Mainnet ? 'Mainnet' : 'Testnet';
}

export function bytesToHex(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, '0');
  }
  return out;
}

export function hexToBytes(hex: string): Uint8Array {
  const clean = hex.trim().replace(/^0x/i, '');
  if (clean.length % 2 !== 0) throw new Error('Odd hex length');
  if (clean.length > 0 && !/^[0-9a-fA-F]+$/.test(clean)) {
    throw new Error('Invalid hex character');
  }
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

function domainHash(domain: Uint8Array, preimage: Uint8Array): Uint8Array {
  const combined = new Uint8Array(domain.length + preimage.length);
  combined.set(domain, 0);
  combined.set(preimage, domain.length);
  return sha256(combined);
}

export function validateCanonicalUfvk(ufvk: string): void {
  const bytes = encoder.encode(ufvk);
  if (bytes.length === 0 || bytes.length > MAX_UFVK_BYTES) {
    throw new Error(`Invalid canonical UFVK byte length: ${bytes.length}`);
  }
  for (let i = 0; i < ufvk.length; i++) {
    if (ufvk.charCodeAt(i) > 0x7f) {
      throw new Error('Invalid non-ASCII character in canonical UFVK');
    }
  }
}

export function validatePczt(pczt: Uint8Array): void {
  if (pczt.length === 0) {
    throw new Error('PCZT cannot be empty');
  }
  if (pczt.length > MAX_PCZT_BYTES) {
    throw new Error(`PCZT exceeds ${MAX_PCZT_BYTES}-byte limit: ${pczt.length}`);
  }
}

export function computeAccountCommitment(
  network: NetworkId,
  accountIndex: number,
  canonicalUfvk: string
): Uint8Array {
  validateCanonicalUfvk(canonicalUfvk);
  const preimage = new ProtoWriter()
    .uint32(1, network)
    .uint32(2, accountIndex)
    .string(3, canonicalUfvk)
    .finish();
  return domainHash(HASH_DOMAINS.ACCOUNT, preimage);
}

export enum RequestFormat {
  Pczt = 0,
  HwksKeySwitch = 1,
  HwksPqShielded = 2,
}

type HwksFormat = RequestFormat.HwksKeySwitch | RequestFormat.HwksPqShielded;

function validateRequestBody(body: Uint8Array, format: RequestFormat): void {
  const hwks = bytesEqual(body.subarray(0, 4), encoder.encode('HWKS'));
  if (format === RequestFormat.Pczt) {
    if (hwks) throw new Error('HWKS body requires a typed request');
    return validatePczt(body);
  }
  if (format !== RequestFormat.HwksKeySwitch && format !== RequestFormat.HwksPqShielded) {
    throw new Error('Unknown HWKS request format');
  }
  const kind = format === RequestFormat.HwksKeySwitch ? 1 : 3;
  if (!hwks || body.length > 16 * 1024 || body[4] !== 16 || body[5] !== kind) {
    throw new Error('Invalid HWKS request body');
  }
}

export function computeRequestDigest(
  requestId: Uint8Array,
  network: NetworkId,
  accountCommitment: Uint8Array,
  body: Uint8Array,
  format: RequestFormat = RequestFormat.Pczt
): Uint8Array {
  if (requestId.length !== 32) throw new Error('requestId must be 32 bytes');
  if (accountCommitment.length !== 32) throw new Error('accountCommitment must be 32 bytes');
  validateRequestBody(body, format);
  const preimage = new ProtoWriter()
    .bytes(1, requestId)
    .uint32(2, network)
    .bytes(3, accountCommitment)
    .bytes(4, body)
    .uint32(5, format)
    .finish();
  return domainHash(HASH_DOMAINS.REQUEST, preimage);
}

export type SigningRoundChild = {
  ordinal: number;
  requestId: Uint8Array;
  requestDigest: Uint8Array;
} & ({ pczt: Uint8Array } | { format: HwksFormat; hwks: Uint8Array });

export function computeRoundDigest(
  operationId: Uint8Array,
  network: NetworkId,
  accountCommitment: Uint8Array,
  children: readonly SigningRoundChild[]
): Uint8Array {
  const w = new ProtoWriter()
    .bytes(1, operationId)
    .uint32(2, network)
    .bytes(3, accountCommitment);
  for (const child of children) {
    const childBytes = new ProtoWriter()
      .uint32(1, child.ordinal)
      .bytes(2, child.requestId)
      .bytes(3, child.requestDigest)
      .finish();
    w.bytes(4, childBytes);
  }
  return domainHash(HASH_DOMAINS.INDEPENDENT_REQUEST, w.finish());
}

export interface AccountPqKeys {
  scheme: number;
  profile: number;
  startIndex: number;
  publicKeys: Uint8Array[];
  bindingSignature: Uint8Array;
  bindingVerified: boolean | null;
}

export interface AccountExport {
  network: NetworkId;
  accountIndex: number;
  seedFingerprint: Uint8Array;
  canonicalUfvk: string;
  accountCommitment: Uint8Array;
  displayName?: string;
  pqKeys?: AccountPqKeys;
  /**
   * True when the export carries NU9 shielded keys whose binding signature verified.
   * The keys themselves stay in `rawProtobuf` for the WASM engine.
   */
  shieldedPqKeysVerified?: boolean;
  /** Derived transparent P2PKH external child 0/0 address if UFVK contains a transparent key. */
  derivedTransparentAddress?: string;
  /** Optional known Orchard Unified Address (provided for bundled sample account). */
  sampleUnifiedAddress?: string;
  /** Marks synthetic accounts used by test fixtures. */
  isSample?: boolean;
  /** Exact canonical `Account` Protobuf bytes for passing to the Phase 2 WASM engine. */
  rawProtobuf?: Uint8Array;
}

/** The account can build the NU9 key upgrade, payments and its hybrid address. */
export function hasShieldedPqKeys(account: AccountExport | null | undefined): boolean {
  return account?.shieldedPqKeysVerified === true;
}

export function hasVerifiedPqKeys(
  account: AccountExport | null | undefined
): account is AccountExport & { pqKeys: AccountPqKeys & { bindingVerified: true } } {
  return Boolean(
    account?.pqKeys &&
      account.pqKeys.bindingVerified === true &&
      account.pqKeys.publicKeys.length > 0
  );
}

function parseNetwork(value: number): NetworkId {
  if (value === NetworkId.Mainnet) return NetworkId.Mainnet;
  if (value === NetworkId.Testnet) return NetworkId.Testnet;
  throw new Error(`Unsupported network ID: ${value}`);
}

function expectWire(actual: number, expected: number, field: number): void {
  if (actual !== expected) {
    throw new ProtoError(`Wrong wire type ${actual} for field ${field}`);
  }
}

function expectFixed(bytes: Uint8Array, len: number, label: string): Uint8Array {
  if (bytes.length !== len) {
    throw new ProtoError(`Expected ${len} bytes for ${label}, got ${bytes.length}`);
  }
  return bytes.slice();
}

export function decodeAccountExportProtobuf(body: Uint8Array): AccountExport {
  if (body.length === 0 || body.length > MAX_ACCOUNT_BODY_BYTES) {
    throw new Error('Account export exceeds 2048-byte bound');
  }
  const r = new ProtoReader(body);
  let lastField = 0;
  let network: NetworkId | undefined;
  let accountIndex = 0;
  let seedFingerprint: Uint8Array | undefined;
  let canonicalUfvk: string | undefined;
  let accountCommitment: Uint8Array | undefined;
  let displayName: string | undefined;
  let rawPq: Uint8Array | undefined;
  let rawPqSig: Uint8Array | undefined;
  let rawShielded: Uint8Array | undefined;

  while (!r.done) {
    const { fieldNumber, wireType } = r.readTag();
    if (fieldNumber <= lastField) {
      throw new ProtoError(`Non-canonical field order: ${fieldNumber}`);
    }
    lastField = fieldNumber;
    switch (fieldNumber) {
      case 2:
        expectWire(wireType, WIRE_VARINT, 2);
        network = parseNetwork(r.readVarint());
        break;
      case 3:
        expectWire(wireType, WIRE_VARINT, 3);
        accountIndex = r.readVarint();
        if (accountIndex === 0) throw new ProtoError('Non-canonical zero account_index');
        break;
      case 4:
        expectWire(wireType, WIRE_BYTES, 4);
        seedFingerprint = expectFixed(r.readBytes(), 32, 'seed_fingerprint');
        break;
      case 5: {
        expectWire(wireType, WIRE_BYTES, 5);
        const ufvkBytes = r.readBytes();
        if (ufvkBytes.length === 0 || ufvkBytes.length > MAX_UFVK_BYTES) {
          throw new Error(`Invalid canonical UFVK byte length: ${ufvkBytes.length}`);
        }
        canonicalUfvk = decodeUtf8(ufvkBytes);
        validateCanonicalUfvk(canonicalUfvk);
        break;
      }
      case 6:
        expectWire(wireType, WIRE_BYTES, 6);
        accountCommitment = expectFixed(r.readBytes(), 32, 'account_commitment');
        break;
      case 21:
        expectWire(wireType, WIRE_BYTES, 21);
        displayName = r.readSizedString(MAX_DISPLAY_NAME_BYTES, 'Account display name');
        break;
      case 23:
        expectWire(wireType, WIRE_BYTES, 23);
        rawPq = r.readBytes().slice();
        break;
      case 24:
        expectWire(wireType, WIRE_BYTES, 24);
        rawPqSig = expectFixed(r.readBytes(), 64, 'pq_binding_signature');
        break;
      case 25:
        expectWire(wireType, WIRE_BYTES, 25);
        rawShielded = r.readBytes();
        break;
      default:
        throw new ProtoError(`Unknown Account field ${fieldNumber}`);
    }
  }
  r.expectEnd();

  if (network === undefined) throw new Error('Missing Account network');
  if (accountIndex !== 0) throw new Error(`Unsupported account index: ${accountIndex}`);
  if (!seedFingerprint) throw new Error('Missing Account seed_fingerprint');
  if (canonicalUfvk === undefined) throw new Error('Missing Account canonical_ufvk');
  if (!accountCommitment) throw new Error('Missing Account account_commitment');

  const expectedCommitment = computeAccountCommitment(network, accountIndex, canonicalUfvk);
  if (!bytesEqual(accountCommitment, expectedCommitment)) {
    throw new Error('Account commitment digest mismatch');
  }

  const expectedUfvkNetwork = network === NetworkId.Mainnet ? 'mainnet' : 'testnet';
  let derivedTransparentAddress: string | undefined;
  let transparentPubKey: Uint8Array | undefined;
  let ufvkDecodeError: unknown;
  try {
    const parsedUfvk = decodeUfvk(canonicalUfvk);
    if (parsedUfvk.network !== expectedUfvkNetwork) {
      throw new Error(
        `Account UFVK network mismatch: expected ${expectedUfvkNetwork}, got ${parsedUfvk.network}`
      );
    }
    if (parsedUfvk.transparentAccountPubKey) {
      transparentPubKey = parsedUfvk.transparentAccountPubKey;
      derivedTransparentAddress = deriveTransparentP2pkhAddress(
        parsedUfvk.transparentAccountPubKey,
        parsedUfvk.network
      );
    }
  } catch (err) {
    if (err instanceof Error && err.message.startsWith('Account UFVK network mismatch')) {
      throw err;
    }
    ufvkDecodeError = err;
  }

  // Keep shielded material in the canonical body only. It does not enable ZIP 333.
  let shieldedPqKeysVerified = false;
  if (rawShielded) {
    if (ufvkDecodeError || !transparentPubKey) {
      throw new Error('Shielded key binding requires a transparent account key');
    }
    const keys = new ProtoReader(rawShielded);
    if (keys.readVarint() !== 8 || keys.readVarint() !== 1) {
      throw new ProtoError('Unsupported shielded PQ scheme');
    }
    const fixed = (field: number, length: number) => {
      const tag = keys.readTag();
      if (tag.fieldNumber !== field || tag.wireType !== WIRE_BYTES) {
        throw new ProtoError('Invalid shielded PQ field');
      }
      const value = keys.readBytes();
      if (value.length !== length) throw new ProtoError('Invalid shielded PQ width');
      return value;
    };
    const publicKey = fixed(2, 36);
    const secret = fixed(3, 32);
    const signature = fixed(4, 64);
    keys.expectEnd();
    const digest = sha256.create()
      .update(HASH_DOMAINS.ACCOUNT_SHIELDED_PQ_KEYS)
      .update(accountCommitment)
      .update(seedFingerprint)
      .update(Uint8Array.of(1, 0))
      .update(publicKey)
      .update(secret)
      .digest();
    if (!verifyPqBindingSignature(digest, signature, transparentPubKey)) {
      throw new Error('Invalid shielded PQ key binding signature');
    }
    shieldedPqKeysVerified = true;
  }

  let pqKeys: AccountPqKeys | undefined;
  if (rawPq) {
    if (!rawPqSig) throw new Error('Missing PQ binding signature (field 24)');
    const pr = new ProtoReader(rawPq);
    let lastPqField = 0;
    let scheme = 0;
    let profile = 0;
    let startIndex = 0;
    const publicKeys: Uint8Array[] = [];
    while (!pr.done) {
      const { fieldNumber, wireType } = pr.readTag();
      if (fieldNumber < lastPqField || (fieldNumber === lastPqField && fieldNumber !== 4)) {
        throw new ProtoError(`Non-canonical PqKeys field order: ${fieldNumber}`);
      }
      lastPqField = fieldNumber;
      switch (fieldNumber) {
        case 1:
          expectWire(wireType, WIRE_VARINT, 1);
          scheme = pr.readVarint();
          if (scheme === 0) throw new ProtoError('Non-canonical zero scheme');
          break;
        case 2:
          expectWire(wireType, WIRE_VARINT, 2);
          profile = pr.readVarint();
          if (profile === 0) throw new ProtoError('Non-canonical zero profile');
          break;
        case 3:
          expectWire(wireType, WIRE_VARINT, 3);
          startIndex = pr.readVarint();
          if (startIndex === 0) throw new ProtoError('Non-canonical zero start_index');
          break;
        case 4:
          expectWire(wireType, WIRE_BYTES, 4);
          if (publicKeys.length >= MAX_PQ_KEYS) {
            throw new Error('PQ key list exceeds limit');
          }
          publicKeys.push(expectFixed(pr.readBytes(), PQ_PUBLIC_KEY_BYTES, 'pq_public_key'));
          break;
        default:
          throw new ProtoError(`Unknown PqKeys field ${fieldNumber}`);
      }
    }
    pr.expectEnd();
    if (scheme !== 1 || profile !== 0 || startIndex !== 0) {
      throw new Error('Unsupported PQ key parameters');
    }
    if (publicKeys.length === 0) throw new Error('Empty PQ key list');

    if (ufvkDecodeError || !transparentPubKey) {
      throw new Error(
        'Post-quantum key binding requires a valid UFVK with a transparent account key'
      );
    }

    const preimage = new Uint8Array(
      HASH_DOMAINS.ACCOUNT_PQ_KEYS.length + accountCommitment.length + rawPq.length
    );
    preimage.set(HASH_DOMAINS.ACCOUNT_PQ_KEYS, 0);
    preimage.set(accountCommitment, HASH_DOMAINS.ACCOUNT_PQ_KEYS.length);
    preimage.set(rawPq, HASH_DOMAINS.ACCOUNT_PQ_KEYS.length + accountCommitment.length);
    const digest = sha256(preimage);
    const bindingVerified = verifyPqBindingSignature(digest, rawPqSig, transparentPubKey);
    if (!bindingVerified) {
      throw new Error('Invalid post-quantum key binding signature');
    }

    pqKeys = {
      scheme,
      profile,
      startIndex,
      publicKeys,
      bindingSignature: rawPqSig,
      bindingVerified: true,
    };
  } else if (rawPqSig) {
    throw new Error('Unexpected PQ binding signature without PQ keys');
  }

  return {
    network,
    accountIndex,
    seedFingerprint,
    canonicalUfvk,
    accountCommitment,
    displayName,
    pqKeys,
    ...(shieldedPqKeysVerified ? { shieldedPqKeysVerified } : {}),
    derivedTransparentAddress,
    rawProtobuf: body.slice(),
  };
}

export function decodeAccountExportFrame(frame: Uint8Array): AccountExport {
  const reassembler = new QrFrameReassembler([MessageKind.Account]);
  const res = reassembler.receive(frame);
  if (res.status !== 'complete' || !res.payload) {
    throw new Error('Account QR is multi-part; feed all frames through QrFrameReassembler');
  }
  return decodeAccountExportProtobuf(res.payload);
}

export interface SigningRoundRequest {
  operationId: Uint8Array;
  network: NetworkId;
  accountCommitment: Uint8Array;
  children: SigningRoundChild[];
  roundDigest: Uint8Array;
}

export function createSigningRoundRequest(params: {
  operationId: Uint8Array;
  network: NetworkId;
  accountCommitment: Uint8Array;
  pczt: Uint8Array;
  requestId: Uint8Array;
}): SigningRoundRequest {
  if (params.operationId.length !== 32) throw new Error('operationId must be 32 bytes');
  if (params.requestId.length !== 32) throw new Error('requestId must be 32 bytes');
  if (params.accountCommitment.length !== 32) throw new Error('accountCommitment must be 32 bytes');
  validatePczt(params.pczt);

  const requestDigest = computeRequestDigest(
    params.requestId,
    params.network,
    params.accountCommitment,
    params.pczt
  );
  const children: SigningRoundChild[] = [
    {
      ordinal: 0,
      requestId: params.requestId.slice(),
      pczt: params.pczt.slice(),
      requestDigest,
    },
  ];
  const roundDigest = computeRoundDigest(
    params.operationId,
    params.network,
    params.accountCommitment,
    children
  );
  return {
    operationId: params.operationId.slice(),
    network: params.network,
    accountCommitment: params.accountCommitment.slice(),
    children,
    roundDigest,
  };
}

export function encodeSigningRoundRequestProtobuf(req: SigningRoundRequest): Uint8Array {
  const w = new ProtoWriter()
    .bytes(2, req.operationId)
    .uint32(3, req.network)
    .bytes(4, req.accountCommitment);

  for (const child of req.children) {
    const childBytes = new ProtoWriter()
      .uint32(1, child.ordinal)
      .bytes(2, child.requestId)
      .bytes(3, 'hwks' in child ? child.hwks : child.pczt)
      .bytes(4, child.requestDigest)
      .uint32(5, 'hwks' in child ? child.format : RequestFormat.Pczt)
      .finish();
    w.bytes(9, childBytes);
  }
  return w.finish();
}

export function decodeSigningRoundRequestProtobuf(body: Uint8Array): SigningRoundRequest {
  if (body.length === 0 || body.length > MAX_SIGNING_ENVELOPE_BYTES) {
    throw new Error(`SigningRequest body exceeds ${MAX_SIGNING_ENVELOPE_BYTES}-byte envelope limit`);
  }
  const r = new ProtoReader(body);
  let lastField = 0;
  let operationId: Uint8Array | undefined;
  let network: NetworkId | undefined;
  let accountCommitment: Uint8Array | undefined;
  const rawChildren: Uint8Array[] = [];

  while (!r.done) {
    const { fieldNumber, wireType } = r.readTag();
    if (fieldNumber < lastField || (fieldNumber === lastField && fieldNumber !== 9)) {
      throw new ProtoError(`Non-canonical SigningRequest field order: ${fieldNumber}`);
    }
    lastField = fieldNumber;
    switch (fieldNumber) {
      case 2:
        expectWire(wireType, WIRE_BYTES, 2);
        operationId = expectFixed(r.readBytes(), 32, 'operation_id');
        break;
      case 3:
        expectWire(wireType, WIRE_VARINT, 3);
        network = parseNetwork(r.readVarint());
        break;
      case 4:
        expectWire(wireType, WIRE_BYTES, 4);
        accountCommitment = expectFixed(r.readBytes(), 32, 'account_commitment');
        break;
      case 9:
        expectWire(wireType, WIRE_BYTES, 9);
        if (rawChildren.length >= MAX_MEMBERS) throw new Error('Too many request members');
        rawChildren.push(r.readBytes());
        break;
      default:
        throw new ProtoError(`Unknown SigningRequest field ${fieldNumber}`);
    }
  }
  r.expectEnd();

  if (!operationId) throw new Error('Missing SigningRequest operation_id');
  if (network === undefined) throw new Error('Missing SigningRequest network');
  if (!accountCommitment) throw new Error('Missing SigningRequest account_commitment');
  if (rawChildren.length === 0) throw new Error('Signing round request has no members');

  let totalPcztBytes = 0;
  const seenRequestIds = new Set<string>();
  const seenRequestDigests = new Set<string>();

  const children: SigningRoundChild[] = rawChildren.map((slice, idx) => {
    const cr = new ProtoReader(slice);
    let lastChildField = 0;
    let ordinal = 0;
    let requestId: Uint8Array | undefined;
    let format: RequestFormat = RequestFormat.Pczt;
    let bodyBytes: Uint8Array | undefined;
    let requestDigest: Uint8Array | undefined;

    while (!cr.done) {
      const { fieldNumber, wireType } = cr.readTag();
      if (fieldNumber <= lastChildField) {
        throw new ProtoError(`Non-canonical Transaction field order: ${fieldNumber}`);
      }
      lastChildField = fieldNumber;
      switch (fieldNumber) {
        case 1:
          expectWire(wireType, WIRE_VARINT, 1);
          ordinal = cr.readVarint();
          if (ordinal === 0) throw new ProtoError('Non-canonical zero ordinal');
          break;
        case 2:
          expectWire(wireType, WIRE_BYTES, 2);
          requestId = expectFixed(cr.readBytes(), 32, 'request_id');
          break;
        case 3:
          expectWire(wireType, WIRE_BYTES, 3);
          bodyBytes = cr.readBytes().slice();
          break;
        case 4:
          expectWire(wireType, WIRE_BYTES, 4);
          requestDigest = expectFixed(cr.readBytes(), 32, 'request_digest');
          break;
        case 5:
          expectWire(wireType, WIRE_VARINT, 5);
          format = cr.readVarint();
          if (rawChildren.length !== 1 ||
              (format !== RequestFormat.HwksKeySwitch && format !== RequestFormat.HwksPqShielded)) {
            throw new ProtoError('Invalid HWKS request format or member count');
          }
          break;
        default:
          throw new ProtoError(`Unknown Transaction field ${fieldNumber}`);
      }
    }
    cr.expectEnd();

    if (ordinal !== idx) throw new Error(`Non-canonical child ordinal ${ordinal}`);
    if (!requestId) throw new Error('Missing Transaction request_id');
    if (!bodyBytes) throw new Error('Missing Transaction body');
    validateRequestBody(bodyBytes, format);
    totalPcztBytes += bodyBytes.length;
    if (totalPcztBytes > MAX_SIGNING_TOTAL_PCZT_BYTES) {
      throw new Error(
        `Aggregate SigningRequest PCZT bytes exceed ${MAX_SIGNING_TOTAL_PCZT_BYTES}-byte limit`
      );
    }
    if (!requestDigest) throw new Error('Missing Transaction request_digest');
    const expected = computeRequestDigest(requestId, network, accountCommitment, bodyBytes, format);
    if (!bytesEqual(requestDigest, expected)) {
      throw new Error('Child request digest mismatch');
    }

    const requestIdHex = bytesToHex(requestId);
    const requestDigestHex = bytesToHex(requestDigest);
    if (seenRequestIds.has(requestIdHex) || seenRequestDigests.has(requestDigestHex)) {
      throw new Error('Duplicate child request ID or digest in signing round');
    }
    seenRequestIds.add(requestIdHex);
    seenRequestDigests.add(requestDigestHex);

    return format === RequestFormat.Pczt
      ? { ordinal, requestId, pczt: bodyBytes, requestDigest }
      : { ordinal, requestId, format, hwks: bodyBytes, requestDigest };
  });

  const roundDigest = computeRoundDigest(operationId, network, accountCommitment, children);
  return { operationId, network, accountCommitment, children, roundDigest };
}

export function createRequestFrameEncoder(
  req: SigningRoundRequest,
  maxFragmentBytes: number
): QrFrameEncoder {
  const body = encodeSigningRoundRequestProtobuf(req);
  // Validate against strict request schema/bounds before emitting QR frames.
  decodeSigningRoundRequestProtobuf(body);
  return new QrFrameEncoder(MessageKind.RoundRequest, body, maxFragmentBytes);
}

export interface ActionSignature {
  pool: PoolId;
  actionIndex: number;
  signature: Uint8Array;
}

export interface SigningRoundResponse {
  operationId: Uint8Array;
  network: NetworkId;
  accountCommitment: Uint8Array;
  roundDigest: Uint8Array;
  aggregateReviewHash: Uint8Array;
  children: ActionSignature[][];
  shieldedAuthorization?: { format: HwksFormat; bytes: Uint8Array };
  saplingProofKeys: { scope: SaplingProofKeyScope; key: Uint8Array }[];
}

export function decodeSigningRoundResponseProtobuf(
  body: Uint8Array,
  options?: { pendingBonsai?: boolean; pendingFormat?: RequestFormat }
): SigningRoundResponse {
  const format = options?.pendingFormat ?? RequestFormat.Pczt;
  const envelopeLimit =
    format === RequestFormat.Pczt && options?.pendingBonsai === false
      ? ORDINARY_RESPONSE_ENVELOPE_BYTES
      : PENDING_PQ_RESPONSE_ENVELOPE_BYTES;
  if (body.length === 0 || body.length > envelopeLimit) {
    throw new Error(`SigningResponse body exceeds ${envelopeLimit}-byte envelope limit`);
  }

  const r = new ProtoReader(body);
  let lastField = 0;
  let operationId: Uint8Array | undefined;
  let network: NetworkId | undefined;
  let accountCommitment: Uint8Array | undefined;
  let roundDigest: Uint8Array | undefined;
  let aggregateReviewHash: Uint8Array | undefined;
  const rawMembers: Uint8Array[] = [];
  const rawProofKeys: Uint8Array[] = [];

  while (!r.done) {
    const { fieldNumber, wireType } = r.readTag();
    const repeatable = fieldNumber === 10 || fieldNumber === 11;
    if (fieldNumber < lastField || (fieldNumber === lastField && !repeatable)) {
      throw new ProtoError(`Non-canonical SigningResponse field order: ${fieldNumber}`);
    }
    lastField = fieldNumber;
    switch (fieldNumber) {
      case 2:
        expectWire(wireType, WIRE_BYTES, 2);
        operationId = expectFixed(r.readBytes(), 32, 'operation_id');
        break;
      case 3:
        expectWire(wireType, WIRE_VARINT, 3);
        network = parseNetwork(r.readVarint());
        break;
      case 4:
        expectWire(wireType, WIRE_BYTES, 4);
        accountCommitment = expectFixed(r.readBytes(), 32, 'account_commitment');
        break;
      case 7:
        expectWire(wireType, WIRE_BYTES, 7);
        roundDigest = expectFixed(r.readBytes(), 32, 'round_digest');
        break;
      case 8:
        expectWire(wireType, WIRE_BYTES, 8);
        aggregateReviewHash = expectFixed(r.readBytes(), 32, 'aggregate_review_hash');
        break;
      case 10:
        expectWire(wireType, WIRE_BYTES, 10);
        if (rawMembers.length >= MAX_MEMBERS) throw new Error('Too many response members');
        rawMembers.push(r.readBytes());
        break;
      case 11:
        expectWire(wireType, WIRE_BYTES, 11);
        if (rawProofKeys.length >= 2) throw new Error('Too many Sapling proof keys');
        rawProofKeys.push(r.readBytes());
        break;
      default:
        throw new ProtoError(`Unknown SigningResponse field ${fieldNumber}`);
    }
  }
  r.expectEnd();

  if (!operationId) throw new Error('Missing SigningResponse operation_id');
  if (network === undefined) throw new Error('Missing SigningResponse network');
  if (!accountCommitment) throw new Error('Missing SigningResponse account_commitment');
  if (!roundDigest) throw new Error('Missing SigningResponse round_digest');
  if (!aggregateReviewHash) throw new Error('Missing SigningResponse aggregate_review_hash');
  if (rawMembers.length === 0) throw new Error('Empty response member list');

  if (format !== RequestFormat.Pczt) {
    if (format !== RequestFormat.HwksKeySwitch && format !== RequestFormat.HwksPqShielded) {
      throw new Error('Unknown pending request format');
    }
    if (rawMembers.length !== 1 || rawProofKeys.length !== 0) {
      throw new Error('Invalid HWKS response shape');
    }
    const member = new ProtoReader(rawMembers[0]);
    const { fieldNumber, wireType } = member.readTag();
    if (fieldNumber !== (format === RequestFormat.HwksKeySwitch ? 5 : 4)) {
      throw new Error('Wrong HWKS authorization kind');
    }
    expectWire(wireType, WIRE_BYTES, fieldNumber);
    const bytes = member.readBytes().slice();
    member.expectEnd();
    if (!bytes.length || (format === RequestFormat.HwksPqShielded && bytes.length !== 8954)) {
      throw new Error('Invalid HWKS authorization size');
    }
    return {
      operationId, network, accountCommitment, roundDigest, aggregateReviewHash,
      children: [[]], saplingProofKeys: [], shieldedAuthorization: { format, bytes },
    };
  }

  let totalSignatures = 0;
  let pqCount = 0;
  let hasSapling = false;

  const children: ActionSignature[][] = rawMembers.map((memberSlice) => {
    const mr = new ProtoReader(memberSlice);
    let lastMemberField = 0;
    let pools: number[] | undefined;
    let actionIndices: number[] | undefined;
    const signatures: Uint8Array[] = [];

    while (!mr.done) {
      const { fieldNumber, wireType } = mr.readTag();
      if (fieldNumber < lastMemberField || (fieldNumber === lastMemberField && fieldNumber !== 3)) {
        throw new ProtoError(`Non-canonical Member field order: ${fieldNumber}`);
      }
      lastMemberField = fieldNumber;
      switch (fieldNumber) {
        case 1:
          expectWire(wireType, WIRE_BYTES, 1);
          pools = mr.readPackedUint32();
          break;
        case 2:
          expectWire(wireType, WIRE_BYTES, 2);
          actionIndices = mr.readPackedUint32();
          break;
        case 3:
          expectWire(wireType, WIRE_BYTES, 3);
          if (signatures.length >= MAX_ACTION_SIGNATURES) {
            throw new Error('Too many member signatures');
          }
          signatures.push(mr.readBytes().slice());
          break;
        default:
          throw new ProtoError(`Unknown Member field ${fieldNumber}`);
      }
    }
    mr.expectEnd();

    if (!pools || !actionIndices || pools.length === 0) {
      throw new Error('Empty member signature list');
    }
    if (pools.length !== actionIndices.length || pools.length !== signatures.length) {
      throw new Error('Mismatched member signature list lengths');
    }

    totalSignatures += signatures.length;
    if (totalSignatures > MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES) {
      throw new Error(
        `Aggregate response signatures exceed ${MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES} limit`
      );
    }

    let prevPool = -1;
    let prevAction = -1;
    return pools.map((poolVal, idx) => {
      if (poolVal < 1 || poolVal > 5) throw new Error(`Unsupported pool ID: ${poolVal}`);
      const pool = poolVal as PoolId;
      const actionIndex = actionIndices[idx];
      const signature = signatures[idx];
      const expectedLen = poolSignatureBytes(pool);
      if (signature.length !== expectedLen) {
        throw new Error(
          `Expected ${expectedLen}-byte signature for ${poolLabel(pool)}, got ${signature.length}`
        );
      }
      if (pool < prevPool || (pool === prevPool && actionIndex <= prevAction)) {
        throw new Error('Non-canonical action signature ordering');
      }
      if (pool === PoolId.QuantumSafe) {
        pqCount += 1;
        if (pqCount > MAX_PQ_INPUTS) {
          throw new Error(`Bonsai PQ signature count exceeds ${MAX_PQ_INPUTS} limit`);
        }
      }
      if (pool === PoolId.Sapling) {
        hasSapling = true;
      }
      prevPool = pool;
      prevAction = actionIndex;
      return { pool, actionIndex, signature };
    });
  });

  if (options?.pendingBonsai !== undefined && (pqCount !== 0) !== options.pendingBonsai) {
    throw new Error('Unexpected Bonsai signature requirement mismatch for pending request state');
  }
  if (pqCount === 0 && body.length > ORDINARY_RESPONSE_ENVELOPE_BYTES) {
    throw new Error(
      `Ordinary SigningResponse body exceeds ${ORDINARY_RESPONSE_ENVELOPE_BYTES}-byte envelope limit`
    );
  }

  const saplingProofKeys: { scope: SaplingProofKeyScope; key: Uint8Array }[] = rawProofKeys.map(
    (entry) => {
      const kr = new ProtoReader(entry);
      let lastKeyField = 0;
      let scope = SaplingProofKeyScope.External;
      let key: Uint8Array | undefined;
      while (!kr.done) {
        const { fieldNumber, wireType } = kr.readTag();
        if (fieldNumber <= lastKeyField) {
          throw new ProtoError(`Non-canonical ProofKey field order: ${fieldNumber}`);
        }
        lastKeyField = fieldNumber;
        switch (fieldNumber) {
          case 1: {
            expectWire(wireType, WIRE_VARINT, 1);
            const rawScope = kr.readVarint();
            if (rawScope === 0) throw new ProtoError('Non-canonical zero scope');
            if (rawScope !== SaplingProofKeyScope.Internal) {
              throw new Error(`Invalid Sapling proof-key scope: ${rawScope}`);
            }
            scope = SaplingProofKeyScope.Internal;
            break;
          }
          case 2:
            expectWire(wireType, WIRE_BYTES, 2);
            key = kr.readBytes().slice();
            break;
          default:
            throw new ProtoError(`Unknown ProofKey field ${fieldNumber}`);
        }
      }
      kr.expectEnd();
      if (!key || key.length !== SAPLING_PROOF_KEY_BYTES) {
        throw new Error(
          `Expected ${SAPLING_PROOF_KEY_BYTES}-byte Sapling proof key, got ${key?.length ?? 0}`
        );
      }
      return { scope, key };
    }
  );

  if (hasSapling !== (saplingProofKeys.length > 0)) {
    throw new Error('Sapling proof-key presence must match Sapling signatures');
  }
  for (let i = 1; i < saplingProofKeys.length; i++) {
    if (saplingProofKeys[i - 1].scope >= saplingProofKeys[i].scope) {
      throw new Error('Non-canonical or duplicate Sapling proof-key scope ordering');
    }
  }

  return {
    operationId,
    network,
    accountCommitment,
    roundDigest,
    aggregateReviewHash,
    children,
    saplingProofKeys,
  };
}

export function encodeSigningRoundResponseProtobuf(resp: SigningRoundResponse): Uint8Array {
  const w = new ProtoWriter()
    .bytes(2, resp.operationId)
    .uint32(3, resp.network)
    .bytes(4, resp.accountCommitment)
    .bytes(7, resp.roundDigest)
    .bytes(8, resp.aggregateReviewHash);

  if (resp.shieldedAuthorization) {
    const { format, bytes } = resp.shieldedAuthorization;
    if (resp.children.length !== 1 || resp.children[0].length || resp.saplingProofKeys.length) {
      throw new Error('Mixed HWKS authorization');
    }
    const field = format === RequestFormat.HwksKeySwitch ? 5 : 4;
    const body = w.bytes(10, new ProtoWriter().bytes(field, bytes).finish()).finish();
    decodeSigningRoundResponseProtobuf(body, { pendingFormat: format });
    return body;
  }
  for (const sigs of resp.children) {
    const mw = new ProtoWriter()
      .packedUint32(
        1,
        sigs.map((s) => s.pool)
      )
      .packedUint32(
        2,
        sigs.map((s) => s.actionIndex)
      );
    for (const sig of sigs) {
      mw.bytes(3, sig.signature);
    }
    w.bytes(10, mw.finish());
  }
  for (const k of resp.saplingProofKeys) {
    const kw = new ProtoWriter().uint32(1, k.scope).bytes(2, k.key).finish();
    w.bytes(11, kw);
  }
  return w.finish();
}

export type VerificationMode = 'cryptographic' | 'binding-only' | 'simulated';

export interface VerificationResult {
  ok: boolean;
  reason?: string;
  /** True ONLY when real RedPallas or Bonsai cryptographic signature verification passed via WASM. */
  cryptoVerified: boolean;
  /** Verification path that produced this result. */
  verificationMode?: VerificationMode;
  /** What Vault returned. Absent for the action signatures of a PCZT. */
  authorization?: 'key-switch-proof' | 'pq-shielded-signature';
  roundDigestHex: string;
  signatureDigestHex: string;
  reviewHashHex: string;
  signatureCount: number;
  pools: string[];
  network: NetworkId;
  accountShortId: string;
}

export interface VerificationPresentation {
  tone: 'verified' | 'unverified' | 'error';
  title: string;
  subtitle: string;
  bindingStatusLabel: string;
  footnote: string;
}

export function describeVerificationOutcome(result: VerificationResult): VerificationPresentation {
  if (!result.ok) {
    return {
      tone: 'error',
      title: 'Verification failed',
      subtitle: result.reason ?? 'Signed response did not match this request.',
      bindingStatusLabel: 'Mismatch',
      footnote: 'Response rejected fail-closed. No signature was accepted.',
    };
  }
  if (result.cryptoVerified === true) {
    const [title, subtitle] =
      result.authorization === 'key-switch-proof'
        ? ['Key upgrade verified', 'The device proof opens this key upgrade’s commitment for the exact request.']
        : result.authorization === 'pq-shielded-signature'
          ? ['Signature verified', 'The post-quantum signature covers the exact NU9 request.']
          : ['Signature verified', 'Cryptographic proof matched the exact PCZT request.'];
    return {
      tone: 'verified',
      title,
      subtitle,
      bindingStatusLabel: 'Matched',
      footnote: 'Offline verification complete. Real broadcasting happens in Vizor Wallet.',
    };
  }
  if (result.verificationMode === 'simulated') {
    return {
      tone: 'unverified',
      title: 'Simulated response — not cryptographically verified',
      subtitle:
        'Synthetic demo response matched request binding fields only; no cryptographic signature was verified.',
      bindingStatusLabel: 'Binding matched (simulated)',
      footnote:
        'Simulation preview only — scan a signed response QR from Vizor Vault to verify real signatures.',
    };
  }
  return {
    tone: 'unverified',
    title: 'Binding matched — cryptographic verifier unavailable',
    subtitle:
      'Request binding fields matched, but signatures were not cryptographically verified because the offline WASM verifier is unavailable.',
    bindingStatusLabel: 'Binding matched (unverified)',
    footnote:
      'Cryptographic signature verification was not performed. Reload with WASM enabled to verify signatures offline.',
  };
}

/**
 * Matches `examples/wasm/src/lib.rs` per-signature digest:
 * `SHA-256(concat(uint8(pool) || uint32_le(action_index) || signature))`.
 */
export function computeResponseSignatureDigestHex(response: SigningRoundResponse): string {
  if (response.shieldedAuthorization) return bytesToHex(sha256(response.shieldedAuthorization.bytes));
  const chunks: Uint8Array[] = [];
  let totalLen = 0;
  for (const member of response.children) {
    for (const sig of member) {
      const header = new Uint8Array(5);
      header[0] = sig.pool & 0xff;
      new DataView(header.buffer).setUint32(1, sig.actionIndex >>> 0, true);
      chunks.push(header, sig.signature);
      totalLen += 5 + sig.signature.length;
    }
  }
  const concat = new Uint8Array(totalLen);
  let off = 0;
  for (const chunk of chunks) {
    concat.set(chunk, off);
    off += chunk.length;
  }
  return bytesToHex(sha256(concat));
}

/**
 * Binding-only JS fallback verifier. Checks `operation_id`, `network`,
 * `account_commitment`, `round_digest`, and `children.length`.
 * Never claims cryptographic signature verification (`cryptoVerified: false`).
 */
export function verifySigningRoundResponse(
  request: SigningRoundRequest,
  response: SigningRoundResponse,
  options?: { simulated?: boolean }
): VerificationResult {
  const verificationMode: VerificationMode = options?.simulated ? 'simulated' : 'binding-only';
  const roundDigestHex = bytesToHex(response.roundDigest);
  const reviewHashHex = bytesToHex(response.aggregateReviewHash);
  const accountShortId = bytesToHex(response.accountCommitment).slice(0, 8);
  const signatureDigestHex = computeResponseSignatureDigestHex(response);

  const poolsSet = new Set<string>();
  let signatureCount = 0;
  for (const member of response.children) {
    for (const sig of member) {
      signatureCount++;
      poolsSet.add(poolLabel(sig.pool));
    }
  }

  if (request.children.some((child) => 'hwks' in child) || response.shieldedAuthorization) {
    throw new Error('HWKS verification requires the original wallet transaction');
  }
  if (!bytesEqual(response.operationId, request.operationId)) {
    return {
      ok: false,
      cryptoVerified: false,
      verificationMode,
      reason: 'Operation ID mismatch — response does not match the active signing request.',
      roundDigestHex,
      signatureDigestHex,
      reviewHashHex,
      signatureCount,
      pools: [...poolsSet],
      network: response.network,
      accountShortId,
    };
  }
  if (response.network !== request.network) {
    return {
      ok: false,
      cryptoVerified: false,
      verificationMode,
      reason: `Network mismatch — expected ${networkLabel(request.network)}, got ${networkLabel(response.network)}.`,
      roundDigestHex,
      signatureDigestHex,
      reviewHashHex,
      signatureCount,
      pools: [...poolsSet],
      network: response.network,
      accountShortId,
    };
  }
  if (!bytesEqual(response.accountCommitment, request.accountCommitment)) {
    return {
      ok: false,
      cryptoVerified: false,
      verificationMode,
      reason: 'Account commitment mismatch — signed by a different Vault account.',
      roundDigestHex,
      signatureDigestHex,
      reviewHashHex,
      signatureCount,
      pools: [...poolsSet],
      network: response.network,
      accountShortId,
    };
  }
  if (!bytesEqual(response.roundDigest, request.roundDigest)) {
    return {
      ok: false,
      cryptoVerified: false,
      verificationMode,
      reason: 'Request binding digest mismatch — signed payload differs from this PCZT request.',
      roundDigestHex,
      signatureDigestHex,
      reviewHashHex,
      signatureCount,
      pools: [...poolsSet],
      network: response.network,
      accountShortId,
    };
  }
  if (response.children.length !== request.children.length) {
    return {
      ok: false,
      cryptoVerified: false,
      verificationMode,
      reason: `Member count mismatch — expected ${request.children.length}, got ${response.children.length}.`,
      roundDigestHex,
      signatureDigestHex,
      reviewHashHex,
      signatureCount,
      pools: [...poolsSet],
      network: response.network,
      accountShortId,
    };
  }

  return {
    ok: true,
    cryptoVerified: false,
    verificationMode,
    roundDigestHex,
    signatureDigestHex,
    reviewHashHex,
    signatureCount,
    pools: [...poolsSet],
    network: response.network,
    accountShortId,
  };
}
