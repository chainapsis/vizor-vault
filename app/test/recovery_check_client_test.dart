import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/settings/native/recovery_check_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final client = PlatformRecoveryCheckClient();

  tearDown(() => messenger.setMockMessageHandler(credentialChannelName, null));

  test('verify borrows indices, sends recoveryCheck.verify on secret channel, and wipes packet', () async {
    final native = Completer<ByteData?>();
    ByteData? sent;
    String? operation;
    messenger.setMockMessageHandler(credentialChannelName, (packet) {
      sent = packet;
      final call = codec.decodeMethodCall(packet!);
      expect(call.method, 'recoveryCheck.verify');
      final fields = call.arguments as Map;
      expect(fields.keys.toSet(), {'version', 'operation', 'indices'});
      expect(fields['version'], 1);
      operation = fields['operation'] as String;
      expect(operation, matches(RegExp(r'^[0-9a-f]{64}$')));
      final indices = fields['indices'] as Uint8List;
      expect(indices.length, 48);
      expect(indices[47], 102);
      return native.future;
    });

    final bytes = Uint8List(48)..[47] = 102;
    final payload = RecoveryWordsPayload(bytes);
    final pending = client.verify(payload);
    expect(sent!.buffer.asUint8List(), everyElement(0));
    // Caller still owns payload until reply settles.
    expect(bytes[47], 102);
    await Future<void>.delayed(Duration.zero);
    native.complete(
      codec.encodeSuccessEnvelope({
        'version': 1,
        'operation': operation!,
        'status': 'matched',
      }),
    );
    expect(await pending, RecoveryCheckOutcome.matched);
    expect(sent!.buffer.asUint8List(), everyElement(0));
    payload.dispose();
    expect(bytes, everyElement(0));
  });

  test('verify decodes mismatch and invalidWords outcomes', () async {
    for (final (wire, expected) in const [
      ('mismatch', RecoveryCheckOutcome.mismatch),
      ('invalidWords', RecoveryCheckOutcome.invalidWords),
    ]) {
      messenger.setMockMessageHandler(credentialChannelName, (packet) async {
        final fields = codec.decodeMethodCall(packet!).arguments as Map;
        return codec.encodeSuccessEnvelope({
          'version': 1,
          'operation': fields['operation'],
          'status': wire,
        });
      });
      final payload = RecoveryWordsPayload(Uint8List(48));
      expect(await client.verify(payload), expected);
      payload.dispose();
    }
  });

  test('verify propagates closed native failure codes', () async {
    for (final code in const [
      'vault_inactive',
      'vault_unavailable',
      'vault_invalid_input',
      'vault_storage',
    ]) {
      messenger.setMockMessageHandler(credentialChannelName, (packet) async {
        final fields = codec.decodeMethodCall(packet!).arguments as Map;
        return codec.encodeSuccessEnvelope({
          'version': 1,
          'operation': fields['operation'],
          'status': 'failed',
          'code': code,
        });
      });
      final payload = RecoveryWordsPayload(Uint8List(48));
      await expectLater(
        client.verify(payload),
        throwsA(isA<NativeFailure>().having((e) => e.code, 'code', code)),
      );
      payload.dispose();
    }
  });

  test('verify fails closed on mismatched operation, extra keys, unknown code, or error envelope', () async {
    final malformed = <ByteData Function(String)>[
      (_) => codec.encodeSuccessEnvelope({
        'version': 1,
        'operation': '0'.padLeft(64, '0'),
        'status': 'matched',
      }),
      (op) => codec.encodeSuccessEnvelope({
        'version': 1,
        'operation': op,
        'status': 'matched',
        'extra': true,
      }),
      (op) => codec.encodeSuccessEnvelope({
        'version': 1,
        'operation': op,
        'status': 'failed',
        'code': 'unexpected_code',
      }),
      (_) => codec.encodeErrorEnvelope(
        code: 'provider-secret',
        message: 'never expose provider text',
      ),
    ];
    for (final encode in malformed) {
      messenger.setMockMessageHandler(credentialChannelName, (packet) async {
        final fields = codec.decodeMethodCall(packet!).arguments as Map;
        return encode(fields['operation'] as String);
      });
      final payload = RecoveryWordsPayload(Uint8List(48));
      await expectLater(
        client.verify(payload),
        throwsA(
          isA<NativeFailure>().having((e) => e.code, 'code', 'vault_storage'),
        ),
      );
      payload.dispose();
    }
  });
}
