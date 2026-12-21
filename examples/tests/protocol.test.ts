import { describe, expect, it } from 'vitest';
import {
  MessageKind,
  NetworkId,
  PoolId,
  QrFrameEncoder,
  QrFrameReassembler,
  bytesToHex,
  computeAccountCommitment,
  computeRequestDigest,
  createRequestFrameEncoder,
  decodeAccountExportFrame,
  decodeSigningRoundRequestProtobuf,
  decodeSigningRoundResponseProtobuf,
  encodeSigningRoundRequestProtobuf,
  encodeSigningRoundResponseProtobuf,
  hexToBytes,
  verifySigningRoundResponse,
} from '../src/protocol/protocol';
import {
  SAMPLE_TESTNET_ACCOUNT_FRAME_HEX,
  buildDemoSigningRequest,
  buildSimulatedResponse,
  loadSampleTestnetAccount,
} from '../src/protocol/sample';
import { decodeUfvk, deriveTransparentP2pkhAddress } from '../src/protocol/zcash';

describe('vault-protocol hash domain vectors', () => {
  it('matches crates/vault-protocol/src/hash_domains.rs exact SHA-256 test vectors', () => {
    const account = computeAccountCommitment(NetworkId.Mainnet, 0, 'public-ufvk');
    expect(bytesToHex(account)).toBe(
      '1173c2a94f04d9da136f0a4fd30eedc89940404a42d04444afa103deee958215'
    );

    const requestId = new Uint8Array(32).fill(0x11);
    const request = computeRequestDigest(
      requestId,
      NetworkId.Mainnet,
      account,
      new Uint8Array([0x42])
    );
    expect(bytesToHex(request)).toBe(
      'ea033f0c90bc1446c6ea5a20e1e7f49cb9ce9ec2620eb14d832427d93b88844b'
    );
  });
});

