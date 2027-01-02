import { beforeAll, expect, test } from 'vitest';
import { initWasmEngine, verifyLiveRoundResponse } from '../src/wasm/engine';
import {
  NetworkId, RequestFormat, computeRequestDigest, computeRoundDigest,
  decodeSigningRoundRequestProtobuf, decodeSigningRoundResponseProtobuf,
  encodeSigningRoundRequestProtobuf, encodeSigningRoundResponseProtobuf,
  verifySigningRoundResponse,
} from '../src/protocol/protocol';

beforeAll(async () => {
  expect(await initWasmEngine()).toBe(true);
});

for (const [format, kind, length] of [
  [RequestFormat.HwksKeySwitch, 1, 60_000],
  [RequestFormat.HwksPqShielded, 3, 8_954],
] as const) {
  test(`round-trips HWKS kind ${kind} only under its pending format`, () => {
    const network = NetworkId.Testnet;
    const operationId = new Uint8Array(32).fill(1);
    const accountCommitment = new Uint8Array(32).fill(2);
    const requestId = new Uint8Array(32).fill(3);
    const hwks = new Uint8Array([72, 87, 75, 83, 16, kind]);
    for (const [version, type] of [[14, 3], [14, 5], [15, kind], [16, kind === 1 ? 3 : 1], [16, 5]]) {
      const wrong = new Uint8Array([72, 87, 75, 83, version, type]);
      expect(() => computeRequestDigest(requestId, network, accountCommitment, wrong, format)).toThrow();
    }
    const requestDigest = computeRequestDigest(requestId, network, accountCommitment, hwks, format);
    const children = [{ ordinal: 0, requestId, requestDigest, format, hwks }];
    const roundDigest = computeRoundDigest(operationId, network, accountCommitment, children);
    const request = { operationId, network, accountCommitment, children, roundDigest };
    expect(decodeSigningRoundRequestProtobuf(encodeSigningRoundRequestProtobuf(request))).toEqual(request);
    expect(() => computeRequestDigest(requestId, network, accountCommitment, hwks)).toThrow();
    const response = {
      operationId, network, accountCommitment, roundDigest,
      aggregateReviewHash: new Uint8Array(32).fill(4),
      children: [[]], saplingProofKeys: [],
      shieldedAuthorization: { format, bytes: new Uint8Array(length).fill(5) },
    };
    const encoded = encodeSigningRoundResponseProtobuf(response);
    expect(decodeSigningRoundResponseProtobuf(encoded, { pendingFormat: format })).toEqual(response);
    expect(() => decodeSigningRoundResponseProtobuf(encoded)).toThrow();
    const other = kind === 1 ? RequestFormat.HwksPqShielded : RequestFormat.HwksKeySwitch;
    expect(() => decodeSigningRoundResponseProtobuf(encoded, { pendingFormat: other })).toThrow();
    expect(() => verifySigningRoundResponse(request, response)).toThrow(/original wallet/);
    expect(() => verifyLiveRoundResponse(request, response)).toThrow(/original wallet/);
    if (kind === 3) {
      response.shieldedAuthorization.bytes = new Uint8Array(8_953);
      expect(() => encodeSigningRoundResponseProtobuf(response)).toThrow(/size/);
    }
  });
}
