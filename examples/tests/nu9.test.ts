import { readFileSync } from 'node:fs';
import { beforeAll, describe, expect, it } from 'vitest';
import { ProtoWriter } from '../src/protocol/protobuf';
import {
  AccountExport,
  MessageKind,
  NetworkId,
  QrFrameReassembler,
  RequestFormat,
  bytesToHex,
  createRequestFrameEncoder,
  decodeAccountExportProtobuf,
  decodeSigningRoundRequestProtobuf,
  decodeSigningRoundResponseProtobuf,
  encodeSigningRoundRequestProtobuf,
  hasShieldedPqKeys,
  hexToBytes,
} from '../src/protocol/protocol';
import {
  BuiltNu9Request,
  buildLiveKeyUpgradeRequest,
  buildLiveNu9PaymentRequest,
  deriveHybridReceiveAddress,
  initWasmEngine,
  verifyLiveHwksResponse,
  verifyLiveRoundResponse,
} from '../src/wasm/engine';

interface Vector {
  account: string;
  hybridAddr: string;
  req: string[];
  resp: string[];
}

const load = (name: string): Vector =>
  JSON.parse(readFileSync(new URL(`./fixtures/${name}.json`, import.meta.url), 'utf8'));

function assemble(frames: string[], kind: MessageKind): Uint8Array {
  const rx = new QrFrameReassembler([kind], { pendingBonsai: true });
  for (const frameHex of frames) {
    const progress = rx.receive(hexToBytes(frameHex));
    if (progress.status === 'complete' && progress.payload) return progress.payload;
  }
  throw new Error('Incomplete QR sequence');
}

// Public zero-entropy BIP-39 test vector. Each request was built by the WASM
// engine with 0.25 ZEC, reviewed and authorized by vizor-vault-store, then
// framed by vizor-vault-protocol.
const CASES: Array<{
  name: string;
  network: NetworkId;
  build: (account: AccountExport) => BuiltNu9Request;
}> = [
  {
    name: 'mainnet-key-upgrade',
    network: NetworkId.Mainnet,
    build: (account) => buildLiveKeyUpgradeRequest({ account, amountZec: '0.25' }),
  },
  {
    name: 'mainnet-nu9-shielded',
    network: NetworkId.Mainnet,
    build: (account) =>
      buildLiveNu9PaymentRequest({ account, amountZec: '0.25', memo: 'Vizor Vault demo', hybrid: false }),
  },
  {
    name: 'testnet-hybrid-send',
    network: NetworkId.Testnet,
    build: (account) =>
      buildLiveNu9PaymentRequest({ account, amountZec: '0.25', memo: 'Vizor Vault demo', hybrid: true }),
  },
];

