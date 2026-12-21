import { describe, expect, it } from 'vitest';
import {
  NetworkId,
  PoolId,
  UR_TYPES,
  bytesToHex,
  computeAccountCommitment,
  computeRequestDigest,
  createRequestUrEncoder,
  decodeAccountExportUr,
  decodeSigningRoundRequestCbor,
  decodeSigningRoundResponseCbor,
  encodeSigningRoundRequestCbor,
  encodeSigningRoundResponseCbor,
  hexToBytes,
  verifySigningRoundResponse,
} from '../src/protocol/protocol';
import {
  SAMPLE_TESTNET_ACCOUNT_UR,
  buildDemoSigningRequest,
  buildSimulatedResponse,
  loadSampleTestnetAccount,
} from '../src/protocol/sample';
import { UrEncoder, UrReassembler } from '../src/protocol/ur';
import { decodeUfvk, deriveTransparentP2pkhAddress } from '../src/protocol/zcash';

describe('vault-protocol hash domain vectors', () => {
  it('matches crates/vault-protocol/src/hash_domains.rs exact SHA-256 test vectors', () => {
    const account = computeAccountCommitment(NetworkId.Mainnet, 0, 'public-ufvk');
    expect(bytesToHex(account)).toBe(
      '901551c7a16df0eccfe97c7bcbd8728cb4758ce2f66d6296e4a949dca893f4b2'
    );

    const requestId = new Uint8Array(32).fill(0x11);
    const request = computeRequestDigest(
      requestId,
      NetworkId.Mainnet,
      account,
      new Uint8Array([0x42])
    );
    expect(bytesToHex(request)).toBe(
      '54de78e7cd14878978e6768ae21f37993ae77a21a2279194c025deff8dc3dc32'
    );
  });
});

describe('vv-account real fixture decode & ZIP-316 UFVK', () => {
  it('decodes fixtures/companion-account/vectors.json single_ur and verifies commitment', () => {
    const account = decodeAccountExportUr(SAMPLE_TESTNET_ACCOUNT_UR);
    expect(account.network).toBe(NetworkId.Testnet);
    expect(account.accountIndex).toBe(0);
    expect(bytesToHex(account.accountCommitment)).toBe(
      'f0e139367488a3f0bf8c5ba753634da6abfa01d028ae565834aada07c84510af'
    );
    expect(bytesToHex(account.seedFingerprint)).toBe(
      'e62855dc1419972e2d8fd349b740de6a67d8cf6feaafe90cf2f37a2344566ccc'
    );
    expect(account.canonicalUfvk.startsWith('uviewtest1')).toBe(true);

    const ufvk = decodeUfvk(account.canonicalUfvk);
    expect(ufvk.network).toBe('testnet');
    expect(ufvk.hasOrchard).toBe(true);
    expect(ufvk.hasTransparent).toBe(true);
    expect(ufvk.transparentAccountPubKey?.length).toBe(65);

    const tAddr = deriveTransparentP2pkhAddress(ufvk.transparentAccountPubKey!, 'testnet');
    expect(tAddr.startsWith('tm')).toBe(true);
    expect(account.derivedTransparentAddress).toBe(tAddr);
  });
});

