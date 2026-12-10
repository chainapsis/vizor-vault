import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/setup/native/recovery_input_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final binding = RecoveryInputBinding(
    '1'.padLeft(64, '0'),
    2,
    4,
    '2'.padLeft(64, '0'),
  );
  final client = PlatformRecoveryInputClient();
  Map<String, Object> reply(String status) => {
    ...binding.fields,
    'status': status,
  };
  tearDown(() => messenger.setMockMessageHandler(credentialChannelName, null));

  test(
    'input capability is adopted before the shared reply copy is erased',
    () async {
      ByteData? sent;
      messenger.setMockMessageHandler(credentialChannelName, (packet) async {
        sent = packet;
        final call = codec.decodeMethodCall(packet!);
        expect(call.method, 'recoveryInput.begin');
        expect(call.arguments, binding.fields);
        return codec.encodeSuccessEnvelope({
          ...reply('input'),
          'token': Uint8List(32)..fillRange(0, 32, 7),
        });
      });
      final token = await client.begin(binding);
      final adopted = token.take();
      expect(adopted, everyElement(7));
      adopted.fillRange(0, adopted.length, 0);
      expect(sent!.buffer.asUint8List(), everyElement(0));
    },
  );

  test('submit consumes the capability and indices before waiting, then wipes packet', () async {
    final native = Completer<ByteData?>();
    ByteData? sent;
    messenger.setMockMessageHandler(credentialChannelName, (packet) {
      sent = packet;
      final call = codec.decodeMethodCall(packet!);
      expect(call.method, 'recoveryInput.submit');
      final fields = call.arguments as Map;
      expect(fields.keys.toSet(), {...binding.fields.keys, 'token', 'indices'});
      expect((fields['indices'] as Uint8List).length, 48);
      return native.future;
    });
    final bytes = Uint8List(48)..[1] = 1;
    final payload = RecoveryWordsPayload(bytes);
    final token = CredentialToken.parse(Uint8List(32)..fillRange(0, 32, 1))!;
    final pending = client.submit(binding, token, payload);
    expect(bytes, everyElement(0));
    expect(() => token.take(), throwsA(isA<CredentialFailure>()));
    await Future<void>.delayed(Duration.zero);
    native.complete(codec.encodeSuccessEnvelope(reply('accepted')));
    expect(await pending, RecoveryInputSubmit.accepted);
    expect(sent!.buffer.asUint8List(), everyElement(0));
  });

  test(
    'invalid checksum is a closed retry result without any returned words',
    () async {
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) async => codec.encodeSuccessEnvelope(reply('invalidWords')),
      );
      final result = await client.submit(
        binding,
        CredentialToken.parse(Uint8List(32)..fillRange(0, 32, 1))!,
        RecoveryWordsPayload(Uint8List(48)),
      );
      expect(result, RecoveryInputSubmit.invalidWords);
    },
  );

  test(
    'stale binding and provider error envelope cannot enter the result',
    () async {
      for (final encoded in [
        codec.encodeSuccessEnvelope({
          ...reply('input'),
          'revision': 3,
          'token': Uint8List(32)..fillRange(0, 32, 1),
        }),
        codec.encodeErrorEnvelope(
          code: 'provider-secret',
          message: 'never decode provider text',
        ),
      ]) {
        messenger.setMockMessageHandler(
          credentialChannelName,
          (_) async => encoded,
        );
        await expectLater(
          client.begin(binding),
          throwsA(
            isA<NativeFailure>().having((e) => e.code, 'code', 'vault_storage'),
          ),
        );
      }
    },
  );

  test('known native rejection and closed/absent cancellation preserve their contract', () async {
    messenger.setMockMessageHandler(
      credentialChannelName,
      (_) async => codec.encodeSuccessEnvelope({
        ...reply('failed'),
        'code': 'vault_busy',
      }),
    );
    await expectLater(
      client.begin(binding),
      throwsA(isA<NativeFailure>().having((e) => e.code, 'code', 'vault_busy')),
    );
    for (final status in ['closed', 'absent']) {
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) async => codec.encodeSuccessEnvelope(reply(status)),
      );
      await client.cancel(binding);
    }
  });
}
