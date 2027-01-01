/**
 * Public synthetic Testnet fixtures from `fixtures/companion-account/vectors.json`,
 * `fixtures/receive-addresses.json`, and `fixtures/signing-round-v1/testnet/base-ordinary-ironwood/`.
 * Contains zero real seeds, keys, or user data.
 */

import { sha256 } from '@noble/hashes/sha256';
import {
  AccountExport,
  NetworkId,
  PoolId,
  SigningRoundRequest,
  SigningRoundResponse,
  createSigningRoundRequest,
  decodeAccountExportFrame,
  formatZatoshisAsZec,
  hexToBytes,
  zecStringToZatoshis,
} from './protocol';

/** Exact `Account` single-part binary frame from `fixtures/companion-account/vectors.json`. */
export const SAMPLE_TESTNET_ACCOUNT_FRAME_HEX =
  '0801100118cb042550c39cd6280130003acc0410022220e62855dc1419972e2d8fd349b740de6a67d8cf6feaafe90cf2f37a2344566ccc2a8204757669657774657374317734777164643471773039703568776c6c30753577676c396d3335396e7a6e307a35686576796c6c6639796d673761326570376e646b3572686834677574306761616e6570373865796c75747864756135756e6c7063706a3867766839746a7766377232306465383037346737673679777661776a756875786330686c7378657a766e36346364737234397063797a6e636a78357130383466636e6b3971776132686a3561653364706c73746c67397976393530686773396a6a666e78767463767537396d6472713636616a68363274357a7276703874716b7173676838723478613664723276306d64727561633436716b34686c64646d353868336b686d72726e38617777646d32307666787372396e36613934766b646633647a79667064756c3535387a67786738306b6b6774683467687a756464376e783567767279343973787337386c39786674306c6d65306c6c6d6335706b683061346476346a753678763461327937786836656b726e65686e7972687763666e70737177347177776d3371366338723032666e7178743961647177756a3568797a656474396d7339736b306a33356b75376a36736d367a306d3278346365736368366e6865396c6e34347770773865376e6e79616b307570393264366d6d36647764783472363070796171376b38766a3072326e65717874716d7367637264322088d49a344ec034bb93b7ec80368b556170bf640a6702d4c78f80ff0d4cca467200457293baf1';

/** Verified Orchard Unified Address for the synthetic 0x53 Testnet account (`fixtures/receive-addresses.json`). */
export const SAMPLE_TESTNET_ORCHARD_ADDRESS =
  'utest1ez26q2u3k6l5099prfmvfzwppug9t6zml6qtnyhaa6zej6mg6aqt09ys55878wyadx2ese5q3fydxm6z5vznxf0ksgrtawpues8wzj5c';

/**
 * Exact 1336-byte synthetic signer PCZT from
 * `fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt`.
 */
const SAMPLE_SIGNER_PCZT_BASE64 =
  'UENaVAIAAAAGmO2SxA3brJS9AwEArKn8AQEAAAAAAAECAAHcMRm3Nuz8vETa7y95RmWkAIPeVhagyTO1J5dlGvlIKQEn5nF/9B2PPJpf7SCSFjnI3lVmepVcYFq67h690/HJCQEHPxineTNczkfdVkoULrXMStHAAZxolTi7sZqhYfF0EhTe04WrhDLI4Pi3mJIouFJ39xgxkESZqHXwc/hyfi4mAckvUfT5nURQ3/zLqHEq2DyqessudsCPxT3e1F1HpmhdhK6QXgEZ0+H81hQBAAHfvGXfPzvq18lSoc+6NfvftoNIGjjJ5peoWLQnGe1GBQFjhHoHOSmkPJWZvAH+1r+Sciw607lcnrqLHAGqK/LufgFdZ3330WvaL9Bqeg6C06wXVmQ3OdD1Wal7gWdasPWbOUCpiKsnCCsGwqA1IU7DmOYcf9VzeN3cz4DnsuV3H7QejtlFtyfmif8fk2BalSEwKaJhaU+7D+QQbXEv/+54LRQAAWnrwp/3geNnGXj1pk+r8KfbUE7BIlUd4uaeVwD9ReYaAAAAAPY6riMr9YulqH/CrsjVaLtuY6qIhpwyiGDRBoDSjbsQARVJbmRlcGVuZGVudCBwYXltZW50IDFQ81u1k+y2InjvxXG1g0MCYZynmmYXJXz5TH9FT7zJxTw+0IcUUlKwg9mxO4EI1wYdpj2rM2whAkTcCf0inC//wu2ciBAGo0t4qoGk+RLk+M0BQE9rViMylmGugNnNtLwfofKmCu/VrmIV8db+1h2eFqRXxjeIrNKtwTcRIAHAmgwBoSX/DF9sH8xmgotKE8zawk/fsxQVn5DA76W+E1YXAI0AAAFudXRlc3Qxc3lueDBhZHNybnNwaDNtOXJ0eGt2NXRxbGxsY25jYWRkbjdua3V0cDB1MzYwcjBtMHQ4dzVlaHpncWhlNHozeXM2N2FxbnpreHJ4MGhzZzd6Z2d5M3oydzczcXZ1eTA1cnVrZDY0Z2oAAfHElVMNKcgOQWY67pgezCS/v+fL2kcGKzFH47Ox+nsjAAGU61zBXeQYOV8iJBXK8RTlu6pJbplpfE0jj6/HdcSuPAGGxt3QHcac+GLBVxFuTcaMAsIsSkDy7x3xd1ll7ha6lwABPf0GN1pnA2Jl35pT0fgqVUsT85KFChMNZ8P5RzGVgLMd3et2NC2bfojHkwHAhD0BiMy0rUl9GsHw1Q/fVGx+D5KVtBILWCCb354OglwgVBkBkiVvuVs6FVcuqgXP2pJrtro1My1+xEVvQO42aOY1urIB+y6p/yi6iAfmJt+BnK9+4GY/6cYNkXHFQWuvVICVdAtX5ijQkTQ166Kkn7iY3DB5/2SyI5KXRgV8rW8G8FlrPn2ay5PK/Xr2WX+zq1K2ElPRCYOPR+jdj796hfeX7twnAAFTG7GuIR355Ao0TP+oC8rcuESTMj5qmGQvIV9MP19XGAAAAABBg/WXlzE0nPZhwy+k5pNuNUTanRtrBPq6IhnhOsI+KAEB9lCL1JRdZccMmnapCYJuAOo5T4fzRxPAt0NXZLULO4Chjt7K5CmMGSmGJamfDlPTpL5p/KrWacrqWWZOR6KRXCelATrdwIme4FUWlFqs+igG1QHhpIrdugAk+9J2f0QwqRJDB1NASh/FvbuVgu/P72mk8p6KksqqwLLqOvGuAfCbMAH8Akz282NKM5TEB8O+/MDBnzZZ1sxC4YEfLYCmQoyegwAAAAABcKFO5wkbXaOtZ7hQVXPmmghkRiJF5MJVIQ9YSuUFYTcHkE4AAAEAAA==';

