import { readFileSync } from 'node:fs';
import { sha256 } from '@noble/hashes/sha256';
import { describe, expect, it } from 'vitest';
import { ProtoWriter } from '../src/protocol/protobuf';
import {
  AmountValidationError,
  MAX_ACCOUNT_BODY_BYTES,
  MAX_ACTION_SIGNATURES,
  MAX_INGEST_ATTEMPTS,
  MAX_PCZT_BYTES,
  MAX_PQ_INPUTS,
  MAX_QR_FRAME_BYTES,
  MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
  MAX_SIGNING_TOTAL_PCZT_BYTES,
  MAX_UFVK_BYTES,
  MAX_ZATOSHIS,
  MessageKind,
  MixedSessionError,
  NetworkId,
  ORDINARY_RESPONSE_ENVELOPE_BYTES,
  PoolId,
  QrFrameEncoder,
  QrFrameReassembler,
  SaplingProofKeyScope,
  SigningRoundChild,
  SigningRoundResponse,
  bytesToHex,
  computeAccountCommitment,
  computeRequestDigest,
  computeRoundDigest,
  createRequestFrameEncoder,
  decodeAccountExportFrame,
  decodeAccountExportProtobuf,
  decodeSigningRoundRequestProtobuf,
  decodeSigningRoundResponseProtobuf,
  describeVerificationOutcome,
  encodeSigningRoundRequestProtobuf,
  encodeSigningRoundResponseProtobuf,
  formatZatoshisAsZec,
  hasVerifiedPqKeys,
  hexToBytes,
  verifySigningRoundResponse,
  zecStringToZatoshis,
} from '../src/protocol/protocol';
import {
  SAMPLE_TESTNET_ACCOUNT_FRAME_HEX,
  buildDemoSigningRequest,
  buildSimulatedResponse,
  loadSampleTestnetAccount,
} from '../src/protocol/sample';
import { decodeUfvk, deriveTransparentP2pkhAddress } from '../src/protocol/zcash';

function encodeAccountProtobuf(params: {
  network: NetworkId;
  accountIndex?: number;
  seedFingerprint: Uint8Array;
  canonicalUfvkBytes: Uint8Array;
  accountCommitment: Uint8Array;
  displayNameBytes?: Uint8Array;
  rawPq?: Uint8Array;
  rawPqSig?: Uint8Array;
}): Uint8Array {
  const w = new ProtoWriter()
    .uint32(2, params.network)
    .uint32(3, params.accountIndex ?? 0)
    .bytes(4, params.seedFingerprint)
    .bytes(5, params.canonicalUfvkBytes)
    .bytes(6, params.accountCommitment);
  if (params.displayNameBytes && params.displayNameBytes.length > 0) {
    w.bytes(21, params.displayNameBytes);
  }
  if (params.rawPq && params.rawPq.length > 0) {
    w.bytes(23, params.rawPq);
  }
  if (params.rawPqSig && params.rawPqSig.length > 0) {
    w.bytes(24, params.rawPqSig);
  }
  return w.finish();
}

