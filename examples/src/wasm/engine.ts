/**
 * Phase 2 WASM bridge (`examples/wasm/` -> `src/wasm/pkg/`).
 *
 * Provides live PCZT construction for ANY arbitrary scanned Vault UFVK
 * (Orchard/Ironwood + ZIP-333 post-quantum Bonsai) and real cryptographic
 * RedPallas / Bonsai signature verification in browser and Node/Vitest.
 * For accounts that carry NU9 shielded keys it also builds HWKS v16 key
 * upgrade and payment requests, derives the hybrid receive address and
 * verifies the authorization Vault returns.
 */

import initWasm, {
  initSync,
  derive_hybrid_address_from_account,
  derive_unified_address_from_account,
  build_key_upgrade_request_json,
  build_nu9_payment_request_json,
  build_orchard_request_json,
  build_quantum_request_json,
  verify_hwks_response_json,
  verify_round_response_json,
} from './pkg/vizor_demo_wasm.js';
import {
  AccountExport,
  AmountValidationError,
  MAX_ZATOSHIS,
  NetworkId,
  RequestFormat,
  SigningRoundRequest,
  SigningRoundResponse,
  VerificationResult,
  ZATOSHIS_PER_ZEC,
  bytesToHex,
  decodeSigningRoundRequestProtobuf,
  encodeSigningRoundRequestProtobuf,
  encodeSigningRoundResponseProtobuf,
  formatZatoshisAsZec,
  hasShieldedPqKeys,
  hasVerifiedPqKeys,
  hexToBytes,
  validateZatoshis,
  zecStringToZatoshis,
} from '../protocol/protocol';

export {
  AmountValidationError,
  MAX_ZATOSHIS,
  ZATOSHIS_PER_ZEC,
  formatZatoshisAsZec,
  validateZatoshis,
  zecStringToZatoshis,
};

export interface BuiltWasmRequest {
  request: SigningRoundRequest;
  recipientAddress: string;
  feeZat: number;
  inputZat: number;
  changeZat: number;
  pool: 'ironwood' | 'quantum';
  pqPublicKeyHex?: string;
}

interface RawBuiltJson {
  requestProtobufHex: string;
  roundDigestHex: string;
  pcztHex: string;
  recipientAddress: string;
  feeZat: number;
  inputZat: number;
  changeZat: number;
  pool: 'ironwood' | 'quantum';
  pqPublicKeyHex?: string | null;
}

interface RawVerifyJson {
  ok: boolean;
  cryptoVerified: boolean;
  reason?: string | null;
  roundDigestHex: string;
  signatureDigestHex: string;
  network: number;
  accountShortId: string;
  signatureCount: number;
  pool: string;
}

let initialized = false;
let initPromise: Promise<boolean> | null = null;

export function isWasmReady(): boolean {
  return initialized;
}

/**
 * Initializes the WASM module once (browser via fetch URL; Node/Vitest via fs).
 */
export async function initWasmEngine(wasmBytes?: Uint8Array): Promise<boolean> {
  if (initialized) return true;
  if (wasmBytes) {
    initSync({ module: wasmBytes });
    initialized = true;
    return true;
  }
  if (!initPromise) {
    initPromise = (async () => {
      try {
        const wasmUrl = new URL('./pkg/vizor_demo_wasm_bg.wasm', import.meta.url);
        if (typeof window === 'undefined' && wasmUrl.protocol === 'file:') {
          const fs = await import('node:fs');
          const bytes = fs.readFileSync(wasmUrl);
          initSync({ module: bytes });
        } else {
          await initWasm({ module_or_path: wasmUrl });
        }
        initialized = true;
        return true;
      } catch {
        return false;
      }
    })();
  }
  return initPromise;
}

export function deriveReceiveAddress(account: AccountExport): string {
  if (!initialized || !account.rawProtobuf) throw new Error('Account or WASM engine unavailable');
  return derive_unified_address_from_account(account.rawProtobuf);
}