const textEncoder = new TextEncoder();

function base64ToBytes(b64: string): Uint8Array {
  if (typeof atob === 'function') {
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  return new Uint8Array(Buffer.from(b64, 'base64'));
}

export function loadSampleTestnetAccount(): AccountExport {
  const account = decodeAccountExportFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
  account.displayName = account.displayName ?? 'Vault 1';
  account.sampleUnifiedAddress = SAMPLE_TESTNET_ORCHARD_ADDRESS;
  account.isSample = true;
  return account;
}

export type DemoScenario =
  | 'shielded'
  | 'postQuantum'
  | 'verify-addr'
  | 'wrong-net'
  | 'key-upgrade'
  | 'nu9-shielded'
  | 'hybrid-send'
  | 'verify-hybrid';

export function buildDemoSigningRequest(params: {
  account: AccountExport;
  scenario: 'shielded' | 'postQuantum' | 'wrong-net';
  amountZec: string;
  memo: string;
}): SigningRoundRequest {
  const { account, scenario, amountZec, memo } = params;
  const amountZat = zecStringToZatoshis(amountZec);
  const canonicalAmountZec = formatZatoshisAsZec(amountZat);
  const targetNetwork =
    scenario === 'wrong-net'
      ? account.network === NetworkId.Testnet
        ? NetworkId.Mainnet
        : NetworkId.Testnet
      : account.network;

  const basePczt = base64ToBytes(SAMPLE_SIGNER_PCZT_BASE64);
  const trimmedMemo = memo.trim();
  const isDefaultSampleShielded =
    account.isSample &&
    scenario === 'shielded' &&
    amountZat === 25_000_000n &&
    (trimmedMemo === 'Vizor Vault demo' || trimmedMemo === 'App Store review test');

  let pcztBytes: Uint8Array;
  if (isDefaultSampleShielded || (account.isSample && scenario === 'wrong-net')) {
    pcztBytes = basePczt;
  } else {
    // Deterministic ZIP-374-headed synthetic payload reflecting edited amount/memo & scenario.
    const meta = textEncoder.encode(
      JSON.stringify({
        demo: 'vizor-companion-l1',
        scenario,
        network: targetNetwork,
        amountZec: canonicalAmountZec,
        memo: trimmedMemo,
      })
    );
    pcztBytes = new Uint8Array(basePczt.length + meta.length);
    pcztBytes.set(basePczt, 0);
    pcztBytes.set(meta, basePczt.length);
  }

  const seedInput = textEncoder.encode(
    `vizor-demo-op:${scenario}:${targetNetwork}:${amountZat.toString()}:${trimmedMemo}`
  );
  const operationId = sha256(seedInput);
  const requestId = sha256(new Uint8Array([...operationId, 0x01]));

  return createSigningRoundRequest({
    operationId,
    network: targetNetwork,
    accountCommitment: account.accountCommitment,
    pczt: pcztBytes,
    requestId,
  });
}

/**
 * Builds a synthetically signed `vv-round-response` matching a `SigningRoundRequest`
 * for offline reviewer testing when no physical iPhone is available.
 */
export function buildSimulatedResponse(
  request: SigningRoundRequest,
  pool: PoolId = PoolId.Orchard
): SigningRoundResponse {
  const sigLen = pool === PoolId.QuantumSafe ? 7812 : 64;
  const sig = new Uint8Array(sigLen);
  const seed = sha256(new Uint8Array([...request.roundDigest, pool]));
  for (let i = 0; i < sigLen; i++) {
    sig[i] = seed[i % seed.length] ^ ((i * 31) & 0xff);
  }
  const reviewHash = sha256(new Uint8Array([...request.roundDigest, 0x72, 0x65, 0x76]));
  return {
    operationId: request.operationId.slice(),
    network: request.network,
    accountCommitment: request.accountCommitment.slice(),
    roundDigest: request.roundDigest.slice(),
    aggregateReviewHash: reviewHash,
    children: [[{ pool, actionIndex: 0, signature: sig }]],
    saplingProofKeys: [],
  };
}