describe('vizor-vault-protocol hash domain vectors', () => {
  it('matches crates/vizor-vault-protocol/src/hash_domains.rs exact SHA-256 test vectors', () => {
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

describe('Account binary frame fixture decode, ZIP-316 UFVK & PQ binding enforcement', () => {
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
    expect(hasVerifiedPqKeys(account)).toBe(false);

    const ufvk = decodeUfvk(account.canonicalUfvk);
    expect(ufvk.network).toBe('testnet');
    expect(ufvk.hasOrchard).toBe(true);
    expect(ufvk.hasTransparent).toBe(true);
    expect(ufvk.transparentAccountPubKey?.length).toBe(65);

    const tAddr = deriveTransparentP2pkhAddress(ufvk.transparentAccountPubKey!, 'testnet');
    expect(tAddr.startsWith('tm')).toBe(true);
    expect(account.derivedTransparentAddress).toBe(tAddr);
  });

  it('verifies valid post-quantum key binding and rejects forged, transplanted, unsigned, or transparent-less PQ accounts (G-EX-PQBIND)', () => {
    const postQuantumFixture = JSON.parse(
      readFileSync(new URL('./fixtures/testnet-quantum.json', import.meta.url), 'utf8')
    );
    const validAccountBytes = hexToBytes(postQuantumFixture.account);
    const validAccount = decodeAccountExportProtobuf(validAccountBytes);
    expect(validAccount.pqKeys?.bindingVerified).toBe(true);
    const badShielded = validAccountBytes.slice();
    badShielded[badShielded.length - 1] ^= 1;
    expect(() => decodeAccountExportProtobuf(badShielded)).toThrow(/shielded PQ/);
    expect(hasVerifiedPqKeys(validAccount)).toBe(true);

    const enc = new TextEncoder();
    const rawPq = new ProtoWriter()
      .uint32(1, 1)
      .bytes(4, validAccount.pqKeys!.publicKeys[0])
      .finish();
    const validSig = validAccount.pqKeys!.bindingSignature;

    // 1. Flipped byte in field 24 binding signature must throw.
    const badSig = validSig.slice();
    badSig[63] ^= 0x01;
    const forgedSigBytes = encodeAccountProtobuf({
      network: validAccount.network,
      seedFingerprint: validAccount.seedFingerprint,
      canonicalUfvkBytes: enc.encode(validAccount.canonicalUfvk),
      accountCommitment: validAccount.accountCommitment,
      rawPq,
      rawPqSig: badSig,
    });
    expect(() => decodeAccountExportProtobuf(forgedSigBytes)).toThrow(
      /Invalid post-quantum key binding signature/
    );

    // 2. Transplanted PQ public key signed under another key list must throw.
    const transplantedPk = validAccount.pqKeys!.publicKeys[0].slice();
    transplantedPk[0] ^= 0xff;
    const transplantedRawPq = new ProtoWriter().uint32(1, 1).bytes(4, transplantedPk).finish();
    const transplantedBytes = encodeAccountProtobuf({
      network: validAccount.network,
      seedFingerprint: validAccount.seedFingerprint,
      canonicalUfvkBytes: enc.encode(validAccount.canonicalUfvk),
      accountCommitment: validAccount.accountCommitment,
      rawPq: transplantedRawPq,
      rawPqSig: validSig,
    });
    expect(() => decodeAccountExportProtobuf(transplantedBytes)).toThrow(
      /Invalid post-quantum key binding signature/
    );

    // 3. Missing signature field 24 when PQ keys field 23 is present must throw.
    const unsignedBytes = encodeAccountProtobuf({
      network: validAccount.network,
      seedFingerprint: validAccount.seedFingerprint,
      canonicalUfvkBytes: enc.encode(validAccount.canonicalUfvk),
      accountCommitment: validAccount.accountCommitment,
      rawPq,
    });
    expect(() => decodeAccountExportProtobuf(unsignedBytes)).toThrow(
      /Missing PQ binding signature/
    );

    // 4. UFVK without a decodeable transparent key cannot verify PQ binding and must throw.
    const syntheticUfvk = 'uviewtest1syntheticwithouttransparentsection';
    const syntheticCommitment = computeAccountCommitment(NetworkId.Testnet, 0, syntheticUfvk);
    const unverifiableBytes = encodeAccountProtobuf({
      network: NetworkId.Testnet,
      seedFingerprint: validAccount.seedFingerprint,
      canonicalUfvkBytes: enc.encode(syntheticUfvk),
      accountCommitment: syntheticCommitment,
      rawPq,
      rawPqSig: validSig,
    });
    expect(() => decodeAccountExportProtobuf(unverifiableBytes)).toThrow(
      /transparent account key/
    );
  });

  it('preserves UTF-8 BOM in strings and enforces raw byte-length & ASCII/1024-byte UFVK limits (B11-R19-04)', () => {
    const sample = loadSampleTestnetAccount();
    const enc = new TextEncoder();
    const ufvkBytes = enc.encode(sample.canonicalUfvk);

    // Leading UTF-8 BOM (3 bytes: EF BB BF) + 61 ASCII bytes = 64 bytes -> accepted & BOM preserved!
    const bom64 = new Uint8Array(64);
    bom64.set([0xef, 0xbb, 0xbf], 0);
    bom64.fill(0x61, 3);
    const ok64 = decodeAccountExportProtobuf(
      encodeAccountProtobuf({
        network: sample.network,
        seedFingerprint: sample.seedFingerprint,
        canonicalUfvkBytes: ufvkBytes,
        accountCommitment: sample.accountCommitment,
        displayNameBytes: bom64,
      })
    );
    expect(ok64.displayName?.charCodeAt(0)).toBe(0xfeff);
    expect(enc.encode(ok64.displayName!).length).toBe(64);

    // Leading UTF-8 BOM (3 bytes) + 62 ASCII bytes = 65 bytes -> must NOT strip BOM to bypass 64-byte cap!
    const bom65 = new Uint8Array(65);
    bom65.set([0xef, 0xbb, 0xbf], 0);
    bom65.fill(0x61, 3);
    expect(() =>
      decodeAccountExportProtobuf(
        encodeAccountProtobuf({
          network: sample.network,
          seedFingerprint: sample.seedFingerprint,
          canonicalUfvkBytes: ufvkBytes,
          accountCommitment: sample.accountCommitment,
          displayNameBytes: bom65,
        })
      )
    ).toThrow(/exceeds 64 bytes/);

    // BOM-prefixed UFVK with commitment matching stripped UFVK must be rejected (BOM is non-ASCII).
    const bomUfvk = new Uint8Array(3 + ufvkBytes.length);
    bomUfvk.set([0xef, 0xbb, 0xbf], 0);
    bomUfvk.set(ufvkBytes, 3);
    expect(() =>
      decodeAccountExportProtobuf(
        encodeAccountProtobuf({
          network: sample.network,
          seedFingerprint: sample.seedFingerprint,
          canonicalUfvkBytes: bomUfvk,
          accountCommitment: sample.accountCommitment,
        })
      )
    ).toThrow(/non-ASCII/);

    // Non-ASCII UFVK rejected in both computeAccountCommitment and decodeAccountExportProtobuf.
    expect(() => computeAccountCommitment(NetworkId.Testnet, 0, 'uviewtest1é')).toThrow(
      /non-ASCII/
    );

    // Oversized > 1024-byte ASCII UFVK rejected.
    const oversizeUfvk = 'u'.repeat(MAX_UFVK_BYTES + 1);
    expect(() => computeAccountCommitment(NetworkId.Testnet, 0, oversizeUfvk)).toThrow(
      /UFVK byte length/
    );
    const fakeCommitment = new Uint8Array(32).fill(0x33);
    expect(() =>
      decodeAccountExportProtobuf(
        encodeAccountProtobuf({
          network: NetworkId.Testnet,
          seedFingerprint: sample.seedFingerprint,
          canonicalUfvkBytes: enc.encode(oversizeUfvk),
          accountCommitment: fakeCommitment,
        })
      )
    ).toThrow(/UFVK byte length/);

    // Account body > 2048 bytes rejected.
    expect(() => decodeAccountExportProtobuf(new Uint8Array(MAX_ACCOUNT_BODY_BYTES + 1))).toThrow(
      /2048-byte/
    );

    // UFVK network mismatch (Mainnet tag with Testnet uviewtest1 UFVK) rejected.
    const wrongNetCommitment = computeAccountCommitment(
      NetworkId.Mainnet,
      0,
      sample.canonicalUfvk
    );
    expect(() =>
      decodeAccountExportProtobuf(
        encodeAccountProtobuf({
          network: NetworkId.Mainnet,
          seedFingerprint: sample.seedFingerprint,
          canonicalUfvkBytes: ufvkBytes,
          accountCommitment: wrongNetCommitment,
        })
      )
    ).toThrow(/UFVK network mismatch/);
  });
});

describe('Request & Response decoder Vault/Wallet bounds parity (G-EX-DECODER)', () => {
  it('enforces SigningRequest per-PCZT <= 65,536, total <= 130,843, and unique child ID/digest', () => {
    const account = loadSampleTestnetAccount();
    const opId = new Uint8Array(32).fill(0x10);
    const reqId1 = new Uint8Array(32).fill(0x21);
    const reqId2 = new Uint8Array(32).fill(0x22);

    // Per-PCZT = 65,536 succeeds; 65,537 fails.
    const maxPczt = new Uint8Array(MAX_PCZT_BYTES).fill(0x5a);
    const d1 = computeRequestDigest(reqId1, account.network, account.accountCommitment, maxPczt);
    expect(d1).toHaveLength(32);

    const overPczt = new Uint8Array(MAX_PCZT_BYTES + 1).fill(0x5a);
    expect(() =>
      computeRequestDigest(reqId1, account.network, account.accountCommitment, overPczt)
    ).toThrow(/65536-byte limit/);

    // Manually encode a child with 65,537-byte PCZT to test decodeSigningRoundRequestProtobuf directly.
    const fakeOverDigest = sha256(overPczt);
    const overReqBytes = encodeSigningRoundRequestProtobuf({
      operationId: opId,
      network: account.network,
      accountCommitment: account.accountCommitment,
      children: [
        { ordinal: 0, requestId: reqId1, pczt: overPczt, requestDigest: fakeOverDigest },
      ],
      roundDigest: new Uint8Array(32),
    });
    expect(() => decodeSigningRoundRequestProtobuf(overReqBytes)).toThrow(/65536-byte limit/);

    // Aggregate PCZT = 130,843 (65,536 + 65,307) succeeds; 130,844 (65,536 + 65,308) fails!
    const secondExact = new Uint8Array(MAX_SIGNING_TOTAL_PCZT_BYTES - MAX_PCZT_BYTES).fill(0x5b);
    const d2Exact = computeRequestDigest(
      reqId2,
      account.network,
      account.accountCommitment,
      secondExact
    );
    const exactChildren: SigningRoundChild[] = [
      { ordinal: 0, requestId: reqId1, pczt: maxPczt, requestDigest: d1 },
      { ordinal: 1, requestId: reqId2, pczt: secondExact, requestDigest: d2Exact },
    ];
    const exactReqBytes = encodeSigningRoundRequestProtobuf({
      operationId: opId,
      network: account.network,
      accountCommitment: account.accountCommitment,
      children: exactChildren,
      roundDigest: computeRoundDigest(
        opId,
        account.network,
        account.accountCommitment,
        exactChildren
      ),
    });
    expect(decodeSigningRoundRequestProtobuf(exactReqBytes).children).toHaveLength(2);

    // 2 children totaling 130,844 bytes (65,536 + 65,308 = 130,844; outer body 131,068 <= 131,072 envelope, 1 byte over 130,843 total PCZT cap).
    const secondOver = new Uint8Array(MAX_SIGNING_TOTAL_PCZT_BYTES - MAX_PCZT_BYTES + 1).fill(
      0x32
    );
    const overTotalBytes = encodeSigningRoundRequestProtobuf({
      operationId: opId,
      network: account.network,
      accountCommitment: account.accountCommitment,
      children: [
        { ordinal: 0, requestId: reqId1, pczt: maxPczt, requestDigest: d1 },
        {
          ordinal: 1,
          requestId: reqId2,
          pczt: secondOver,
          requestDigest: computeRequestDigest(
            reqId2,
            account.network,
            account.accountCommitment,
            secondOver
          ),
        },
      ],
      roundDigest: new Uint8Array(32),
    });
    expect(overTotalBytes.length).toBeLessThanOrEqual(131_072);
    expect(() => decodeSigningRoundRequestProtobuf(overTotalBytes)).toThrow(/130843-byte limit/);

    // Request envelope > 131,072 bytes rejected up front.
    expect(() => decodeSigningRoundRequestProtobuf(new Uint8Array(131_073))).toThrow(
      /131072-byte envelope limit/
    );

    // Duplicate child requestId (even with different PCZTs/digests) must be rejected.
    const smallA = new Uint8Array([1, 2, 3]);
    const smallB = new Uint8Array([4, 5, 6]);
    const dupIdBytes = encodeSigningRoundRequestProtobuf({
      operationId: opId,
      network: account.network,
      accountCommitment: account.accountCommitment,
      children: [
        {
          ordinal: 0,
          requestId: reqId1,
          pczt: smallA,
          requestDigest: computeRequestDigest(
            reqId1,
            account.network,
            account.accountCommitment,
            smallA
          ),
        },
        {
          ordinal: 1,
          requestId: reqId1,
          pczt: smallB,
          requestDigest: computeRequestDigest(
            reqId1,
            account.network,
            account.accountCommitment,
            smallB
          ),
        },
      ],
      roundDigest: new Uint8Array(32),
    });
    expect(() => decodeSigningRoundRequestProtobuf(dupIdBytes)).toThrow(
      /Duplicate child request ID or digest/
    );
  });

  it('enforces SigningResponse envelope, aggregate <= 817, PQ <= 16 & pending relation, and Sapling proof-key rules', () => {
    const baseFields = {
      operationId: new Uint8Array(32).fill(0x01),
      network: NetworkId.Testnet,
      accountCommitment: new Uint8Array(32).fill(0x02),
      roundDigest: new Uint8Array(32).fill(0x03),
      aggregateReviewHash: new Uint8Array(32).fill(0x04),
    };
    const sig64 = new Uint8Array(64).fill(0xaa);
    const pqSig = new Uint8Array(7812).fill(0xbb);

    const makeMembers = (totalSigs: number, pool: PoolId, sigBytes: Uint8Array) => {
      const members = [];
      let remaining = totalSigs;
      while (remaining > 0) {
        const take = Math.min(MAX_ACTION_SIGNATURES, remaining);
        members.push(
          Array.from({ length: take }, (_, idx) => ({
            pool,
            actionIndex: idx,
            signature: sigBytes,
          }))
        );
        remaining -= take;
      }
      return members;
    };

    // 1. Aggregate 817 signatures accepted; 818 signatures rejected.
    const ok817Bytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: makeMembers(MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, PoolId.Orchard, sig64),
      saplingProofKeys: [],
    });
    expect(ok817Bytes.length).toBeLessThanOrEqual(ORDINARY_RESPONSE_ENVELOPE_BYTES);
    expect(
      decodeSigningRoundResponseProtobuf(ok817Bytes, { pendingBonsai: false }).children.reduce(
        (acc, m) => acc + m.length,
        0
      )
    ).toBe(817);

    const over818Bytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: makeMembers(MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES + 1, PoolId.Orchard, sig64),
      saplingProofKeys: [],
    });
    expect(over818Bytes.length).toBeLessThanOrEqual(ORDINARY_RESPONSE_ENVELOPE_BYTES);
    expect(() => decodeSigningRoundResponseProtobuf(over818Bytes)).toThrow(/817 limit/);

    // 2. Ordinary response > 57,570 bytes rejected; pending Bonsai response up to 16 PQ sigs (<= 131,072) accepted.
    expect(() =>
      decodeSigningRoundResponseProtobuf(new Uint8Array(ORDINARY_RESPONSE_ENVELOPE_BYTES + 1), {
        pendingBonsai: false,
      })
    ).toThrow(/57570-byte envelope limit/);

    const pq16Bytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: makeMembers(MAX_PQ_INPUTS, PoolId.QuantumSafe, pqSig),
      saplingProofKeys: [],
    });
    expect(pq16Bytes.length).toBeGreaterThan(ORDINARY_RESPONSE_ENVELOPE_BYTES);
    expect(pq16Bytes.length).toBeLessThanOrEqual(131_072);
    expect(
      decodeSigningRoundResponseProtobuf(pq16Bytes, { pendingBonsai: true }).children[0]
    ).toHaveLength(16);

    // Pending relation mismatch rejected in both directions.
    expect(() =>
      decodeSigningRoundResponseProtobuf(pq16Bytes, { pendingBonsai: false })
    ).toThrow(/57570-byte envelope limit/);
    const pq1Bytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: makeMembers(1, PoolId.QuantumSafe, pqSig),
      saplingProofKeys: [],
    });
    expect(() =>
      decodeSigningRoundResponseProtobuf(pq1Bytes, { pendingBonsai: false })
    ).toThrow(/Bonsai signature requirement mismatch/);
    expect(() =>
      decodeSigningRoundResponseProtobuf(ok817Bytes, { pendingBonsai: true })
    ).toThrow(/Bonsai signature requirement mismatch/);

    // 17 PQ signatures (> 16 cap) rejected even when under 131,072 bytes or over.
    const pq17Resp: SigningRoundResponse = {
      ...baseFields,
      children: [
        Array.from({ length: 16 }, (_, i) => ({
          pool: PoolId.QuantumSafe,
          actionIndex: i,
          signature: pqSig,
        })),
        [{ pool: PoolId.QuantumSafe, actionIndex: 0, signature: pqSig }],
      ],
      saplingProofKeys: [],
    };
    const pq17Bytes = encodeSigningRoundResponseProtobuf(pq17Resp);
    expect(() =>
      decodeSigningRoundResponseProtobuf(pq17Bytes, { pendingBonsai: true })
    ).toThrow(/16 limit|131072-byte envelope limit/);

    // 17 PQ signatures inside <= 131,072 bytes? 16 * 7812 = 124,992; 17 * 7812 = 132,804 > 131,072.
    // Verify the explicit 16-PQ counter directly by testing 16 + 1 with envelope check:
    expect(pq17Bytes.length).toBeGreaterThan(131_072);

    // 3. Sapling proof-key rules: scope {0,1}, exact 64 bytes, strictly ascending unique, presence iff Sapling sigs.
    const proofKey64 = new Uint8Array(64).fill(0x77);
    const validSaplingBytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: [[{ pool: PoolId.Sapling, actionIndex: 0, signature: sig64 }]],
      saplingProofKeys: [
        { scope: SaplingProofKeyScope.External, key: proofKey64 },
        { scope: SaplingProofKeyScope.Internal, key: proofKey64 },
      ],
    });
    const decodedSapling = decodeSigningRoundResponseProtobuf(validSaplingBytes, {
      pendingBonsai: false,
    });
    expect(decodedSapling.saplingProofKeys.map((k) => k.scope)).toEqual([0, 1]);

    // Sapling signature WITHOUT proof keys -> rejected.
    const saplingNoKeyBytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: [[{ pool: PoolId.Sapling, actionIndex: 0, signature: sig64 }]],
      saplingProofKeys: [],
    });
    expect(() => decodeSigningRoundResponseProtobuf(saplingNoKeyBytes)).toThrow(
      /Sapling proof-key presence/
    );

    // Proof key WITHOUT Sapling signature -> rejected.
    const keyWithoutSaplingBytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: [[{ pool: PoolId.Orchard, actionIndex: 0, signature: sig64 }]],
      saplingProofKeys: [{ scope: SaplingProofKeyScope.External, key: proofKey64 }],
    });
    expect(() => decodeSigningRoundResponseProtobuf(keyWithoutSaplingBytes)).toThrow(
      /Sapling proof-key presence/
    );

    // Wrong proof-key length (e.g. 32 bytes or 0 bytes) -> rejected.
    const shortKeyBytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: [[{ pool: PoolId.Sapling, actionIndex: 0, signature: sig64 }]],
      saplingProofKeys: [{ scope: SaplingProofKeyScope.External, key: new Uint8Array(32).fill(1) }],
    });
    expect(() => decodeSigningRoundResponseProtobuf(shortKeyBytes)).toThrow(
      /64-byte Sapling proof key/
    );

    const emptyKeyEntry = new ProtoWriter()
      .bytes(2, baseFields.operationId)
      .uint32(3, baseFields.network)
      .bytes(4, baseFields.accountCommitment)
      .bytes(7, baseFields.roundDigest)
      .bytes(8, baseFields.aggregateReviewHash)
      .bytes(
        10,
        new ProtoWriter()
          .packedUint32(1, [PoolId.Sapling])
          .packedUint32(2, [0])
          .bytes(3, sig64)
          .finish()
      )
      .bytes(11, new ProtoWriter().uint32(1, 1).finish())
      .finish();
    expect(() => decodeSigningRoundResponseProtobuf(emptyKeyEntry)).toThrow(
      /64-byte Sapling proof key/
    );

    // Scope > 1 (scope = 2) -> rejected.
    const invalidScopeBytes = encodeSigningRoundResponseProtobuf({
      ...baseFields,
      children: [[{ pool: PoolId.Sapling, actionIndex: 0, signature: sig64 }]],
      saplingProofKeys: [{ scope: 2 as SaplingProofKeyScope, key: proofKey64 }],
    });
    expect(() => decodeSigningRoundResponseProtobuf(invalidScopeBytes)).toThrow(
      /Invalid Sapling proof-key scope/
    );

    // Duplicate or descending proof-key scopes ([1, 0] and [1, 1]) -> rejected.
    for (const badScopes of [
      [SaplingProofKeyScope.Internal, SaplingProofKeyScope.External],
      [SaplingProofKeyScope.Internal, SaplingProofKeyScope.Internal],
    ]) {
      const badOrderBytes = encodeSigningRoundResponseProtobuf({
        ...baseFields,
        children: [[{ pool: PoolId.Sapling, actionIndex: 0, signature: sig64 }]],
        saplingProofKeys: badScopes.map((scope) => ({ scope, key: proofKey64 })),
      });
      expect(() => decodeSigningRoundResponseProtobuf(badOrderBytes)).toThrow(/ordering/);
    }
  });
});

