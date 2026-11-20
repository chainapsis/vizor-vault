import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/recovery_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((value) => value.code, 'code', code));

  test(
    'recovery sends only the version mode and exact selected profile',
    () async {
      for (final mode in RecoveryMode.values) {
        for (final profile in RecoveryProfile.values) {
          messenger.setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'launchRecovery');
            expect(call.arguments, {
              'version': 1,
              'mode': mode.name,
              'profile': profile.wireId,
            });
            return {'version': 1, 'status': 'completed'};
          });
          expect(
            await PlatformRecoveryService().launch(mode, profile),
            RecoveryOutcome.completed,
          );
        }
      }
    },
  );

  test(
    'recovery rejects missing expanded and noninteger success responses',
    () async {
      for (final reply in [
        null,
        {},
        {'version': 1.0, 'status': 'completed'},
        {'version': true, 'status': 'completed'},
        {'version': 2, 'status': 'completed'},
        {'version': 1, 'status': 'ready'},
        {'version': 1, 'status': 'completed', 'words': []},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          PlatformRecoveryService().launch(
            RecoveryMode.create,
            RecoveryProfile.androidStrongBox,
          ),
          fails('invalid_recovery_result'),
        );
      }
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'version': 1, 'status': 'cancelled'},
      );
      expect(
        await PlatformRecoveryService().launch(
          RecoveryMode.restore,
          RecoveryProfile.androidStrongBox,
        ),
        RecoveryOutcome.cancelled,
      );
    },
  );

  test(
    'only exhausted create closure has the definitely-unsaved outcome',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'vault_backup_exhausted'),
      );
      for (final mode in [RecoveryMode.create, RecoveryMode.createDice]) {
        expect(
          await PlatformRecoveryService().launch(
            mode,
            RecoveryProfile.androidStrongBox,
          ),
          RecoveryOutcome.cancelledAfterBackupExhaustion,
        );
      }
      await expectLater(
        PlatformRecoveryService().launch(
          RecoveryMode.restore,
          RecoveryProfile.androidStrongBox,
        ),
        fails('recovery_unavailable'),
      );
    },
  );

  test('fault details never become a cancelled or completed result', () async {
    for (final code in [
      'vault_storage',
      'vault_not_empty',
      'private-provider-code',
    ]) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async =>
            throw PlatformException(code: code, message: 'private metadata'),
      );
      await expectLater(
        PlatformRecoveryService().launch(
          RecoveryMode.restore,
          RecoveryProfile.androidStrongBox,
        ),
        fails(code == 'private-provider-code' ? 'recovery_unavailable' : code),
      );
    }
  });

  test(
    'recovery preserves the stable interruption and capture reasons',
    () async {
      for (final code in const [
        'vault_recovery_interrupted',
        'vault_screen_capture_active',
        'vault_recovery_screenshot_exposure',
      ]) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: code),
        );
        await expectLater(
          PlatformRecoveryService().launch(
            RecoveryMode.restore,
            RecoveryProfile.iosKeychain,
          ),
          fails(code),
        );
      }
    },
  );
}