export function buildLiveOrchardRequest(params: {
  account: AccountExport;
  amountZec: string;
  memo: string;
  wrongNetwork: boolean;
}): BuiltWasmRequest {
  if (!initialized) throw new Error('WASM engine not initialized');
  const rawProtobuf = params.account.rawProtobuf;
  if (!rawProtobuf) throw new Error('Account is missing raw canonical Protobuf');

  const amountZat = validateZatoshis(zecStringToZatoshis(params.amountZec));
  const rawJson = build_orchard_request_json(
    rawProtobuf,
    amountZat,
    params.memo.trim(),
    params.wrongNetwork
  );
  const parsed = JSON.parse(rawJson) as RawBuiltJson;
  const request = decodeSigningRoundRequestProtobuf(hexToBytes(parsed.requestProtobufHex));
  return {
    request,
    recipientAddress: parsed.recipientAddress,
    feeZat: parsed.feeZat,
    inputZat: parsed.inputZat,
    changeZat: parsed.changeZat,
    pool: 'ironwood',
  };
}

export function buildLivePostQuantumRequest(params: {
  account: AccountExport;
  amountZec: string;
}): BuiltWasmRequest {
  if (!initialized) throw new Error('WASM engine not initialized');
  const rawProtobuf = params.account.rawProtobuf;
  if (!rawProtobuf) throw new Error('Account is missing raw canonical Protobuf');
  if (!params.account.pqKeys) {
    throw new Error('Account QR does not carry ZIP-333 post-quantum keys');
  }
  if (!hasVerifiedPqKeys(params.account)) {
    throw new Error(
      'Account post-quantum keys are missing a verified transparent binding signature'
    );
  }

  const amountZat = validateZatoshis(zecStringToZatoshis(params.amountZec));
  const rawJson = build_quantum_request_json(rawProtobuf, amountZat, ''); // No memo output.
  const parsed = JSON.parse(rawJson) as RawBuiltJson;
  const request = decodeSigningRoundRequestProtobuf(hexToBytes(parsed.requestProtobufHex));
  return {
    request,
    recipientAddress: parsed.recipientAddress,
    feeZat: parsed.feeZat,
    inputZat: parsed.inputZat,
    changeZat: parsed.changeZat,
    pool: 'quantum',
    pqPublicKeyHex: parsed.pqPublicKeyHex ?? undefined,
  };
}

export function verifyLiveRoundResponse(
  request: SigningRoundRequest,
  response: SigningRoundResponse,
  expectedPqPubKey?: Uint8Array
): VerificationResult {
  if (!initialized) throw new Error('WASM engine not initialized');
  const reqBytes = encodeSigningRoundRequestProtobuf(request);
  const respBytes = encodeSigningRoundResponseProtobuf(response);
  const pqHex = expectedPqPubKey ? bytesToHex(expectedPqPubKey) : '';
  const rawJson = verify_round_response_json(reqBytes, respBytes, pqHex);
  const parsed = JSON.parse(rawJson) as RawVerifyJson;
  const cryptoVerified = Boolean(parsed.ok && parsed.cryptoVerified);

  return {
    ok: cryptoVerified,
    cryptoVerified,
    verificationMode: 'cryptographic',
    reason: parsed.reason ?? undefined,
    roundDigestHex: parsed.roundDigestHex,
    signatureDigestHex: parsed.signatureDigestHex,
    reviewHashHex: bytesToHex(response.aggregateReviewHash),
    signatureCount: parsed.signatureCount,
    pools: [parsed.pool === 'quantum' ? 'Post-quantum' : 'Ironwood / Orchard'],
    network: parsed.network as NetworkId,
    accountShortId: parsed.accountShortId,
  };
}

// ── NU9: key upgrade, shielded payments and the hybrid address ────────────────

export type Nu9RequestKind = 'key-upgrade' | 'nu9-shielded' | 'hybrid-send';

export interface BuiltNu9Request {
  request: SigningRoundRequest;
  kind: Nu9RequestKind;
  format: RequestFormat.HwksKeySwitch | RequestFormat.HwksPqShielded;
  /** Absent for a key upgrade, which only moves the account's own funds. */
  recipientAddress?: string;
  amountZat: number;
  feeZat: number;
  inputZat: number;
  changeZat: number;
  expiryHeight: number;
  sighashHex: string;
  /** The wallet keeps a key upgrade's commitment to check the device proof. */
  keyCommitmentHex?: string;
}

interface RawBuiltHwksJson {
  requestProtobufHex: string;
  sighashHex: string;
  keyCommitmentHex?: string | null;
  recipientAddress?: string | null;
  hybrid: boolean;
  amountZat: number;
  feeZat: number;
  inputZat: number;
  changeZat: number;
  expiryHeight: number;
}