describe('NU9 key upgrade, shielded and hybrid scenarios', () => {
  beforeAll(async () => {
    expect(await initWasmEngine()).toBe(true);
  });

  it.each(CASES)('rebuilds the $name request and verifies Vault’s response', ({ name, network, build }) => {
    const vector = load(name);
    const account = decodeAccountExportProtobuf(hexToBytes(vector.account));
    expect(account.network).toBe(network);
    expect(hasShieldedPqKeys(account)).toBe(true);

    const built = build(account);
    const requestBytes = encodeSigningRoundRequestProtobuf(built.request);
    // The engine is deterministic, so the fixture frames carry this request.
    expect(bytesToHex(assemble(vector.req, MessageKind.RoundRequest))).toBe(bytesToHex(requestBytes));
    const [child] = built.request.children;
    if (!('hwks' in child)) throw new Error('Expected an HWKS request');
    expect(child.format).toBe(built.format);
    expect(bytesToHex(child.hwks.subarray(0, 6))).toBe(
      name === 'mainnet-key-upgrade' ? '48574b531001' : '48574b531003'
    );
    expect(built.feeZat).toBe(name === 'mainnet-key-upgrade' ? 120_000 : 64_000);
    expect(built.amountZat).toBe(25_000_000);
    expect(built.keyCommitmentHex === undefined).toBe(name !== 'mainnet-key-upgrade');

    // The request QR a phone scans reassembles at every density.
    for (const density of [160, 360, 720]) {
      const encoder = createRequestFrameEncoder(built.request, density);
      const rx = new QrFrameReassembler([MessageKind.RoundRequest]);
      let payload: Uint8Array | undefined;
      for (let seq = 1; seq <= encoder.fragmentCount && !payload; seq++) {
        const progress = rx.receive(encoder.frameWithSequence(seq));
        if (progress.status === 'complete') payload = progress.payload;
      }
      expect(payload && bytesToHex(payload)).toBe(bytesToHex(requestBytes));
      expect(decodeSigningRoundRequestProtobuf(payload!)).toEqual(built.request);
    }

    const responseBytes = assemble(vector.resp, MessageKind.RoundResponse);
    const response = decodeSigningRoundResponseProtobuf(responseBytes, { pendingFormat: built.format });
    const result = verifyLiveHwksResponse(account, built, response);
    expect(result.ok, result.reason).toBe(true);
    expect(result.cryptoVerified, result.reason).toBe(true);
    expect(result.roundDigestHex).toBe(bytesToHex(built.request.roundDigest));
    expect(result.network).toBe(network);

    // One flipped bit of the authorization fails closed.
    const forged = decodeSigningRoundResponseProtobuf(responseBytes, { pendingFormat: built.format });
    forged.shieldedAuthorization!.bytes[200] ^= 1;
    const rejected = verifyLiveHwksResponse(account, built, forged);
    expect(rejected.ok).toBe(false);
    expect(rejected.cryptoVerified).toBe(false);
    expect(rejected.reason).toMatch(/verification failed/);

    // The PCZT verifier and a non-HWKS decode never accept it.
    expect(() => verifyLiveRoundResponse(built.request, response)).toThrow(/original wallet/);
    expect(() => decodeSigningRoundResponseProtobuf(responseBytes)).toThrow();
  });

  it('binds a response to the request, amount and account it was made for', () => {
    const vector = load('mainnet-nu9-shielded');
    const account = decodeAccountExportProtobuf(hexToBytes(vector.account));
    const built = buildLiveNu9PaymentRequest({
      account, amountZec: '0.25', memo: 'Vizor Vault demo', hybrid: false,
    });
    const response = decodeSigningRoundResponseProtobuf(
      assemble(vector.resp, MessageKind.RoundResponse),
      { pendingFormat: built.format }
    );
    const other = buildLiveNu9PaymentRequest({
      account, amountZec: '0.26', memo: 'Vizor Vault demo', hybrid: false,
    });
    expect(verifyLiveHwksResponse(account, other, response).ok).toBe(false);
    const hybrid = buildLiveNu9PaymentRequest({
      account, amountZec: '0.25', memo: 'Vizor Vault demo', hybrid: true,
    });
    expect(verifyLiveHwksResponse(account, hybrid, response).ok).toBe(false);
    const testnet = decodeAccountExportProtobuf(hexToBytes(load('testnet-hybrid-send').account));
    expect(verifyLiveHwksResponse(testnet, built, response).ok).toBe(false);
  });

  it('derives the hybrid receive address Vault owns on each network', () => {
    for (const [name, prefix, length] of [
      ['mainnet-key-upgrade', 'zu1', 2621],
      ['testnet-hybrid-send', 'zutest1', 2625],
    ] as const) {
      const vector = load(name);
      const account = decodeAccountExportProtobuf(hexToBytes(vector.account));
      const address = deriveHybridReceiveAddress(account);
      expect(address).toBe(vector.hybridAddr);
      expect(address).toHaveLength(length);
      expect(address).toMatch(new RegExp(`^${prefix}[a-z0-9]+$`));
    }
  });

  it('pays a hybrid recipient only with hybrid change and a printable memo', () => {
    const account = decodeAccountExportProtobuf(hexToBytes(load('testnet-hybrid-send').account));
    const hybrid = buildLiveNu9PaymentRequest({ account, amountZec: '1', memo: '', hybrid: true });
    expect(hybrid.recipientAddress).toHaveLength(2625);
    expect(hybrid.recipientAddress).not.toBe(deriveHybridReceiveAddress(account));
    const classic = buildLiveNu9PaymentRequest({ account, amountZec: '1', memo: '', hybrid: false });
    expect(classic.recipientAddress).toMatch(/^utest1/);
    expect(classic.changeZat).toBe(500_000 - classic.feeZat);
    const body = (built: BuiltNu9Request) => {
      const [child] = built.request.children;
      if (!('hwks' in child)) throw new Error('Expected an HWKS request');
      return child.hwks;
    };
    // Both end with the empty lists of spent and created transparent coins.
    expect(Array.from(body(hybrid).subarray(-2))).toEqual([0, 0]);
    expect(Array.from(body(classic).subarray(-2))).toEqual([0, 0]);
    // The hybrid receiver replaces the classic address, and each hybrid
    // output adds its 32-byte note key.
    expect(body(hybrid).length - body(classic).length).toBe(
      2625 - classic.recipientAddress!.length + 2 * 32
    );
    expect(() =>
      buildLiveNu9PaymentRequest({ account, amountZec: '1', memo: 'caf\u00e9', hybrid: true })
    ).toThrow(/ASCII/);
  });

  it('refuses NU9 scenarios for an account QR without shielded keys', () => {
    const full = decodeAccountExportProtobuf(hexToBytes(load('testnet-hybrid-send').account));
    const rawProtobuf = new ProtoWriter()
      .uint32(2, full.network)
      .bytes(4, full.seedFingerprint)
      .string(5, full.canonicalUfvk)
      .bytes(6, full.accountCommitment)
      .finish();
    const old = decodeAccountExportProtobuf(rawProtobuf);
    expect(hasShieldedPqKeys(old)).toBe(false);
    expect(() => buildLiveKeyUpgradeRequest({ account: old, amountZec: '1' })).toThrow(/NU9 shielded keys/);
    expect(() =>
      buildLiveNu9PaymentRequest({ account: old, amountZec: '1', memo: '', hybrid: true })
    ).toThrow(/NU9 shielded keys/);
    expect(() => deriveHybridReceiveAddress(old)).toThrow(/NU9 shielded keys/);
    // A flag set by hand is not a key: the engine checks the signed export itself.
    const claimed = { ...old, shieldedPqKeysVerified: true };
    expect(() => deriveHybridReceiveAddress(claimed)).toThrow(/NU9 shielded keys/);
    expect(() => buildLiveKeyUpgradeRequest({ account: claimed, amountZec: '1' })).toThrow(/NU9 shielded keys/);
    expect(full.network).toBe(NetworkId.Testnet);
    expect(RequestFormat.HwksKeySwitch).toBe(1);
  });
});
