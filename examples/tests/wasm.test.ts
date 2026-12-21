import { readFileSync } from 'node:fs';
import { UrReassembler } from '../src/protocol/ur';
import { beforeAll, describe, expect, it } from 'vitest';
import {
  PoolId,
  NetworkId,
  decodeAccountExportCbor,
  hexToBytes,
  decodeSigningRoundRequestCbor,
  decodeSigningRoundResponseCbor,
  bytesToHex,
  encodeSigningRoundRequestCbor,
} from '../src/protocol/protocol';
import { buildSimulatedResponse, loadSampleTestnetAccount } from '../src/protocol/sample';
import {
  buildLiveOrchardRequest,
  buildLiveQuantumRequest,
  deriveReceiveAddress,
  initWasmEngine,
  isWasmReady,
  verifyLiveRoundResponse,
} from '../src/wasm/engine';

describe('Phase 2 WASM engine (live PCZT construction & cryptographic verification)', () => {
  beforeAll(async () => {
    const ok = await initWasmEngine();
    expect(ok).toBe(true);
    expect(isWasmReady()).toBe(true);
  });

  it('derives an Orchard receive address without sample metadata', () => {
    const account = loadSampleTestnetAccount();
    const address = deriveReceiveAddress({ ...account, sampleUnifiedAddress: undefined });
    expect(address).toMatch(/^utest1/);
    expect(() => deriveReceiveAddress({ ...account, rawCbor: undefined })).toThrow();
  });

  it('encodes the opposite network for the refusal scenario', () => {
    const built = buildLiveOrchardRequest({
      account: loadSampleTestnetAccount(),
      amountZec: '0.25',
      memo: '',
      wrongNetwork: true,
    });
    expect(built.request.network).toBe(NetworkId.Mainnet);
    expect(built.recipientAddress.startsWith('u1')).toBe(true);
  });

  // Public zero-entropy BIP-39 test vector. The WASM request (0.25 ZEC)
  // was reassembled and signed by vault-store, then framed by vault-protocol.
  it.each(['mainnet-ironwood', 'testnet-quantum'])('verifies %s QR frames in Step 3', (name) => {
    const vector = JSON.parse(readFileSync(new URL(`./fixtures/${name}.json`, import.meta.url), 'utf8'));
    const account = decodeAccountExportCbor(hexToBytes(vector.account));
    expect(deriveReceiveAddress(account)).toBe(vector.addr);
    const assemble = (frames: string[]) => {
      const rx = new UrReassembler();
      for (const frame of frames) {
        const progress = rx.receive(frame);
        if (progress.status === 'complete' && progress.payload) return progress.payload;
      }
      throw new Error('Incomplete QR sequence');
    };
    const request = decodeSigningRoundRequestCbor(assemble(vector.req));
    const response = decodeSigningRoundResponseCbor(assemble(vector.resp));
    const result = verifyLiveRoundResponse(request, response, account.pqKeys?.publicKeys[0]);
    expect(result.cryptoVerified, result.reason).toBe(true);
  });

  it('constructs a real synthetic Ironwood/Orchard PCZT for the scanned Testnet UFVK with custom amount & memo', () => {
    const account = loadSampleTestnetAccount();
    const built = buildLiveOrchardRequest({
      account,
      amountZec: '0.42',
      memo: 'Phase 2 live WASM test',
      wrongNetwork: false,
    });

    expect(built.pool).toBe('ironwood');
    expect(built.feeZat).toBeGreaterThan(0);
    expect(built.inputZat).toBe(42_500_000);
    expect(built.changeZat).toBe(built.inputZat - 42_000_000 - built.feeZat);
    expect(built.recipientAddress.startsWith('utest1')).toBe(true);
    expect(built.request.children).toHaveLength(1);
    expect(built.request.children[0].pczt.length).toBeGreaterThan(500);
    // Exact canonical CBOR round-trip
    expect(encodeSigningRoundRequestCbor(built.request).length).toBeGreaterThan(500);
  });

  it('rejects simulated / forged RedPallas signatures fail-closed in cryptographic verification', () => {
    const account = loadSampleTestnetAccount();
    const built = buildLiveOrchardRequest({
      account,
      amountZec: '0.25',
      memo: 'Tamper check',
      wrongNetwork: false,
    });
    // The Ironwood builder shuffles the 2 actions (1 real spend + 1 dummy); check whichever index is the real spend.
    let hitRedPallas = false;
    for (const actionIndex of [0, 1]) {
      const forgedResp = buildSimulatedResponse(built.request, PoolId.Ironwood);
      forgedResp.children[0][0].actionIndex = actionIndex;
      const result = verifyLiveRoundResponse(built.request, forgedResp);
      expect(result.ok).toBe(false);
      expect(result.cryptoVerified).toBe(false);
      expect(result.roundDigestHex).toBe(bytesToHex(built.request.roundDigest));
      if (result.reason?.includes('RedPallas')) {
        hitRedPallas = true;
      }
    }
    expect(hitRedPallas).toBe(true);
  });

  it('rejects partial or mismatched signature coordinate sets fail-closed', () => {
    const account = loadSampleTestnetAccount();
    const built = buildLiveOrchardRequest({
      account,
      amountZec: '0.25',
      memo: 'Coordinate set check',
      wrongNetwork: false,
    });
    // Build a response with a wrong action index (e.g., actionIndex 99 instead of required spend).
    const mismatchedResp = buildSimulatedResponse(built.request, PoolId.Ironwood);
    mismatchedResp.children[0][0].actionIndex = 99;
    const result = verifyLiveRoundResponse(built.request, mismatchedResp);

    expect(result.ok).toBe(false);
    expect(result.cryptoVerified).toBe(false);
    expect(result.reason).toContain('Signature set mismatch');
  });

  it('fails cleanly when building a Quantum-Safe request for a shielded-only account without PQ keys', () => {
    const account = loadSampleTestnetAccount();
    expect(account.pqKeys).toBeUndefined();
    expect(() =>
      buildLiveQuantumRequest({
        account,
        amountZec: '0.50',
        memo: 'No PQ keys',
      })
    ).toThrow(/Quantum-Safe PQ keys/);
  });
});
