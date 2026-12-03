import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/biometric_confirmation.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    PlatformPrivacyEventClient.instance;
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<Object?> emit(Object? arguments) async {
    Object? response;
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        MethodCall('vaultBiometricConfirmation', arguments),
      ),
      (data) => response = codec.decodeEnvelope(data!),
    );
    return response;
  }

  Future<({Future<void> result, String id, Completer<Object?> native})> begin(
    BiometricConfirmationHandler? handler,
  ) async {
    final entered = Completer<Map>();
    final native = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'configureVaultBiometrics');
      final args = call.arguments as Map;
      expect(args.keys, unorderedEquals(['version', 'id']));
      expect(args['version'], 1);
      expect(isPrivateOperationId(args['id']), isTrue);
      entered.complete(args);
      return native.future;
    });
    final result = PlatformVaultClient().configureBiometrics(confirm: handler);
    addTearDown(() async {
      if (!native.isCompleted) {
        native.complete({'version': 1, 'status': 'cancelled'});
      }
      await result.catchError((Object _) {});
    });
    final arguments = await entered.future;
    return (result: result, id: arguments['id'] as String, native: native);
  }

  Map<String, Object> request(
    String id, {
    bool enable = true,
    String name = 'Face ID',
  }) => {'version': 1, 'id': id, 'enable': enable, 'biometricName': name};

  for (final enable in [true, false]) {
    test(
      'iOS replies only to its native $enable choice and exact caller',
      () async {
        final received = <BiometricConfirmation>[];
        final call = await begin((confirmation) async {
          received.add(confirmation);
          expect(confirmation.enable, enable);
          expect(confirmation.biometricName, 'Touch ID');
          return true;
        });
        final reply = await emit(
          request(call.id, enable: enable, name: 'Touch ID'),
        );
        expect(reply, {'version': 1, 'id': call.id, 'confirmed': true});
        expect(received, hasLength(1));
        expect(received.single.isCurrent, isFalse);
        expect(await emit(request(call.id, enable: enable)), {
          'version': 1,
          'id': call.id,
          'confirmed': false,
        });
        call.native.complete({'version': 1, 'status': 'configured'});
        await call.result;
      },
    );
  }
  test(
    'foreign and duplicate requests cannot replace an outstanding UI',
    () async {
      final entered = Completer<void>(), answer = Completer<bool>();
      var shown = 0;
      final call = await begin((confirmation) {
        shown++;
        entered.complete();
        return answer.future;
      });
      const foreign =
          'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff';
      expect(await emit(request(foreign)), {
        'version': 1,
        'id': foreign,
        'confirmed': false,
      });
      expect(shown, 0);
      final pending = emit(request(call.id));
      await entered.future;
      expect(await emit(request(call.id)), {
        'version': 1,
        'id': call.id,
        'confirmed': false,
      });
      expect(shown, 1);
      answer.complete(true);
      expect(await pending, {'version': 1, 'id': call.id, 'confirmed': true});
      call.native.complete({'version': 1, 'status': 'configured'});
      await call.result;
    },
  );
  test(
    'native completion invalidates pending UI and ignores its late answer',
    () async {
      final entered = Completer<BiometricConfirmation>(),
          answer = Completer<bool>();
      final old = await begin((confirmation) {
        entered.complete(confirmation);
        return answer.future;
      });
      final pending = emit(request(old.id));
      final obsolete = await entered.future;
      old.native.complete({'version': 1, 'status': 'cancelled'});
      await old.result;
      expect(obsolete.isCurrent, isFalse);
      expect(await pending, {'version': 1, 'id': old.id, 'confirmed': false});
      final successor = await begin((_) async => true);
      expect(successor.id, isNot(old.id));
      answer.complete(true);
      expect(await emit(request(old.id)), {
        'version': 1,
        'id': old.id,
        'confirmed': false,
      });
      expect(await emit(request(successor.id)), {
        'version': 1,
        'id': successor.id,
        'confirmed': true,
      });
      successor.native.complete({'version': 1, 'status': 'configured'});
      await successor.result;
    },
  );
  test(
    'native failure invalidates pending confirmation before propagation',
    () async {
      final entered = Completer<BiometricConfirmation>(),
          answer = Completer<bool>();
      final call = await begin((confirmation) {
        entered.complete(confirmation);
        return answer.future;
      });
      final pending = emit(request(call.id));
      final confirmation = await entered.future;
      final failed = expectLater(call.result, throwsA(isA<NativeFailure>()));
      call.native.completeError(PlatformException(code: 'vault_denied'));
      await failed;
      expect(confirmation.isCurrent, isFalse);
      expect(await pending, {'version': 1, 'id': call.id, 'confirmed': false});
      answer.complete(true);
    },
  );
  test(
    'missing or failed UI handler cannot confirm a native request',
    () async {
      for (final handler in <BiometricConfirmationHandler?>[
        null,
        (_) async => throw StateError('public fixture'),
      ]) {
        final call = await begin(handler);
        expect(await emit(request(call.id)), {
          'version': 1,
          'id': call.id,
          'confirmed': false,
        });
        call.native.complete({'version': 1, 'status': 'cancelled'});
        await call.result;
      }
    },
  );
  test('malformed native payload is refused without presenting it', () async {
    var shown = 0;
    final call = await begin((_) async {
      shown++;
      return true;
    });
    expect(
      await emit({...request(call.id), 'authorization': 'forbidden'}),
      isNull,
    );
    expect(shown, 0);
    call.native.complete({'version': 1, 'status': 'cancelled'});
    await call.result;
  });
  test(
    'Android keeps its existing native call and opens no Flutter confirmation',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'configureVaultBiometrics');
        expect(call.arguments, isNull);
        return {'version': 1, 'status': 'configured'};
      });
      await PlatformVaultClient().configureBiometrics(
        confirm: (_) async {
          fail('Android must not request another confirmation');
        },
      );
    },
  );
}