function nu9AccountBytes(account: AccountExport): Uint8Array {
  if (!initialized) throw new Error('WASM engine not initialized');
  if (!account.rawProtobuf) throw new Error('Account is missing raw canonical Protobuf');
  if (!hasShieldedPqKeys(account)) {
    throw new Error('Account QR does not carry NU9 shielded keys');
  }
  return account.rawProtobuf;
}

function toBuiltNu9Request(kind: Nu9RequestKind, rawJson: string): BuiltNu9Request {
  const parsed = JSON.parse(rawJson) as RawBuiltHwksJson;
  return {
    request: decodeSigningRoundRequestProtobuf(hexToBytes(parsed.requestProtobufHex)),
    kind,
    format: kind === 'key-upgrade' ? RequestFormat.HwksKeySwitch : RequestFormat.HwksPqShielded,
    recipientAddress: parsed.recipientAddress ?? undefined,
    amountZat: parsed.amountZat,
    feeZat: parsed.feeZat,
    inputZat: parsed.inputZat,
    changeZat: parsed.changeZat,
    expiryHeight: parsed.expiryHeight,
    sighashHex: parsed.sighashHex,
    keyCommitmentHex: parsed.keyCommitmentHex ?? undefined,
  };
}

/** A self key upgrade that moves `amountZec` from the old keys to the new ones. */
export function buildLiveKeyUpgradeRequest(params: {
  account: AccountExport;
  amountZec: string;
}): BuiltNu9Request {
  const rawProtobuf = nu9AccountBytes(params.account);
  const amountZat = validateZatoshis(zecStringToZatoshis(params.amountZec));
  return toBuiltNu9Request('key-upgrade', build_key_upgrade_request_json(rawProtobuf, amountZat));
}

/** An NU9 payment to a classic shielded address, or to a hybrid one with `hybrid`. */
export function buildLiveNu9PaymentRequest(params: {
  account: AccountExport;
  amountZec: string;
  memo: string;
  hybrid: boolean;
}): BuiltNu9Request {
  const rawProtobuf = nu9AccountBytes(params.account);
  const amountZat = validateZatoshis(zecStringToZatoshis(params.amountZec));
  return toBuiltNu9Request(
    params.hybrid ? 'hybrid-send' : 'nu9-shielded',
    build_nu9_payment_request_json(rawProtobuf, amountZat, params.memo.trim(), params.hybrid)
  );
}

/** The account's own hybrid receive address (2,621 characters on Mainnet, 2,625 on Testnet). */
export function deriveHybridReceiveAddress(account: AccountExport): string {
  return derive_hybrid_address_from_account(nu9AccountBytes(account));
}

const NU9_POOL_LABELS: Record<Nu9RequestKind, string> = {
  'key-upgrade': 'Key upgrade',
  'nu9-shielded': 'NU9 shielded',
  'hybrid-send': 'Hybrid',
};

/**
 * Checks the device proof of a key upgrade, or the post-quantum signature of
 * an NU9 payment, against the request this engine built for `account`.
 */
export function verifyLiveHwksResponse(
  account: AccountExport,
  built: BuiltNu9Request,
  response: SigningRoundResponse
): VerificationResult {
  const rawProtobuf = nu9AccountBytes(account);
  const rawJson = verify_hwks_response_json(
    rawProtobuf,
    encodeSigningRoundRequestProtobuf(built.request),
    encodeSigningRoundResponseProtobuf(response),
    built.keyCommitmentHex ?? ''
  );
  const parsed = JSON.parse(rawJson) as RawVerifyJson;
  const cryptoVerified = Boolean(parsed.ok && parsed.cryptoVerified);
  return {
    ok: cryptoVerified,
    cryptoVerified,
    verificationMode: 'cryptographic',
    authorization: built.kind === 'key-upgrade' ? 'key-switch-proof' : 'pq-shielded-signature',
    reason: parsed.reason ?? undefined,
    roundDigestHex: parsed.roundDigestHex,
    signatureDigestHex: parsed.signatureDigestHex,
    reviewHashHex: bytesToHex(response.aggregateReviewHash),
    signatureCount: parsed.signatureCount,
    pools: [NU9_POOL_LABELS[built.kind]],
    network: parsed.network as NetworkId,
    accountShortId: parsed.accountShortId,
  };
}