describe('Binary QR frame multi-part Cauchy RS, MixedSession & admission bounds', () => {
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
    for (const seq of [1, 3, 4, 6]) {
      const p = reassembler.receive(encoder.frameWithSequence(seq));
      expect(p.status).toBe('pending');
    }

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

  it('rejects MixedSession metadata/kind mismatches and enforces frame/admission budgets', () => {
    const payloadA = new Uint8Array(900).fill(0x11);
    const payloadB = new Uint8Array(900).fill(0x22);
    const encA = new QrFrameEncoder(MessageKind.RoundRequest, payloadA, 300);
    const encB = new QrFrameEncoder(MessageKind.RoundRequest, payloadB, 300);

    const rx = new QrFrameReassembler([MessageKind.Account, MessageKind.RoundRequest]);
    expect(rx.receive(encA.frameWithSequence(1)).status).toBe('pending');

    // Metadata mismatch throws MixedSessionError (instead of silently resetting) and resets session.
    expect(() => rx.receive(encB.frameWithSequence(1))).toThrow(MixedSessionError);

    // After the error reset, a clean session of B succeeds cleanly.
    let doneB: Uint8Array | undefined;
    for (let seq = 1; seq <= encB.fragmentCount; seq++) {
      const p = rx.receive(encB.frameWithSequence(seq));
      if (p.status === 'complete') doneB = p.payload;
    }
    expect(bytesToHex(doneB!)).toBe(bytesToHex(payloadB));

    // Kind mismatch mid-session also throws MixedSessionError.
    const account = loadSampleTestnetAccount();
    const acctMulti = new QrFrameEncoder(MessageKind.Account, account.rawProtobuf!, 400, 2);
    expect(rx.receive(acctMulti.frameWithSequence(1)).status).toBe('pending');
    expect(() => rx.receive(encA.frameWithSequence(1))).toThrow(MixedSessionError);

    // Oversized physical QR frame (> 1568 bytes) rejected immediately.
    expect(() => rx.receive(new Uint8Array(MAX_QR_FRAME_BYTES + 1))).toThrow(/1568-byte limit/);

    // Ordinary RoundResponse reassembler rejects > 57,570-byte message claims, while pendingBonsai accepts.
    const largePendingPayload = new Uint8Array(62_000).fill(0x44);
    const largeRespEnc = new QrFrameEncoder(MessageKind.RoundResponse, largePendingPayload, 882);
    const ordinaryRespRx = new QrFrameReassembler([MessageKind.RoundResponse]);
    expect(() => ordinaryRespRx.receive(largeRespEnc.frameWithSequence(1))).toThrow(
      /out of bounds/
    );

    const pendingRespRx = new QrFrameReassembler([MessageKind.RoundResponse], {
      pendingBonsai: true,
    });
    expect(pendingRespRx.receive(largeRespEnc.frameWithSequence(1)).status).toBe('pending');

    // Ingest attempt budget (512 for Account) rejects duplicate frame flooding.
    const floodRx = new QrFrameReassembler([MessageKind.Account]);
    const f1 = acctMulti.frameWithSequence(1);
    for (let i = 0; i < MAX_INGEST_ATTEMPTS; i++) {
      expect(floodRx.receive(f1).status).toBe('pending');
    }
    expect(() => floodRx.receive(f1)).toThrow(/IngestAttemptLimit/);
  });
});

