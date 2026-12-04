import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'a' * 64;
  Map<String, Object> lock({int revision = 1}) => {
    'version': 1,
    'id': id,
    'generation': 7,
    'revision': revision,
    'phase': 'lockChoice',
    'method': 'pin',
    'useBiometrics': false,
    'biometricName': 'Fingerprint',
    'biometricAvailability': 'available',
  };
  Map<String, Object> terminal(String phase, {int revision = 3}) => {
    'version': 1,
    'id': id,
    'generation': 7,
    'revision': revision,
    'phase': phase,
  };
  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((v) => v.code, 'code', code));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'begin sends only exact public correlation mode and measured profile',
    () async {
      for (final mode in RecoveryMode.values) {
        for (final profile in RecoveryProfile.values) {
          messenger.setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'beginSetupFlow');
            expect(call.arguments, {
              'version': 1,
              'id': id,
              'mode': mode.name,
              'profile': profile.wireId,
            });
            return lock();
          });
          final frame = await PlatformRecoveryClient().begin(id, mode, profile);
          expect(frame.phase, SetupFlowPhase.lockChoice);
          expect(frame.generation, 7);
        }
      }
    },
  );

  test(
    'five commands retain exact owner and frame revision without secret fields',
    () async {
      final client = PlatformRecoveryClient();
      messenger.setMockMethodCallHandler(channel, (_) async => lock());
      final frame = await client.begin(
        id,
        RecoveryMode.create,
        RecoveryProfile.androidTee,
      );
      final commands = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        commands.add(call.method);
        final fields = Map<Object?, Object?>.from(call.arguments as Map);
        expect(fields['id'], id);
        expect(fields['generation'], 7);
        switch (call.method) {
          case 'acknowledgeSetupFrame':
            expect(fields, {
              'version': 1,
              'id': id,
              'generation': 7,
              'revision': 1,
            });
            return {...fields, 'acknowledged': true};
          case 'continueSetupFlow':
            expect(fields, {
              'version': 1,
              'id': id,
              'generation': 7,
              'revision': 1,
              'method': 'password',
              'useBiometrics': true,
            });
            return lock(revision: 3);
          case 'readSetupFlow':
            expect(fields, {'version': 1, 'id': id, 'generation': 7});
            return terminal('nativeFlow', revision: 2);
          case 'cancelSetupFlow':
            expect(fields, {'version': 1, 'id': id, 'generation': 7});
            return terminal('completed');
          default:
            fail('Unexpected command');
        }
      });
      await client.acknowledgeFrame(frame);
      expect(
        (await client.continueFlow(
          frame,
          SetupCredentialMethod.password,
          true,
        )).revision,
        3,
      );
      expect((await client.read(frame)).phase, SetupFlowPhase.nativeFlow);
      expect((await client.cancel(frame)).phase, SetupFlowPhase.completed);
      expect(commands, [
        'acknowledgeSetupFrame',
        'continueSetupFlow',
        'readSetupFlow',
        'cancelSetupFlow',
      ]);
    },
  );

  test(
    'begin rejects malformed expanded and mismatched public receipts',
    () async {
      for (final reply in <Object?>[
        null,
        {},
        {...lock(), 'version': true},
        {...lock(), 'version': 1.0},
        {...lock(), 'generation': 0},
        {...lock(), 'generation': 1.0},
        {...lock(), 'id': 'b' * 64},
        {...lock(), 'revision': 2},
        {...lock(), 'words': []},
        {...lock(), 'method': 'devicePasscode'},
        {...lock(), 'biometricName': 'provider text'},
        {
          ...lock(),
          'biometricAvailability': 'noHardware',
          'useBiometrics': true,
        },
        terminal('completed', revision: 1),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          PlatformRecoveryClient().begin(
            id,
            RecoveryMode.create,
            RecoveryProfile.iosKeychain,
          ),
          fails('invalid_recovery_result'),
        );
      }
    },
  );

  test('continue refuses wrong generation skipped revision and opaque error details', () async {
    final frame = SetupFlowSnapshot.parse(lock(), id);
    for (final reply in [
      terminal('completed', revision: 2),
      {...terminal('completed'), 'generation': 8},
      terminal('nativeFlow'),
      {...terminal('failed'), 'code': 'provider private text'},
      {...terminal('completed'), 'credential': 'synthetic-should-not-cross'},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        PlatformRecoveryClient().continueFlow(
          frame,
          SetupCredentialMethod.pin,
          false,
        ),
        fails('invalid_recovery_result'),
      );
    }
  });

  test('absent is observation only and exact ACK never accepts false or another frame', () async {
    final client = PlatformRecoveryClient();
    final frame = SetupFlowSnapshot.parse(lock(), id);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'id': id, 'generation': 7, 'phase': 'absent'},
    );
    expect((await client.read(frame)).phase, SetupFlowPhase.absent);
    for (final ack in <Object?>[
      null,
      {
        'version': 1,
        'id': id,
        'generation': 7,
        'revision': 1,
        'acknowledged': false,
      },
      {
        'version': 1,
        'id': id,
        'generation': 7,
        'revision': 3,
        'acknowledged': true,
      },
      {
        'version': 1,
        'id': id,
        'generation': 7.0,
        'revision': 1,
        'acknowledged': true,
      },
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => ack);
      await expectLater(
        client.acknowledgeFrame(frame),
        fails('invalid_recovery_result'),
      );
    }
  });

  test('fixed native failures retain no provider message or details', () async {
    for (final code in [
      'vault_storage',
      'vault_recovery_interrupted',
      'private-provider-code',
    ]) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(
          code: code,
          message: 'private metadata',
          details: {'words': 'never-return'},
        ),
      );
      await expectLater(
        PlatformRecoveryClient().begin(
          id,
          RecoveryMode.restore,
          RecoveryProfile.iosKeychain,
        ),
        fails(code == 'private-provider-code' ? 'recovery_unavailable' : code),
      );
    }
  });
}
