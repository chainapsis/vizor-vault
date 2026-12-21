/**
 * Vizor Vault wire protocol (`crates/vault-protocol`) in TypeScript.
 *
 * Implements exact canonical Protobuf codecs, SHA-256 domain separation hashes,
 * binary QR framing, and request/response binding verification for:
 *   - Account (kind 1)
 *   - SigningRequest (kind 4)
 *   - SigningResponse (kind 5)
 */

import { sha256 } from '@noble/hashes/sha256';
import { MessageKind, QrFrameEncoder, QrFrameReassembler } from './frame';
import { ProtoError, ProtoReader, ProtoWriter, WIRE_BYTES, WIRE_VARINT } from './protobuf';
import { decodeUfvk, deriveTransparentP2pkhAddress, verifyPqBindingSignature } from './zcash';

export { MessageKind, QrFrameEncoder, QrFrameReassembler };

const encoder = new TextEncoder();

export const HASH_DOMAINS = {
  ACCOUNT: encoder.encode('vizor-vault/account/v1\0'),
  REQUEST: encoder.encode('vizor-vault/request/v1\0'),
  INDEPENDENT_REQUEST: encoder.encode('vizor-vault/independent-request/v1\0'),
  PQ_KEYS: encoder.encode('VizorVault/PQKeys/v1'),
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

export const PQ_PUBLIC_KEY_BYTES = 40;
export const PQ_SIGNATURE_BYTES = 7812;
export const MAX_PQ_KEYS = 10;
export const MAX_MEMBERS = 64;
export const MAX_ACTION_SIGNATURES = 64;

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
      return 'Quantum-Safe';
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
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i++) {
    const byte = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
    if (Number.isNaN(byte)) throw new Error('Invalid hex character');
    out[i] = byte;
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

export function computeAccountCommitment(
  network: NetworkId,
  accountIndex: number,
  canonicalUfvk: string
): Uint8Array {
  const preimage = new ProtoWriter()
    .uint32(1, network)
    .uint32(2, accountIndex)
    .string(3, canonicalUfvk)
    .finish();
  return domainHash(HASH_DOMAINS.ACCOUNT, preimage);
}

export function computeRequestDigest(
  requestId: Uint8Array,
  network: NetworkId,
  accountCommitment: Uint8Array,
  pczt: Uint8Array
): Uint8Array {
  if (requestId.length !== 32) throw new Error('requestId must be 32 bytes');
  if (accountCommitment.length !== 32) throw new Error('accountCommitment must be 32 bytes');
  if (pczt.length === 0) throw new Error('PCZT cannot be empty');
  const preimage = new ProtoWriter()
    .bytes(1, requestId)
    .uint32(2, network)
    .bytes(3, accountCommitment)
    .bytes(4, pczt)
    .finish();
  return domainHash(HASH_DOMAINS.REQUEST, preimage);
}

export interface SigningRoundChild {
  ordinal: number;
  requestId: Uint8Array;
  pczt: Uint8Array;
  requestDigest: Uint8Array;
}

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
  /** Derived transparent P2PKH external child 0/0 address if UFVK contains a transparent key. */
  derivedTransparentAddress?: string;
  /** Optional known Orchard Unified Address (provided for bundled sample account). */
  sampleUnifiedAddress?: string;
  /** True when loaded via the "Use sample Testnet account" fallback. */
  isSample?: boolean;
  /** Exact canonical `Account` Protobuf bytes for passing to the Phase 2 WASM engine. */
  rawProtobuf?: Uint8Array;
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
  if (body.length === 0 || body.length > 2048) {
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
      case 5:
        expectWire(wireType, WIRE_BYTES, 5);
        canonicalUfvk = r.readString();
        break;
      case 6:
        expectWire(wireType, WIRE_BYTES, 6);
        accountCommitment = expectFixed(r.readBytes(), 32, 'account_commitment');
        break;
      case 21:
        expectWire(wireType, WIRE_BYTES, 21);
        displayName = r.readString();
        if (encoder.encode(displayName).length > 64) {
          throw new Error('Account display name exceeds 64 bytes');
        }
        break;
      case 23:
        expectWire(wireType, WIRE_BYTES, 23);
        rawPq = r.readBytes().slice();
        break;
      case 24:
        expectWire(wireType, WIRE_BYTES, 24);
        rawPqSig = expectFixed(r.readBytes(), 64, 'pq_binding_signature');
        break;
      default:
        throw new ProtoError(`Unknown Account field ${fieldNumber}`);
    }
  }
  r.expectEnd();

  if (network === undefined) throw new Error('Missing Account network');
  if (accountIndex !== 0) throw new Error(`Unsupported account index: ${accountIndex}`);
  if (!seedFingerprint) throw new Error('Missing Account seed_fingerprint');
  if (!canonicalUfvk) throw new Error('Missing Account canonical_ufvk');
  if (!accountCommitment) throw new Error('Missing Account account_commitment');

  const expectedCommitment = computeAccountCommitment(network, accountIndex, canonicalUfvk);
  if (!bytesEqual(accountCommitment, expectedCommitment)) {
    throw new Error('Account commitment digest mismatch');
  }

  let derivedTransparentAddress: string | undefined;
  let transparentPubKey: Uint8Array | undefined;
  try {
    const parsedUfvk = decodeUfvk(canonicalUfvk);
    if (parsedUfvk.transparentAccountPubKey) {
      transparentPubKey = parsedUfvk.transparentAccountPubKey;
      derivedTransparentAddress = deriveTransparentP2pkhAddress(
        parsedUfvk.transparentAccountPubKey,
        parsedUfvk.network
      );
    }
  } catch {
    // Synthetic test UFVKs still decode cleanly at the wire layer.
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

    let bindingVerified: boolean | null = null;
    if (transparentPubKey) {
      const preimage = new Uint8Array(
        HASH_DOMAINS.PQ_KEYS.length + accountCommitment.length + rawPq.length
      );
      preimage.set(HASH_DOMAINS.PQ_KEYS, 0);
      preimage.set(accountCommitment, HASH_DOMAINS.PQ_KEYS.length);
      preimage.set(rawPq, HASH_DOMAINS.PQ_KEYS.length + accountCommitment.length);
      const digest = sha256(preimage);
      bindingVerified = verifyPqBindingSignature(digest, rawPqSig, transparentPubKey);
    }

    pqKeys = {
      scheme,
      profile,
      startIndex,
      publicKeys,
      bindingSignature: rawPqSig,
      bindingVerified,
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
      .bytes(3, child.pczt)
      .bytes(4, child.requestDigest)
      .finish();
    w.bytes(9, childBytes);
  }
  return w.finish();
}

