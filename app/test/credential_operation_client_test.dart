import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';

const codec = StandardMethodCodec();
final operation = '1'.padLeft(64, '0');
CredentialToken token() =>
    CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!;
Map<String, Object?> done() => {
  'version': 1,
  'operation': operation,
  'next': 'done',
  'result': {
    'outcome': 'cancelled',
    'selectionSession': null,
    'biometricEnrollmentRetired': false,
    'value': null,
  },
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  PlatformCredentialOperationClient? client;
  PlatformCredentialOperationClient create() =>
      client = PlatformCredentialOperationClient();
  tearDown(() {
    client?.dispose();
    client = null;
    messenger.setMockMessageHandler(credentialChannelName, null);
  });
  test('PIN and one-use token seal synchronously; encoded allocation clears on terminal reply', () async {
    final native = Completer<ByteData?>();
    ByteData? sent;
    messenger.setMockMessageHandler(credentialChannelName, (packet) {
      sent = packet;
      final call = codec.decodeMethodCall(packet!);
      expect(call.method, 'verify');
      final fields = call.arguments as Map;
      expect(fields.keys.toSet(), {
        'version',
        'operation',
        'token',
        'method',
        'primary',
        'confirmation',
      });
      expect(fields['primary'], [48, 49, 50, 51, 52, 53]);
      expect(fields['confirmation'], isNull);
      return native.future;
    });
    final bytes = Uint8List.fromList([48, 49, 50, 51, 52, 53]);
    final input = SecretPayload.pin(bytes);
    final capability = token();
    final pending = create().submit(
      operation,
      capability,
      input,
      commit: false,
    );
    expect(input.isDisposed, isTrue);
    expect(bytes, everyElement(0));
    expect(() => capability.take(), throwsA(isA<CredentialFailure>()));
    await Future<void>.delayed(Duration.zero);
    expect(sent!.buffer.asUint8List().any((b) => b != 0), isTrue);
    native.complete(codec.encodeSuccessEnvelope(done()));
    expect(await pending, isA<CredentialDone>());
    expect(sent!.buffer.asUint8List(), everyElement(0));
  });
  test(
    'combined password commit bounds and wipes each field independently',
    () async {
      messenger.setMockMessageHandler(credentialChannelName, (packet) async {
        final call = codec.decodeMethodCall(packet!);
        expect(call.method, 'commit');
        final fields = call.arguments as Map;
        expect(fields['primary'], List.filled(64, 65));
        expect(fields['confirmation'], List.filled(64, 66));
        return codec.encodeSuccessEnvelope(done());
      });
      final a = Uint8List.fromList(List.filled(64, 65));
      final b = Uint8List.fromList(List.filled(64, 66));
      await create().submit(
        operation,
        token(),
        SecretPayload.password(a, confirmation: b),
        commit: true,
      );
      expect(a, everyElement(0));
      expect(b, everyElement(0));
    },
  );
  test('invalid values and encoder exceptions wipe transferred buffers', () {
    final a = Uint8List.fromList(List.filled(65, 65));
    final b = Uint8List.fromList(List.filled(8, 66));
    expect(
      () => SecretPayload.password(a, confirmation: b),
      throwsA(isA<CredentialFailure>()),
    );
    expect(a, everyElement(0));
    expect(b, everyElement(0));
    final bytes = Uint8List.fromList(List.filled(8, 67));
    final input = SecretPayload.password(bytes);
    expect(
      () => input.encodeOnce((_, _) => throw StateError('synthetic encoder')),
      throwsStateError,
    );
    expect(bytes, everyElement(0));
    expect(input.toString(), 'SecretPayload');
  });
  test(
    'late reply after disposal still clears packet and cannot succeed',
    () async {
      final reply = Completer<ByteData?>();
      ByteData? sent;
      messenger.setMockMessageHandler(credentialChannelName, (packet) {
        sent = packet;
        return reply.future;
      });
      final c = create();
      final pending = c.submit(
        operation,
        token(),
        SecretPayload.pin(Uint8List.fromList(List.filled(6, 49))),
        commit: false,
      );
      final assertion = expectLater(pending, throwsA(isA<CredentialFailure>()));
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      reply.complete(codec.encodeSuccessEnvelope(done()));
      await assertion;
      expect(sent!.buffer.asUint8List(), everyElement(0));
    },
  );
  test('oversize and provider errors fail with a fixed error without decoding details', () async {
    for (final reply in [
      ByteData(4097),
      codec.encodeErrorEnvelope(
        code: 'synthetic',
        message: 'untrusted',
        details: {'opaque': true},
      ),
      null,
    ]) {
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) async => reply,
      );
      final c = create();
      await expectLater(
        c.attach(),
        throwsA(
          predicate(
            (e) =>
                e is CredentialFailure &&
                e.code == CredentialFailureCode.transport,
          ),
        ),
      );
      c.dispose();
    }
  });
  test('biometric retries send only the single-use capability', () async {
    final client = create();
    final started = client.biometricStarts.first;
    final reply = Completer<ByteData?>();
    messenger.handlePlatformMessage(
      credentialChannelName,
      codec.encodeMethodCall(
        MethodCall('biometricStarted', {
          'version': 1,
          'operation': operation,
          'biometricName': 'Optic ID',
        }),
      ),
      reply.complete,
    );
    await reply.future;
    expect((await started).name, 'Optic ID');
    ByteData? sent;
    messenger.setMockMessageHandler(credentialChannelName, (packet) async {
      sent = packet;
      final call = codec.decodeMethodCall(packet!);
      expect(call.method, 'retryBiometric');
      expect((call.arguments as Map).keys.toSet(), {
        'operation',
        'version',
        'token',
      });
      return codec.encodeSuccessEnvelope(done());
    });
    final capability = token();
    expect(
      await client.retryBiometric(operation, capability),
      isA<CredentialDone>(),
    );
    expect(() => capability.take(), throwsA(isA<CredentialFailure>()));
    expect(sent!.buffer.asUint8List(), everyElement(0));
  });

  test('incoming privacy and revoke events return immediately without renderer ACK', () async {
    final c = create();
    final events = <PrivacyCover>[];
    final subscription = c.privacyCovers.listen(events.add);
    final reply = Completer<ByteData?>();
    messenger.handlePlatformMessage(
      credentialChannelName,
      codec.encodeMethodCall(
        const MethodCall('privacyCover', {
          'version': 1,
          'coverEpoch': 1,
          'selectionEpoch': 1,
          'state': 'locked',
        }),
      ),
      reply.complete,
    );
    expect(codec.decodeEnvelope((await reply.future)!), isNull);
    expect(events.single.state, PrivacyState.locked);
    await subscription.cancel();
  });
  test('only a locked tuple can announce a settled lock', () async {
    final client = create();
    final events = <PrivacyCover>[];
    final subscription = client.privacyCovers.listen(events.add);
    for (final state in PrivacyState.values) {
      await messenger.handlePlatformMessage(
        credentialChannelName,
        codec.encodeMethodCall(
          MethodCall('privacyLockSettled', PrivacyCover(5, 3, state).fields),
        ),
        (_) {},
      );
    }
    expect(events.single.settledLock, isTrue);
    expect(
      events.single.fields,
      const PrivacyCover(5, 3, PrivacyState.locked).fields,
    );
    await subscription.cancel();
  });

  test('one handler owner per engine and a replacement after disposal', () {
    final first = create();
    expect(
      () => PlatformCredentialOperationClient(),
      throwsA(isA<CredentialFailure>()),
    );
    first.dispose();
    create();
  });
}