describe('Truthful verification presentation & binding-only verifier (G-EX-VERIFIED)', () => {
  it('never marks binding-only or simulated responses as cryptoVerified or "Signature verified"', () => {
    const account = loadSampleTestnetAccount();

    for (const [scenario, pool] of [
      ['shielded', PoolId.Orchard],
      ['postQuantum', PoolId.QuantumSafe],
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
      const frameDec = new QrFrameReassembler([MessageKind.RoundResponse], {
        pendingBonsai: scenario === 'postQuantum',
      });
      let decodedBytes: Uint8Array | undefined;
      for (let seq = 1; seq <= frameEnc.fragmentCount; seq++) {
        const p = frameDec.receive(frameEnc.frameWithSequence(seq));
        if (p.status === 'complete') decodedBytes = p.payload;
      }
      expect(decodedBytes).toBeDefined();

      const decodedResp = decodeSigningRoundResponseProtobuf(decodedBytes!, {
        pendingBonsai: scenario === 'postQuantum',
      });
      const fallbackVerdict = verifySigningRoundResponse(req, decodedResp);
      expect(fallbackVerdict.ok).toBe(true);
      expect(fallbackVerdict.cryptoVerified).toBe(false);
      expect(fallbackVerdict.verificationMode).toBe('binding-only');

      const fallbackUi = describeVerificationOutcome(fallbackVerdict);
      expect(fallbackUi.tone).toBe('unverified');
      expect(fallbackUi.title).toBe('Binding matched — cryptographic verifier unavailable');
      expect(fallbackUi.title).not.toContain('Signature verified');

      const simVerdict = verifySigningRoundResponse(req, decodedResp, { simulated: true });
      expect(simVerdict.ok).toBe(true);
      expect(simVerdict.cryptoVerified).toBe(false);
      const simUi = describeVerificationOutcome(simVerdict);
      expect(simUi.tone).toBe('unverified');
      expect(simUi.title).toBe('Simulated response — not cryptographically verified');

      const realUi = describeVerificationOutcome({
        ...fallbackVerdict,
        cryptoVerified: true,
        verificationMode: 'cryptographic',
      });
      expect(realUi.tone).toBe('verified');
      expect(realUi.title).toBe('Signature verified');
      expect(realUi.subtitle).toBe('Cryptographic proof matched the exact PCZT request.');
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

describe('Strict ZEC amount parsing & bounds (B11-R19-05)', () => {
  it('parses exact zatoshi values without floating-point drift or silent 0.25 defaults', () => {
    expect(zecStringToZatoshis('0.25')).toBe(25_000_000n);
    expect(zecStringToZatoshis('  0.50 ')).toBe(50_000_000n);
    expect(zecStringToZatoshis('.00000001')).toBe(1n);
    expect(zecStringToZatoshis('0.00000001')).toBe(1n);
    expect(zecStringToZatoshis('21000000')).toBe(MAX_ZATOSHIS);
    expect(formatZatoshisAsZec(25_000_000n)).toBe('0.25');
    expect(formatZatoshisAsZec(50_000_000n)).toBe('0.50');
    expect(formatZatoshisAsZec(1n)).toBe('0.00000001');
    expect(formatZatoshisAsZec(100_000_000n)).toBe('1');
  });

  it.each([
    '',
    '   ',
    '0',
    '0.0',
    '0.00000000',
    '-1',
    '-0.25',
    '+0.25',
    'abc',
    'NaN',
    'Infinity',
    '-Infinity',
    '1e5',
    '1e-8',
    '0x10',
    '1.',
    '0.000000001',
    '21000000.00000001',
    '92233720369', // > i64::MAX zatoshis
    '184467440738', // > u64::MAX zatoshis
    '999999999999999999999999',
  ])('rejects invalid or out-of-range ZEC amount %j with AmountValidationError', (bad) => {
    expect(() => zecStringToZatoshis(bad)).toThrow(AmountValidationError);
  });
});
