import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/core/native/native_client.dart';

import 'support/credential_terminal_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final id = 'a' * 64;
  Object terminal(MethodCall call, String outcome, Object? value) => {
    'version': 1,
    'operation': (call.arguments as Map)['operation'],
    'next': 'done',
    'result': {
      'outcome': outcome,
      'selectionSession': outcome == 'completed' ? '0200000000000000' : null,
      'biometricEnrollmentRetired': false,
      'value': value,
    },
  };
  Map<String, Object> lockChoice(int revision) => {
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
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('only a failed setup may report revision zero before admission', () {
    final receipt = {
      'version': 1,
      'id': id,
      'generation': 1,
      'revision': 0,
      'phase': 'failed',
      'code': 'vault_storage',
    };
    expect(SetupFlowSnapshot.parse(receipt, id).code, 'vault_storage');
    expect(
      () => SetupFlowSnapshot.parse(
        {...receipt, 'phase': 'restoreInput'}..remove('code'),
        id,
      ),
      throwsA(isA<NativeFailure>()),
    );
  });
  test('a terminal rewind cannot relaunch a second passcode change', () async {
    final operations = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launchVaultPasscodeChange');
      final fields = call.arguments as Map;
      expect(fields['id'], id);
      operations.add(fields['operation'] as String);
      return operations.length == 1
          ? terminal(call, 'cancelled', {
              'version': 1,
              'id': id,
              'status': 'rewound',
            })
          : terminal(call, 'completed', {
              'version': 1,
              'id': id,
              'status': 'changed',
            });
    });
    await expectLater(
      PlatformVaultClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).changePasscode(id),
      throwsA(isA<NativeFailure>()),
    );
    expect(operations, hasLength(1));
    expect(
      operations.every((value) => RegExp(r'^[0-9a-f]{64}$').hasMatch(value)),
      isTrue,
    );
  });
  test('Setup confirm rewind preserves owner generation and choices with increasing revision', () async {
    final calls = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'continueSetupFlow');
      final fields = call.arguments as Map;
      calls.add(Map.from(fields));
      expect(fields['id'], id);
      expect(fields['generation'], 7);
      expect(fields['method'], 'password');
      expect(fields['useBiometrics'], true);
      return calls.length == 1
          ? terminal(call, 'cancelled', {
              'version': 1,
              'id': id,
              'generation': 7,
              'revision': 3,
              'status': 'rewound',
            })
          : terminal(call, 'cancelled', lockChoice(5));
    });
    final result =
        await PlatformRecoveryClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).continueFlow(
          SetupFlowSnapshot.parse(lockChoice(1), id),
          SetupCredentialMethod.password,
          true,
        );
    expect(result.phase, SetupFlowPhase.lockChoice);
    expect(result.revision, 5);
    expect(calls.map((fields) => fields['revision']), [1, 3]);
    expect(calls.map((fields) => fields['operation']).toSet(), hasLength(2));
  });
  test('wrong generation or non-increasing rewind revision never advances a parent', () async {
    for (final extra in [
      {'generation': 8, 'revision': 3},
      {'generation': 7, 'revision': 1},
    ]) {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return terminal(call, 'cancelled', {
          'version': 1,
          'id': id,
          ...extra,
          'status': 'rewound',
        });
      });
      await expectLater(
        PlatformRecoveryClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).continueFlow(
          SetupFlowSnapshot.parse(lockChoice(1), id),
          SetupCredentialMethod.pin,
          false,
        ),
        throwsA(isA<NativeFailure>()),
      );
      expect(calls, 1);
    }
  });
  test('explicit terminal cancellation with no purpose payload does not replay or reauthenticate', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      return terminal(call, 'cancelled', null);
    });
    final client = PlatformVaultClient(
      credentialOperations: const TerminalCredentialRunner(),
    );
    expect(await client.changePasscode(id), PasscodeChangeOutcome.cancelled);
    expect(
      await client.configureSigningSettings(VaultSigningPolicy.credential),
      VaultSigningConfigurationOutcome.cancelled,
    );
    await client.configureBiometrics();
    expect(calls, 3);
  });
}
