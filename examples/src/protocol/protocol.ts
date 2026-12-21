/**
 * Vizor Vault wire protocol (`crates/vault-protocol`) in TypeScript.
 *
 * Implements exact canonical CBOR codecs, SHA-256 domain separation hashes,
 * and request/response binding verification for:
 *   - `vv-account`
 *   - `vv-round-request`
 *   - `vv-round-response`
 */

import { sha256 } from '@noble/hashes/sha256';
import { CborReader, CborWriter, decodeArraySlices, decodeIntKeyMap } from './cbor';
import { UrEncoder, UrReassembler } from './ur';
import { decodeUfvk, deriveTransparentP2pkhAddress, verifyPqBindingSignature } from './zcash';

const encoder = new TextEncoder();

export const HASH_DOMAINS = {
  ACCOUNT: encoder.encode('vizor-vault/account/v1\0'),
  REQUEST: encoder.encode('vizor-vault/request/v1\0'),
  INDEPENDENT_REQUEST: encoder.encode('vizor-vault/independent-request/v1\0'),
  PQ_KEYS: encoder.encode('VizorVault/PQKeys/v1'),
} as const;

export const UR_TYPES = {
  ACCOUNT: 'vv-account',
  ROUND_REQUEST: 'vv-round-request',
  ROUND_RESPONSE: 'vv-round-response',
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
  const preimage = new CborWriter()
    .array(3)
    .uint(network)
    .uint(accountIndex)
    .text(canonicalUfvk)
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
  const preimage = new CborWriter()
    .array(4)
    .bytes(requestId)
    .uint(network)
    .bytes(accountCommitment)
    .bytes(pczt)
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
  const w = new CborWriter()
    .array(4)
    .bytes(operationId)
    .uint(network)
    .bytes(accountCommitment)
    .array(children.length);
  for (const child of children) {
    w.array(3)
      .uint(child.ordinal)
      .bytes(child.requestId)
      .bytes(child.requestDigest);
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
  /** Exact canonical `vv-account` CBOR bytes for passing to the Phase 2 WASM engine. */
  rawCbor?: Uint8Array;
}

function readRequired(map: Map<number, Uint8Array>, key: number): Uint8Array {
  const val = map.get(key);
  if (!val) throw new Error(`Missing required CBOR field ${key}`);
  return val;
}

function readFixedBytes(raw: Uint8Array, expectedLen: number): Uint8Array {
  const r = new CborReader(raw);
  const b = r.bytes();
  r.expectEnd();
  if (b.length !== expectedLen) {
    throw new Error(`Expected ${expectedLen} bytes, got ${b.length}`);
  }
  return b.slice();
}

function readUintField(raw: Uint8Array): number {
  const r = new CborReader(raw);
  const v = r.uint();
  r.expectEnd();
  return v;
}

function readTextField(raw: Uint8Array): string {
  const r = new CborReader(raw);
  const s = r.text();
  r.expectEnd();
  return s;
}

function parseNetwork(value: number): NetworkId {
  if (value === NetworkId.Mainnet) return NetworkId.Mainnet;
  if (value === NetworkId.Testnet) return NetworkId.Testnet;
  throw new Error(`Unsupported network ID: ${value}`);
}

export function decodeAccountExportCbor(body: Uint8Array): AccountExport {
  if (body.length === 0 || body.length > 2048) {
    throw new Error('Account export exceeds 2048-byte bound');
  }
  const fields = decodeIntKeyMap(body);
  const network = parseNetwork(readUintField(readRequired(fields, 2)));
  const accountIndex = readUintField(readRequired(fields, 3));
  if (accountIndex !== 0) {
    throw new Error(`Unsupported account index: ${accountIndex}`);
  }
  const seedFingerprint = readFixedBytes(readRequired(fields, 4), 32);
  const canonicalUfvk = readTextField(readRequired(fields, 5));
  const accountCommitment = readFixedBytes(readRequired(fields, 6), 32);

  const expectedCommitment = computeAccountCommitment(network, accountIndex, canonicalUfvk);
  if (!bytesEqual(accountCommitment, expectedCommitment)) {
    throw new Error('Account commitment digest mismatch');
  }

  let displayName: string | undefined;
  const rawName = fields.get(21);
  if (rawName) {
    displayName = readTextField(rawName);
    if (encoder.encode(displayName).length > 64) {
      throw new Error('Account display name exceeds 64 bytes');
    }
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
    // Non-ZIP316 synthetic UFVKs (e.g. test fixtures) still decode cleanly at the wire layer.
  }

  let pqKeys: AccountPqKeys | undefined;
  const rawPq = fields.get(23);
  const rawPqSig = fields.get(24);
  if (rawPq) {
    if (!rawPqSig) throw new Error('Missing PQ binding signature (field 24)');
    const pqMap = decodeIntKeyMap(rawPq);
    const scheme = readUintField(readRequired(pqMap, 1));
    const profile = readUintField(readRequired(pqMap, 2));
    const startIndex = readUintField(readRequired(pqMap, 3));
    if (scheme !== 1 || profile !== 0 || startIndex !== 0) {
      throw new Error('Unsupported PQ key parameters');
    }
    const keySlices = decodeArraySlices(readRequired(pqMap, 4), MAX_PQ_KEYS);
    if (keySlices.length === 0) throw new Error('Empty PQ key list');
    const publicKeys = keySlices.map((s) => readFixedBytes(s, PQ_PUBLIC_KEY_BYTES));
    const bindingSignature = readFixedBytes(rawPqSig, 64);

    let bindingVerified: boolean | null = null;
    if (transparentPubKey) {
      const preimage = new Uint8Array(
        HASH_DOMAINS.PQ_KEYS.length + accountCommitment.length + rawPq.length
      );
      preimage.set(HASH_DOMAINS.PQ_KEYS, 0);
      preimage.set(accountCommitment, HASH_DOMAINS.PQ_KEYS.length);
      preimage.set(rawPq, HASH_DOMAINS.PQ_KEYS.length + accountCommitment.length);
      const digest = sha256(preimage);
      bindingVerified = verifyPqBindingSignature(digest, bindingSignature, transparentPubKey);
    }

    pqKeys = {
      scheme,
      profile,
      startIndex,
      publicKeys,
      bindingSignature,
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
    rawCbor: body.slice(),
  };
}

export function decodeAccountExportUr(ur: string): AccountExport {
  const reassembler = new UrReassembler([UR_TYPES.ACCOUNT]);
  const res = reassembler.receive(ur);
  if (res.status !== 'complete' || !res.payload) {
    throw new Error('Account UR is multi-part; feed all fragments through UrReassembler');
  }
  return decodeAccountExportCbor(res.payload);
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

export function encodeSigningRoundRequestCbor(req: SigningRoundRequest): Uint8Array {
  const w = new CborWriter()
    .map(4)
    .uint(2)
    .bytes(req.operationId)
    .uint(3)
    .uint(req.network)
    .uint(4)
    .bytes(req.accountCommitment)
    .uint(9)
    .array(req.children.length);

  for (const child of req.children) {
    w.map(4)
      .uint(1)
      .uint(child.ordinal)
      .uint(2)
      .bytes(child.requestId)
      .uint(3)
      .bytes(child.pczt)
      .uint(4)
      .bytes(child.requestDigest);
  }
  return w.finish();
}

export function decodeSigningRoundRequestCbor(body: Uint8Array): SigningRoundRequest {
  const fields = decodeIntKeyMap(body);
  const operationId = readFixedBytes(readRequired(fields, 2), 32);
  const network = parseNetwork(readUintField(readRequired(fields, 3)));
  const accountCommitment = readFixedBytes(readRequired(fields, 4), 32);
  const childSlices = decodeArraySlices(readRequired(fields, 9), MAX_MEMBERS);
  if (childSlices.length === 0) throw new Error('Signing round request has no members');

  const children: SigningRoundChild[] = childSlices.map((slice, idx) => {
    const cf = decodeIntKeyMap(slice);
    const ordinal = readUintField(readRequired(cf, 1));
    if (ordinal !== idx) throw new Error(`Non-canonical child ordinal ${ordinal}`);
    const requestId = readFixedBytes(readRequired(cf, 2), 32);
    const pcztReader = new CborReader(readRequired(cf, 3));
    const pczt = pcztReader.bytes().slice();
    pcztReader.expectEnd();
    const requestDigest = readFixedBytes(readRequired(cf, 4), 32);
    const expected = computeRequestDigest(requestId, network, accountCommitment, pczt);
    if (!bytesEqual(requestDigest, expected)) {
      throw new Error('Child request digest mismatch');
    }
    return { ordinal, requestId, pczt, requestDigest };
  });

  const roundDigest = computeRoundDigest(operationId, network, accountCommitment, children);
  return { operationId, network, accountCommitment, children, roundDigest };
}

export function createRequestUrEncoder(
  req: SigningRoundRequest,
  maxFragmentBytes: number
): UrEncoder {
  const body = encodeSigningRoundRequestCbor(req);
  return new UrEncoder(UR_TYPES.ROUND_REQUEST, body, maxFragmentBytes);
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

export function decodeSigningRoundResponseCbor(body: Uint8Array): SigningRoundResponse {
  const fields = decodeIntKeyMap(body);
  const operationId = readFixedBytes(readRequired(fields, 2), 32);
  const network = parseNetwork(readUintField(readRequired(fields, 3)));
  const accountCommitment = readFixedBytes(readRequired(fields, 4), 32);
  const roundDigest = readFixedBytes(readRequired(fields, 7), 32);
  const aggregateReviewHash = readFixedBytes(readRequired(fields, 8), 32);

  const memberSlices = decodeArraySlices(readRequired(fields, 10), MAX_MEMBERS);
  if (memberSlices.length === 0) throw new Error('Empty response member list');

  const children: ActionSignature[][] = memberSlices.map((memberSlice) => {
    const sigSlices = decodeArraySlices(memberSlice, MAX_ACTION_SIGNATURES);
    if (sigSlices.length === 0) throw new Error('Empty member signature list');
    let prevPool = -1;
    let prevAction = -1;
    return sigSlices.map((sigSlice) => {
      const r = new CborReader(sigSlice);
      if (r.array() !== 3) throw new Error('Invalid action signature tuple');
      const poolVal = r.uint();
      if (poolVal < 1 || poolVal > 5) throw new Error(`Unsupported pool ID: ${poolVal}`);
      const pool = poolVal as PoolId;
      const actionIndex = r.uint();
      const signature = r.bytes().slice();
      r.expectEnd();
      const expectedLen = poolSignatureBytes(pool);
      if (signature.length !== expectedLen) {
        throw new Error(`Expected ${expectedLen}-byte signature for ${poolLabel(pool)}, got ${signature.length}`);
      }
      if (pool < prevPool || (pool === prevPool && actionIndex <= prevAction)) {
        throw new Error('Non-canonical action signature ordering');
      }
      prevPool = pool;
      prevAction = actionIndex;
      return { pool, actionIndex, signature };
    });
  });

  const saplingProofKeys: { scope: number; key: Uint8Array }[] = [];
  const rawProofKeys = fields.get(11);
  if (rawProofKeys) {
    const entries = decodeArraySlices(rawProofKeys, 2);
    for (const entry of entries) {
      const r = new CborReader(entry);
      if (r.array() !== 2) throw new Error('Invalid Sapling proof key tuple');
      const scope = r.uint();
      const key = r.bytes().slice();
      r.expectEnd();
      saplingProofKeys.push({ scope, key });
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

export function encodeSigningRoundResponseCbor(resp: SigningRoundResponse): Uint8Array {
  const mapCount = resp.saplingProofKeys.length > 0 ? 7 : 6;
  const w = new CborWriter()
    .map(mapCount)
    .uint(2)
    .bytes(resp.operationId)
    .uint(3)
    .uint(resp.network)
    .uint(4)
    .bytes(resp.accountCommitment)
    .uint(7)
    .bytes(resp.roundDigest)
    .uint(8)
    .bytes(resp.aggregateReviewHash)
    .uint(10)
    .array(resp.children.length);

  for (const sigs of resp.children) {
    w.array(sigs.length);
    for (const sig of sigs) {
      w.array(3).uint(sig.pool).uint(sig.actionIndex).bytes(sig.signature);
    }
  }
  if (resp.saplingProofKeys.length > 0) {
    w.uint(11).array(resp.saplingProofKeys.length);
    for (const k of resp.saplingProofKeys) {
      w.array(2).uint(k.scope).bytes(k.key);
    }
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

  // Hash all canonical signature bytes for a concise verification digest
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