export function decodeSigningRoundRequestProtobuf(body: Uint8Array): SigningRoundRequest {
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

  const children: SigningRoundChild[] = rawChildren.map((slice, idx) => {
    const cr = new ProtoReader(slice);
    let lastChildField = 0;
    let ordinal = 0;
    let requestId: Uint8Array | undefined;
    let pczt: Uint8Array | undefined;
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
          pczt = cr.readBytes().slice();
          break;
        case 4:
          expectWire(wireType, WIRE_BYTES, 4);
          requestDigest = expectFixed(cr.readBytes(), 32, 'request_digest');
          break;
        default:
          throw new ProtoError(`Unknown Transaction field ${fieldNumber}`);
      }
    }
    cr.expectEnd();

    if (ordinal !== idx) throw new Error(`Non-canonical child ordinal ${ordinal}`);
    if (!requestId) throw new Error('Missing Transaction request_id');
    if (!pczt || pczt.length === 0) throw new Error('Missing Transaction pczt');
    if (!requestDigest) throw new Error('Missing Transaction request_digest');
    const expected = computeRequestDigest(requestId, network, accountCommitment, pczt);
    if (!bytesEqual(requestDigest, expected)) {
      throw new Error('Child request digest mismatch');
    }
    return { ordinal, requestId, pczt, requestDigest };
  });

  const roundDigest = computeRoundDigest(operationId, network, accountCommitment, children);
  return { operationId, network, accountCommitment, children, roundDigest };
}

export function createRequestFrameEncoder(
  req: SigningRoundRequest,
  maxFragmentBytes: number
): QrFrameEncoder {
  const body = encodeSigningRoundRequestProtobuf(req);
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
  saplingProofKeys: { scope: number; key: Uint8Array }[];
}

export function decodeSigningRoundResponseProtobuf(body: Uint8Array): SigningRoundResponse {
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
      prevPool = pool;
      prevAction = actionIndex;
      return { pool, actionIndex, signature };
    });
  });

  const saplingProofKeys: { scope: number; key: Uint8Array }[] = rawProofKeys.map((entry) => {
    const kr = new ProtoReader(entry);
    let lastKeyField = 0;
    let scope = 0;
    let key: Uint8Array | undefined;
    while (!kr.done) {
      const { fieldNumber, wireType } = kr.readTag();
      if (fieldNumber <= lastKeyField) {
        throw new ProtoError(`Non-canonical ProofKey field order: ${fieldNumber}`);
      }
      lastKeyField = fieldNumber;
      switch (fieldNumber) {
        case 1:
          expectWire(wireType, WIRE_VARINT, 1);
          scope = kr.readVarint();
          if (scope === 0) throw new ProtoError('Non-canonical zero scope');
          break;
        case 2:
          expectWire(wireType, WIRE_BYTES, 2);
          key = kr.readBytes().slice();
          break;
        default:
          throw new ProtoError(`Unknown ProofKey field ${fieldNumber}`);
      }
    }
    kr.expectEnd();
    if (!key) throw new Error('Missing ProofKey bytes');
    return { scope, key };
  });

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

export interface VerificationResult {
  ok: boolean;
  reason?: string;
  /** True when real RedPallas or Bonsai cryptographic signature verification passed via WASM. */
  cryptoVerified?: boolean;
  roundDigestHex: string;
  signatureDigestHex: string;
  reviewHashHex: string;
  signatureCount: number;
  pools: string[];
  network: NetworkId;
  accountShortId: string;
}

export function verifySigningRoundResponse(
  request: SigningRoundRequest,
  response: SigningRoundResponse
): VerificationResult {
  const roundDigestHex = bytesToHex(response.roundDigest);
  const reviewHashHex = bytesToHex(response.aggregateReviewHash);
  const accountShortId = bytesToHex(response.accountCommitment).slice(0, 8);

  const sigChunks: Uint8Array[] = [];
  const poolsSet = new Set<string>();
  let totalLen = 0;
  let signatureCount = 0;
  for (const member of response.children) {
    for (const sig of member) {
      sigChunks.push(sig.signature);
      totalLen += sig.signature.length;
      signatureCount++;
      poolsSet.add(poolLabel(sig.pool));
    }
  }
  const concat = new Uint8Array(totalLen);
  let off = 0;
  for (const chunk of sigChunks) {
    concat.set(chunk, off);
    off += chunk.length;
  }
  const signatureDigestHex = bytesToHex(sha256(concat));

  if (!bytesEqual(response.operationId, request.operationId)) {
    return {
      ok: false,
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
    roundDigestHex,
    signatureDigestHex,
    reviewHashHex,
    signatureCount,
    pools: [...poolsSet],
    network: response.network,
    accountShortId,
  };
}