describe('Account binary frame fixture decode & ZIP-316 UFVK', () => {
  it('decodes fixtures/companion-account/vectors.json binary frame and verifies commitment', () => {
    const account = decodeAccountExportFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    expect(account.network).toBe(NetworkId.Testnet);
    expect(account.accountIndex).toBe(0);
    expect(bytesToHex(account.accountCommitment)).toBe(
      '88d49a344ec034bb93b7ec80368b556170bf640a6702d4c78f80ff0d4cca4672'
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

describe('Binary QR frame multi-part Cauchy RS encode/decode', () => {
  it('round-trips multi-part SigningRequest across Low/Med/High densities', () => {
    const account = loadSampleTestnetAccount();
    const request = buildDemoSigningRequest({
      account,
      scenario: 'shielded',
      amountZec: '0.25',
      memo: 'App Store review test',
    });
    const originalBody = encodeSigningRoundRequestProtobuf(request);

    for (const fragBytes of [160, 360, 720]) {
      const encoder = createRequestFrameEncoder(request, fragBytes);
      expect(encoder.fragmentCount).toBeGreaterThanOrEqual(2);

      const reassembler = new QrFrameReassembler([MessageKind.RoundRequest]);
      let assembled: Uint8Array | undefined;
      for (let seq = 1; seq <= encoder.fragmentCount; seq++) {
        const res = reassembler.receive(encoder.frameWithSequence(seq));
        if (res.status === 'complete') assembled = res.payload;
      }
      expect(assembled).toBeDefined();
      expect(bytesToHex(assembled!)).toBe(bytesToHex(originalBody));

      const decoded = decodeSigningRoundRequestProtobuf(assembled!);
      expect(bytesToHex(decoded.roundDigest)).toBe(bytesToHex(request.roundDigest));
      expect(decoded.network).toBe(NetworkId.Testnet);
    }
  });

  it('recovers from dropped primary frames using GF(2^16) Cauchy RS parity frames', () => {
    const payload = new Uint8Array(1100);
    for (let i = 0; i < payload.length; i++) payload[i] = (i * 73 + 19) & 0xff;

    const encoder = new QrFrameEncoder(MessageKind.RoundRequest, payload, 200);
    expect(encoder.fragmentCount).toBe(6);

    const reassembler = new QrFrameReassembler([MessageKind.RoundRequest]);
    // Feed primary frames EXCEPT #2 and #5
    for (const seq of [1, 3, 4, 6]) {
      const p = reassembler.receive(encoder.frameWithSequence(seq));
      expect(p.status).toBe('pending');
    }

    // Feed parity frames until complete
    let completed: Uint8Array | undefined;
    for (let seq = encoder.fragmentCount + 1; seq <= encoder.maxSequence; seq++) {
      const p = reassembler.receive(encoder.frameWithSequence(seq));
      if (p.status === 'complete') {
        completed = p.payload;
        break;
      }
    }
    expect(completed).toBeDefined();
    expect(bytesToHex(completed!)).toBe(bytesToHex(payload));
  });

  it('round-trips packed Account frames across 1, 2, 4, and 8 frame densities with Cauchy RS parity recovery', () => {
    const account = loadSampleTestnetAccount();
    const rawBody = account.rawProtobuf!;
    expect(rawBody.length).toBeGreaterThan(100);

    for (const [frames, expectedPacking] of [
      [1, 1],
      [2, 4],
      [4, 2],
      [8, 1],
    ] as const) {
      const enc = new QrFrameEncoder(MessageKind.Account, rawBody, 1536, frames);
      expect(enc.fragmentCount).toBe(frames);
      expect(enc.packing).toBe(expectedPacking);

      const rx = new QrFrameReassembler([MessageKind.Account]);
      let recovered: Uint8Array | undefined;
      if (frames === 1) {
        const res = rx.receive(enc.frameWithSequence(1));
        expect(res.status).toBe('complete');
        recovered = res.payload;
      } else {
        // Feed odd primary frames and replace dropped even primary frames with parity frames
        for (let seq = 1; seq <= frames; seq += 2) {
          const res = rx.receive(enc.frameWithSequence(seq));
          expect(res.status).toBe('pending');
        }
        for (let seq = frames + 1; seq <= enc.maxSequence; seq++) {
          const res = rx.receive(enc.frameWithSequence(seq));
          if (res.status === 'complete') {
            recovered = res.payload;
            break;
          }
        }
      }
      expect(recovered).toBeDefined();
      expect(bytesToHex(recovered!)).toBe(bytesToHex(rawBody));
    }
  });
});

describe('SigningResponse verification (pass & fail-closed)', () => {
  it('passes for valid Orchard and Quantum-Safe responses over binary frame round-trip', () => {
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
      const respBody = encodeSigningRoundResponseProtobuf(resp);

      const frameEnc = new QrFrameEncoder(MessageKind.RoundResponse, respBody, 600);
      const frameDec = new QrFrameReassembler([MessageKind.RoundResponse]);
      let decodedBytes: Uint8Array | undefined;
      for (let seq = 1; seq <= frameEnc.fragmentCount; seq++) {
        const p = frameDec.receive(frameEnc.frameWithSequence(seq));
        if (p.status === 'complete') decodedBytes = p.payload;
      }
      expect(decodedBytes).toBeDefined();

      const decodedResp = decodeSigningRoundResponseProtobuf(decodedBytes!);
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

    const badDigest = { ...baseResp, roundDigest: baseResp.roundDigest.slice() };
    badDigest.roundDigest[0] ^= 0xff;
    expect(verifySigningRoundResponse(req, badDigest).ok).toBe(false);

    const badNet = { ...baseResp, network: NetworkId.Mainnet };
    expect(verifySigningRoundResponse(req, badNet).ok).toBe(false);

    const badAcct = { ...baseResp, accountCommitment: hexToBytes('aa'.repeat(32)) };
    expect(verifySigningRoundResponse(req, badAcct).ok).toBe(false);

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
