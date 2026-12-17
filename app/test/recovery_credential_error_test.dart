import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/credential_operation_actor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'a' * 64;
  for (final entry in [
    (backup: false, code: 'vault_expired'),
    (backup: true, code: 'vault_screen_capture_active'),
    (backup: false, code: 'untrusted_provider_code'),
    // Android's transient-cover refusal; the controller pauses on it.
    (backup: true, code: 'vault_inactive'),
  ]) {
    test(
      'real credential runner normalizes setup pre-admission ${entry.code} backup=${entry.backup}',
      () async {
        final native = CredentialOperationActor();
        final credentials = CredentialRouteController(native);
        final client = PlatformRecoveryClient(
          credentialOperations: credentials,
        );
        addTearDown(() async {
          credentials.dispose();
          await native.dispose();
          messenger.setMockMethodCallHandler(channel, null);
        });
        var calls = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls++;
          expect(call.method, 'continueSetupFlow');
          expect(
            (call.arguments as Map)['operation'],
            matches(RegExp(r'^[0-9a-f]{64}$')),
          );
          throw PlatformException(
            code: entry.code,
            message: 'untrusted provider message',
            details: {'provider': 'untrusted'},
          );
        });
        final frame = SetupFlowSnapshot(
          id: id,
          generation: 1,
          revision: 1,
          phase: entry.backup
              ? SetupFlowPhase.backupIntroduction
              : SetupFlowPhase.lockChoice,
        );
        await expectLater(
          entry.backup
              ? client.continueBackup(frame, SetupBackupAction.revealWords)
              : client.continueFlow(frame, SetupCredentialMethod.pin, false),
          throwsA(
            isA<NativeFailure>().having(
              (error) => error.code,
              'fixed code',
              entry.code == 'untrusted_provider_code'
                  ? 'recovery_unavailable'
                  : entry.code,
            ),
          ),
        );
        expect(calls, 1);
        expect(native.revokes, 0);
        expect(native.comparisons, 0);
        expect(credentials.frame, isNull);
      },
    );
  }

  // iOS refuses a credential start under cover with a closed failed step.
  for (final (step, code) in [
    ('inactive', 'vault_inactive'),
    ('busy', 'vault_busy'),
  ]) {
    test(
      'real credential runner maps an iOS $step start refusal to $code',
      () async {
        final native = CredentialOperationActor();
        final credentials = CredentialRouteController(native);
        final client = PlatformRecoveryClient(
          credentialOperations: credentials,
        );
        addTearDown(() async {
          credentials.dispose();
          await native.dispose();
          messenger.setMockMethodCallHandler(channel, null);
        });
        messenger.setMockMethodCallHandler(channel, (call) async {
          final operation = (call.arguments as Map)['operation'] as String;
          return {
            'version': 1,
            'operation': operation,
            'next': 'failed',
            'code': step,
          };
        });
        await expectLater(
          client.continueBackup(
            SetupFlowSnapshot(
              id: id,
              generation: 1,
              revision: 1,
              phase: SetupFlowPhase.backupConfirmed,
            ),
            SetupBackupAction.save,
          ),
          throwsA(
            isA<NativeFailure>().having((error) => error.code, 'code', code),
          ),
        );
      },
    );
  }
}
