import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';

void main() {
  test('raw UTF8 pair is encoded once without normalization and both owned inputs clear', () {
    final primary = utf8.encode(' Public\u00a0Fixture\u0301 ');
    final confirmation = Uint8List.fromList(primary);
    final expected = Uint8List.fromList(primary);
    final payload = PassphraseAccountPayload(primary, confirmation);
    final packet = payload.encodeOnce((a, b) {
      expect(a, expected);
      expect(b, expected);
      return const StandardMethodCodec().encodeMethodCall(
        MethodCall('publicFixture', {'a': a, 'b': b}),
      );
    });
    expect(primary, everyElement(0));
    expect(confirmation, everyElement(0));
    expect(payload.isDisposed, isTrue);
    expect(
      () => payload.encodeOnce((_, _) => ByteData(0)),
      throwsA(isA<CredentialFailure>()),
    );
    packet.buffer.asUint8List().fillRange(0, packet.lengthInBytes, 0);
    expected.fillRange(0, expected.length, 0);
  });

  test('both field bounds dispose the pair on rejection, failed encoding and cancellation', () {
    for (final sizes in [(0, 1), (1, 0), (257, 1), (1, 257)]) {
      final a = Uint8List(sizes.$1)..fillRange(0, sizes.$1, 65);
      final b = Uint8List(sizes.$2)..fillRange(0, sizes.$2, 66);
      expect(
        () => PassphraseAccountPayload(a, b),
        throwsA(isA<CredentialFailure>()),
      );
      expect(a, everyElement(0));
      expect(b, everyElement(0));
    }
    for (final encode in [true, false]) {
      final a = Uint8List(256)..fillRange(0, 256, 65);
      final b = Uint8List(256)..fillRange(0, 256, 66);
      final payload = PassphraseAccountPayload(a, b);
      if (encode) {
        expect(
          () => payload.encodeOnce(
            (_, _) => throw StateError('synthetic encoder failure'),
          ),
          throwsStateError,
        );
      } else {
        payload.dispose();
        payload.dispose();
      }
      expect(a, everyElement(0));
      expect(b, everyElement(0));
    }
  });
}
