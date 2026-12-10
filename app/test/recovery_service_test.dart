import 'support/credential_terminal_fixture.dart';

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
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  for (final quiz in [false, true]) {
    test(
      'resumeDisplay sends only the existing parent correlation; quiz=$quiz',
      () async {
        final owner = SetupFlowSnapshot(
          id: id,
          generation: 7,
          revision: 10,
          phase: quiz ? SetupFlowPhase.quizReady : SetupFlowPhase.wordsReady,
          round: quiz ? 4 : null,
          triesLeft: quiz ? 2 : null,
        );
        final response = <String, Object>{
          'version': 1,
          'id': id,
          'generation': 7,
          'revision': 11,
          'phase': owner.phase.name,
          if (quiz) ...{'round': 4, 'triesLeft': 2},
        };
        final client = PlatformRecoveryClient(
          credentialOperations: const TerminalCredentialRunner(),
        );
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'continueSetupFlow');
          final fields = Map.of(call.arguments as Map)..remove('operation');
          expect(fields, {
            'version': 1,
            'id': id,
            'generation': 7,
            'revision': 10,
            'action': 'resumeDisplay',
          });
          return Map.of(response);
        });
        final next = await client.resumeDisplay(owner);
        expect(next.generation, 7);
        expect(next.revision, 11);
        for (final invalid in <Map<String, Object>>[
          {...response, 'revision': 10},
          {...response, 'generation': 8},
          {...response, 'words': <String>[]},
          if (quiz) {...response, 'round': 6},
          if (quiz) {...response, 'triesLeft': 3},
        ]) {
          mockCredentialMethods(
            messenger,
            channel,
            (_) async => Map.of(invalid),
          );
          await expectLater(
            client.resumeDisplay(owner),
            fails('invalid_recovery_result'),
          );
        }
      },
    );
  }

  test(
    'begin sends only exact public correlation mode and measured profile',
    () async {
      for (final mode in RecoveryMode.values) {
        for (final profile in RecoveryProfile.values) {
          mockCredentialMethods(messenger, channel, (call) async {
            expect(call.method, 'beginSetupFlow');
            expect(call.arguments, {
              'version': 1,
              'id': id,
              'mode': mode.name,
              'profile': profile.wireId,
            });
            return lock();
          });
          final frame = await PlatformRecoveryClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).begin(id, mode, profile);
          expect(frame.phase, SetupFlowPhase.lockChoice);
          expect(frame.generation, 7);
        }
      }
    },
  );

  test(
    'five commands retain exact owner and frame revision without secret fields',
    () async {
      final client = PlatformRecoveryClient(
        credentialOperations: const TerminalCredentialRunner(),
      );
      mockCredentialMethods(messenger, channel, (_) async => lock());
      final frame = await client.begin(
        id,
        RecoveryMode.create,
        RecoveryProfile.androidTee,
      );
      final commands = <String>[];
      mockCredentialMethods(messenger, channel, (call) async {
        commands.add(call.method);
        final fields = Map<Object?, Object?>.from(call.arguments as Map)
          ..remove('operation');
        expect(fields['id'], id);
        expect(fields['generation'], 7);
        switch (call.method) {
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
        mockCredentialMethods(messenger, channel, (_) async => reply);
        await expectLater(
          PlatformRecoveryClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).begin(id, RecoveryMode.create, RecoveryProfile.iosKeychain),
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
      mockCredentialMethods(messenger, channel, (_) async => reply);
      await expectLater(
        PlatformRecoveryClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).continueFlow(frame, SetupCredentialMethod.pin, false),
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
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw PlatformException(
          code: code,
          message: 'private metadata',
          details: {'words': 'never-return'},
        ),
      );
      await expectLater(
        PlatformRecoveryClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).begin(id, RecoveryMode.restore, RecoveryProfile.iosKeychain),
        fails(code == 'private-provider-code' ? 'recovery_unavailable' : code),
      );
    }
  });
}