describe('BCR-2020-005 UR multi-part fountain encode/decode', () => {
  it('round-trips multi-part vv-round-request across Low/Med/High densities', () => {
    const account = loadSampleTestnetAccount();
    const request = buildDemoSigningRequest({
      account,
      scenario: 'shielded',
      amountZec: '0.25',
      memo: 'App Store review test',
    });
    const originalCbor = encodeSigningRoundRequestCbor(request);

    for (const fragBytes of [160, 360, 720]) {
      const encoder = createRequestUrEncoder(request, fragBytes);
      expect(encoder.fragmentCount).toBeGreaterThanOrEqual(2);

      const reassembler = new UrReassembler([UR_TYPES.ROUND_REQUEST]);
      let assembled: Uint8Array | undefined;
      for (let seq = 1; seq <= encoder.fragmentCount; seq++) {
        const res = reassembler.receive(encoder.fragmentAt(seq));
        if (res.status === 'complete') assembled = res.payload;
      }
      expect(assembled).toBeDefined();
      expect(bytesToHex(assembled!)).toBe(bytesToHex(originalCbor));

      const decoded = decodeSigningRoundRequestCbor(assembled!);
      expect(bytesToHex(decoded.roundDigest)).toBe(bytesToHex(request.roundDigest));
      expect(decoded.network).toBe(NetworkId.Testnet);
    }
  });

  it('recovers from dropped primary frames using fountain repair frames', () => {
    const payload = new Uint8Array(1100);
    for (let i = 0; i < payload.length; i++) payload[i] = (i * 73 + 19) & 0xff;

    const encoder = new UrEncoder(UR_TYPES.ROUND_REQUEST, payload, 200);
    expect(encoder.fragmentCount).toBe(6);

    const reassembler = new UrReassembler([UR_TYPES.ROUND_REQUEST]);
    // Feed primary frames EXCEPT #2 and #5
    for (const seq of [1, 3, 4, 6]) {
      const p = reassembler.receive(encoder.fragmentAt(seq));
      expect(p.status).toBe('pending');
    }

    // Feed fountain repair frames until complete
    let completed: Uint8Array | undefined;
    for (let seq = encoder.fragmentCount + 1; seq <= encoder.fragmentCount + 40; seq++) {
      const p = reassembler.receive(encoder.fragmentAt(seq));
      if (p.status === 'complete') {
        completed = p.payload;
        break;
      }
    }
    expect(completed).toBeDefined();
    expect(bytesToHex(completed!)).toBe(bytesToHex(payload));
  });
});

describe('vv-round-response verification (pass & fail-closed)', () => {
  it('passes for valid Orchard and Quantum-Safe responses over UR round-trip', () => {
    const account = loadSampleTestnetAccount();

    for (const [scenario, pool] of [
      ['shielded', PoolId.Orchard],
      ['quantum', PoolId.QuantumSafe],
    ] as const) {
      const req = buildDemoSigningRequest({
        account,
        scenario,
        amountZec: '0.25',
        memo: 'review',
      });
      const resp = buildSimulatedResponse(req, pool);
      const respCbor = encodeSigningRoundResponseCbor(resp);

      const urEnc = new UrEncoder(UR_TYPES.ROUND_RESPONSE, respCbor, 600);
      const urDec = new UrReassembler([UR_TYPES.ROUND_RESPONSE]);
      let decodedBytes: Uint8Array | undefined;
      for (let seq = 1; seq <= urEnc.fragmentCount; seq++) {
        const p = urDec.receive(urEnc.fragmentAt(seq));
        if (p.status === 'complete') decodedBytes = p.payload;
      }
      expect(decodedBytes).toBeDefined();

      const decodedResp = decodeSigningRoundResponseCbor(decodedBytes!);
      const verdict = verifySigningRoundResponse(req, decodedResp);
      expect(verdict.ok).toBe(true);
      expect(verdict.signatureCount).toBe(1);
    }
  });

  it('rejects tampered round digest, wrong network, and wrong account commitment', () => {
    const account = loadSampleTestnetAccount();
    const req = buildDemoSigningRequest({
      account,
      scenario: 'shielded',
      amountZec: '0.25',
      memo: 'review',
    });
    const baseResp = buildSimulatedResponse(req, PoolId.Orchard);

    // 1. Tampered round digest
    const badDigest = { ...baseResp, roundDigest: baseResp.roundDigest.slice() };
    badDigest.roundDigest[0] ^= 0xff;
    expect(verifySigningRoundResponse(req, badDigest).ok).toBe(false);

    // 2. Wrong network
    const badNet = { ...baseResp, network: NetworkId.Mainnet };
    expect(verifySigningRoundResponse(req, badNet).ok).toBe(false);

    // 3. Wrong account commitment
    const badAcct = { ...baseResp, accountCommitment: hexToBytes('aa'.repeat(32)) };
    expect(verifySigningRoundResponse(req, badAcct).ok).toBe(false);

    // 4. Wrong operation ID
    const badOp = { ...baseResp, operationId: hexToBytes('bb'.repeat(32)) };
    expect(verifySigningRoundResponse(req, badOp).ok).toBe(false);
  });

  it('builds a Mainnet request when Wrong Network scenario is selected for a Testnet account', () => {
    const account = loadSampleTestnetAccount();
    expect(account.network).toBe(NetworkId.Testnet);
    const wrongNetReq = buildDemoSigningRequest({
      account,
      scenario: 'wrong-net',
      amountZec: '0.25',
      memo: 'refusal test',
    });
    expect(wrongNetReq.network).toBe(NetworkId.Mainnet);
  });
});
