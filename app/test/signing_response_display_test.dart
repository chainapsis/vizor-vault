import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/review.dart';
import 'package:vault/data/review_scan_service.dart';
import 'package:vault/data/signing_response_display.dart';

import 'support/request_fakes.dart';
import 'support/independent_batch_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final id = 'a' * 64;
  final review = TransactionReview.fromNative(requestReviewFixture('b' * 64));
  Map<String, dynamic> reply(Map<String, dynamic> fields) => {
    'version': 1,
    'id': id,
    'lifetime': {'kind': 'untimed'},
    'display': Uint8List.fromList(utf8.encode(jsonEncode(fields))),
  };
  SigningResponseDisplay parse(Map<String, dynamic> value) =>
      SigningResponseDisplay.fromReply(value, id: id, review: review);
  test('exact response metadata is bound to the immutable review and erased on close', () {
    final display = parse(reply(responseDisplayFields(review)));
    expect(display.frames.single.isDark(0, 0), isTrue);
    display.close();
    display.close();
    expect(display.isClosed, isTrue);
    expect(display.frames.single.isDark(0, 0), isFalse);
  });
  test('wrong kind, protocol, every binding, request id and extra fields are rejected', () {
    for (final entry in <String, Object>{
      'ok': 1,
      'kind': 'account',
      'protocolVersion': 1.0,
      'requestId': 'A' * 64,
      'accountCommitment': 'e' * 64,
      'requestDigest': 'e' * 64,
      'reviewHash': 'e' * 64,
      'effectHash': 'e' * 64,
      'extra': true,
    }.entries) {
      expect(
        () => parse(
          reply({...responseDisplayFields(review), entry.key: entry.value}),
        ),
        throwsA(isA<NativeFailure>()),
      );
    }
    expect(
      () => parse(reply(responseDisplayFields(review)..remove('effectHash'))),
      throwsA(isA<NativeFailure>()),
    );
  });
  test('reply identity, payload size and malformed UTF8 JSON fail closed', () {
    final good = reply(responseDisplayFields(review));
    for (final value in [
      {...good, 'id': 'e' * 64},
      {...good, 'version': 1.0},
      {...good, 'extra': true},
      {...good, 'display': Uint8List(96 * 1024 + 1)},
      {...good, 'display': Uint8List(0)},
      {
        ...good,
        'display': Uint8List.fromList([255]),
      },
      {
        ...good,
        'display': Uint8List.fromList([123]),
      },
    ]) {
      expect(() => parse(value), throwsA(isA<NativeFailure>()));
    }
  });
  test('frames are bounded and a malformed later frame cannot yield partial output', () {
    final good = {'size': 21, 'modules': '1' * 441};
    for (final frames in [
      [],
      List.filled(7, good),
      [
        good,
        {'size': 22, 'modules': '1' * 484},
      ],
      [
        {'size': 121, 'modules': '1' * 14641},
      ],
      [
        {'size': 21, 'modules': '2' * 441},
      ],
      [
        {'size': 21, 'modules': '1' * 440},
      ],
      [
        {...good, 'extra': true},
      ],
    ]) {
      expect(
        () =>
            parse(reply({...responseDisplayFields(review), 'frames': frames})),
        throwsA(isA<NativeFailure>()),
      );
    }
  });
  test('specific approval channel carries only exact review selection and returns matrix display', () async {
    const channel = MethodChannel('com.chainapsis.seal/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'approveVaultReview');
      expect(call.arguments, {
        'version': 1,
        'id': id,
        'handle': review.handle,
        'requestDigest': review.requestDigest,
        'reviewHash': review.reviewHash,
        'effectHash': review.effectHash,
      });
      return reply(responseDisplayFields(review));
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final display = await PlatformReviewScanService().approve(id, review);
    expect(display.frames, hasLength(1));
    display.close();
  });

  test('batch display requires the complete immutable parent binding and item count', () {
    final batch = IndependentBatchReview.fromNative(independentBatchReview());
    SigningResponseDisplay parseBatch(Map<String, dynamic> fields) =>
        SigningResponseDisplay.fromReply(reply(fields), id: id, review: batch);
    final display = parseBatch(responseDisplayFields(batch));
    expect(display.requestId, batch.batchIdHex);
    display.close();
    for (final entry in <String, Object>{
      'profile': 'multiple_recipient_v1',
      'batchId': 'e' * 64,
      'batchDigest': 'e' * 64,
      'reviewHash': 'e' * 64,
      'itemCount': batch.items.length - 1,
      'requestDigest': 'e' * 64,
    }.entries) {
      expect(
        () => parseBatch({
          ...responseDisplayFields(batch),
          entry.key: entry.value,
        }),
        throwsA(isA<NativeFailure>()),
      );
    }
  });
}
