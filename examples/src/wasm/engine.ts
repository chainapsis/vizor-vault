/**
 * Phase 2 WASM bridge (`examples/wasm/` -> `src/wasm/pkg/`).
 *
 * Provides live PCZT construction for ANY arbitrary scanned Vault UFVK
 * (Orchard/Ironwood + ZIP-333 Quantum-Safe Bonsai) and real cryptographic
 * RedPallas / Bonsai signature verification in browser and Node/Vitest.
 */

import initWasm, {
  initSync,
  derive_unified_address_from_account,
  build_orchard_request_json,
  build_quantum_request_json,
  verify_round_response_json,
} from './pkg/vizor_demo_wasm.js';
import {
  AccountExport,
  AmountValidationError,
  MAX_ZATOSHIS,
  NetworkId,
  SigningRoundRequest,
  SigningRoundResponse,
  VerificationResult,
  ZATOSHIS_PER_ZEC,
  bytesToHex,
  decodeSigningRoundRequestProtobuf,
  encodeSigningRoundRequestProtobuf,
  encodeSigningRoundResponseProtobuf,
  formatZatoshisAsZec,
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

export function buildLiveQuantumRequest(params: {
  account: AccountExport;
  amountZec: string;
  memo: string;
}): BuiltWasmRequest {
  if (!initialized) throw new Error('WASM engine not initialized');
  const rawProtobuf = params.account.rawProtobuf;
  if (!rawProtobuf) throw new Error('Account is missing raw canonical Protobuf');
  if (!params.account.pqKeys) {
    throw new Error('Account QR does not carry ZIP-333 Quantum-Safe PQ keys');
  }
  if (!hasVerifiedPqKeys(params.account)) {
    throw new Error(
      'Account Quantum-Safe PQ keys are missing a verified transparent binding signature'
    );
  }

  const amountZat = validateZatoshis(zecStringToZatoshis(params.amountZec));
  const rawJson = build_quantum_request_json(rawProtobuf, amountZat, params.memo.trim());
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
    pools: [parsed.pool === 'quantum' ? 'Quantum-Safe' : 'Ironwood / Orchard'],
    network: parsed.network as NetworkId,
    accountShortId: parsed.accountShortId,
  };
}
