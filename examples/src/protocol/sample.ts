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
  decodeAccountExportUr,
} from './protocol';

/** Exact `vv-account` single-part UR from `fixtures/hash-domains-v1/companion-account/vectors.json`. */
export const SAMPLE_TESTNET_ACCOUNT_UR =
  'ur:vv-account/onaoaoaxaeaahdcxvadegouobbcfmsdmdpmytegarlfzueimiotptkjlwdpewlbnwzwfkncnfyhfjzsfahkkaoaokpkoinihktjyihjkjyehkteektjsieieeejsktdyesjoecisktjzjzdykpecktiojzesjneoecesjtknjtdyknecisihkokkjzjziyeskkjnioemhseyihjoemjtiejeecjpisiseeiokpjydyiohshsjtihjoemetihkkjzkpjyksiekphseckpjtjzjoiajoimetiokoisesjyimktiyemjpeydyieihetdyemeeioemioenkkktkohsktimkpiskpksiadyisjzjkksihknkojteneeiaiejkjpeeesjoiakkknjtiaimksecjsdyeteeiyiajtjeesjskthseyisimechsiheoiejojzjkjyjzioeskkkoesecdyisiojkesimimiyjtkskojyiakokpemesjniejpjsenenhsimiseneyjyecknjpkojoetjyjsjejsjkioisetjpeekshseniejpeykodyjniejpkphsiaeeenjsjeeeisjzieiejnecetiseojeisjnjpjpjtethsktktiejneydykoiyksjkjpesjtenhseseekojeieiyeoieknkkiyjoiekpjzececetknioksioetdyjejeiojyiseeioisknkpieieemjtkseciokojpkkeeesjkksjkemetjzesksiyjydyjzjnihdyjzjzjniaecjojeisdyhseeiekoeeimkpenkskoeehseykkemksisenihjejpjtihisjtkkjpisktiaiyjtjojkjskteejsktktjneojseniaetjpdyeyiyjtjsksjyeshsiejsktkpimeciskkknihiejyesjnjkesjkjedyimeoecjekpemimenjkjnenkndyjneykseeiaihjkiaisenjtisihesjzjteeeektjoktetihemjtjtkkhsjedykpjoeseyieenjnjneniektiekseejpendyjokkhsjsemjeetkoimdyjpeyjtihjsksjyjsjnjkioiajpieamhdcxwtvyesenjylootwtrslkhposguiagtolpyzsadtideplhfhdeepktnatspfebepekbyamhmw';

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
  const account = decodeAccountExportUr(SAMPLE_TESTNET_ACCOUNT_UR);
  account.displayName = account.displayName ?? 'Vault 1';
  account.sampleUnifiedAddress = SAMPLE_TESTNET_ORCHARD_ADDRESS;
  account.isSample = true;
  return account;
}

export type DemoScenario = 'shielded' | 'quantum' | 'verify-addr' | 'wrong-net';

export function buildDemoSigningRequest(params: {
  account: AccountExport;
  scenario: Exclude<DemoScenario, 'verify-addr'>;
  amountZec: string;
  memo: string;
}): SigningRoundRequest {
  const { account, scenario, amountZec, memo } = params;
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
    amountZec.trim() === '0.25' &&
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
        amountZec: amountZec.trim() || '0.25',
        memo: memo.trim(),
      })
    );
    pcztBytes = new Uint8Array(basePczt.length + meta.length);
    pcztBytes.set(basePczt, 0);
    pcztBytes.set(meta, basePczt.length);
  }

  const seedInput = textEncoder.encode(
    `vizor-demo-op:${scenario}:${targetNetwork}:${amountZec}:${memo}`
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
