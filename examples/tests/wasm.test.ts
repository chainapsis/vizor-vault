import { readFileSync } from 'node:fs';
import { beforeAll, describe, expect, it } from 'vitest';
import { ProtoWriter } from '../src/protocol/protobuf';
import {
  AmountValidationError,
  MessageKind,
  NetworkId,
  PoolId,
  QrFrameReassembler,
  bytesToHex,
  decodeAccountExportProtobuf,
  decodeSigningRoundRequestProtobuf,
  decodeSigningRoundResponseProtobuf,
  encodeSigningRoundRequestProtobuf,
  hexToBytes,
  verifySigningRoundResponse,
} from '../src/protocol/protocol';
import { buildSimulatedResponse, loadSampleTestnetAccount } from '../src/protocol/sample';
import {
  buildLiveOrchardRequest,
  buildLivePostQuantumRequest,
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
    expect(() => deriveReceiveAddress({ ...account, rawProtobuf: undefined })).toThrow();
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
  // was reassembled and signed by vizor-vault-store, then framed by vizor-vault-protocol.
  it.each(['mainnet-ironwood', 'testnet-quantum'])('verifies %s QR frames in Step 3', (name) => {
    const pendingBonsai = name === 'testnet-quantum';
    const vector = JSON.parse(
      readFileSync(new URL(`./fixtures/${name}.json`, import.meta.url), 'utf8')
    );
    const account = decodeAccountExportProtobuf(hexToBytes(vector.account));
    expect(deriveReceiveAddress(account)).toBe(vector.addr);
    const assemble = (frames: string[], kind: MessageKind) => {
      const rx = new QrFrameReassembler([kind], { pendingBonsai });
      for (const frameHex of frames) {
        const progress = rx.receive(hexToBytes(frameHex));
        if (progress.status === 'complete' && progress.payload) return progress.payload;
      }
      throw new Error('Incomplete QR sequence');
    };
    const request = decodeSigningRoundRequestProtobuf(
      assemble(vector.req, MessageKind.RoundRequest)
    );
    const response = decodeSigningRoundResponseProtobuf(
      assemble(vector.resp, MessageKind.RoundResponse),
      { pendingBonsai }
    );
    const result = verifyLiveRoundResponse(request, response, account.pqKeys?.publicKeys[0]);
    expect(result.ok, result.reason).toBe(true);
    expect(result.cryptoVerified, result.reason).toBe(true);

    // JS binding-only signature digest matches WASM per-signature digest exactly.
    const jsResult = verifySigningRoundResponse(request, response);
    expect(jsResult.signatureDigestHex).toBe(result.signatureDigestHex);
    expect(jsResult.cryptoVerified).toBe(false);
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
    const child = built.request.children[0];
    if (!('pczt' in child)) throw new Error('Expected a PCZT');
    expect(child.pczt.length).toBeGreaterThan(500);
    expect(encodeSigningRoundRequestProtobuf(built.request).length).toBeGreaterThan(500);
  });

  it('rejects simulated / forged RedPallas signatures fail-closed in cryptographic verification', () => {
    const account = loadSampleTestnetAccount();
    const built = buildLiveOrchardRequest({
      account,
      amountZec: '0.25',
      memo: 'Tamper check',
      wrongNetwork: false,
    });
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
    const mismatchedResp = buildSimulatedResponse(built.request, PoolId.Ironwood);
    mismatchedResp.children[0][0].actionIndex = 99;
    const result = verifyLiveRoundResponse(built.request, mismatchedResp);

    expect(result.ok).toBe(false);
    expect(result.cryptoVerified).toBe(false);
    expect(result.reason).toContain('Signature set mismatch');
  });

  it('fails cleanly when building a post-quantum request for an account without verified PQ keys (G-EX-PQBIND)', () => {
    const account = loadSampleTestnetAccount();
    expect(account.pqKeys).toBeUndefined();
    expect(() =>
      buildLivePostQuantumRequest({
        account,
        amountZec: '0.50',
      })
    ).toThrow(/post-quantum keys/);

    // Unverified in-memory pqKeys (bindingVerified: false or null) must be rejected before WASM.
    const postQuantumFixture = JSON.parse(
      readFileSync(new URL('./fixtures/testnet-quantum.json', import.meta.url), 'utf8')
    );
    const postQuantumAccount = decodeAccountExportProtobuf(hexToBytes(postQuantumFixture.account));
    for (const badState of [false, null] as const) {
      expect(() =>
        buildLivePostQuantumRequest({
          account: {
            ...postQuantumAccount,
            pqKeys: { ...postQuantumAccount.pqKeys!, bindingVerified: badState },
          },
          amountZec: '0.50',
        })
      ).toThrow(/verified transparent binding signature/);
    }

    // Tampered rawProtobuf with forged PQ binding signature must also be rejected inside WASM.
    const rawPq = new ProtoWriter()
      .uint32(1, 1)
      .bytes(4, postQuantumAccount.pqKeys!.publicKeys[0])
      .finish();
    const forgedSig = postQuantumAccount.pqKeys!.bindingSignature.slice();
    forgedSig[0] ^= 0x80;
    const forgedRawProtobuf = new ProtoWriter()
      .uint32(2, postQuantumAccount.network)
      .bytes(4, postQuantumAccount.seedFingerprint)
      .string(5, postQuantumAccount.canonicalUfvk)
      .bytes(6, postQuantumAccount.accountCommitment)
      .bytes(23, rawPq)
      .bytes(24, forgedSig)
      .finish();
    expect(() =>
      deriveReceiveAddress({
        ...postQuantumAccount,
        rawProtobuf: forgedRawProtobuf,
      })
    ).toThrow(/PQ key binding/);
  });

  it('rejects invalid, zero, negative, and u64-overflow ZEC amounts before WASM (B11-R19-05)', () => {
    const account = loadSampleTestnetAccount();
    for (const badAmount of ['', '0', '-0.25', 'NaN', 'abc', '21000001', '184467440738']) {
      expect(() =>
        buildLiveOrchardRequest({
          account,
          amountZec: badAmount,
          memo: 'amount check',
          wrongNetwork: false,
        })
      ).toThrow(AmountValidationError);
    }
  });
});
