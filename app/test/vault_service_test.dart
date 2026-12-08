import 'support/credential_terminal_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  Matcher fails(String code) => throwsA(
    isA<NativeFailure>().having((failure) => failure.code, 'code', code),
  );

  Map<String, dynamic> inventoryFor(
    VaultState state, {
    String? inspectionCode,
  }) => {
    'version': 1,
    'state': state.name,
    'recoveryEligible': switch (state) {
      VaultState.locked => true,
      _ => false,
    },
    if (state == VaultState.locked) 'profile': 'ios-keychain-device-passcode',
    'inspectionCode': ?inspectionCode,
  };

  test(
    'capacity query accepts only a confirmed boolean and no request data',
    () async {
      Object? reply = false;
      mockCredentialMethods(messenger, channel, (call) async {
        expect(call.method, 'vaultCapacityReached');
        expect(call.arguments, isNull);
        return reply;
      });
      final service = PlatformVaultClient(
        credentialOperations: const TerminalCredentialRunner(),
      );
      expect(await service.capacityReached(), isFalse);
      reply = true;
      expect(await service.capacityReached(), isTrue);
      for (final invalid in [
        null,
        0,
        1,
        'false',
        <String, Object>{'full': false},
      ]) {
        reply = invalid;
        await expectLater(
          service.capacityReached(),
          fails('vault_inventory_unavailable'),
        );
      }
      mockCredentialMethods(messenger, channel, (call) async {
        throw PlatformException(code: 'vault_inactive');
      });
      await expectLater(
        service.capacityReached(),
        throwsA(isA<NativeFailure>()),
      );
    },
  );

  test(
    'addition transfer admits only exact locked or full acknowledgements',
    () async {
      for (final entry in {
        'locked': WalletAdditionResult.locked,
        'full': WalletAdditionResult.full,
      }.entries) {
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'beginWalletAddition');
          expect(call.arguments, {'version': 1});
          return {'version': 1, 'status': entry.key};
        });
        expect(
          await PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).beginWalletAddition(),
          entry.value,
        );
      }
      for (final invalid in [
        null,
        {'version': 1.0, 'status': 'locked'},
        {'version': 2, 'status': 'locked'},
        {'version': 1, 'status': 'pending'},
        {'version': 1, 'status': 'locked', 'permit': 1},
      ]) {
        mockCredentialMethods(messenger, channel, (_) async => invalid);
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).beginWalletAddition(),
          fails('wallet_lock_unconfirmed'),
        );
      }
    },
  );

  test(
    'addition reuses the public paint hint without changing authority',
    () async {
      mockCredentialMethods(messenger, channel, (call) async {
        expect(call.method, 'beginWalletAddition');
        expect(call.arguments, {'version': 1, 'publicFramePainted': true});
        return {'version': 1, 'status': 'locked'};
      });
      expect(
        await PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).beginWalletAddition(publicFramePainted: true),
        WalletAdditionResult.locked,
      );
    },
  );

  test('inventory accepts only the defined storage states and profiles', () {
    for (final state in const {
      VaultState.empty,
      VaultState.missing,
      VaultState.inconsistent,
      VaultState.corrupt,
      VaultState.unavailable,
    }) {
      final parsed = VaultInventory.fromNative({
        'version': 1,
        'state': state.name,
        'recoveryEligible': false,
      });
      expect(parsed.state, state);
      expect(parsed.profile, isNull);
      expect(parsed.recoveryEligible, isFalse);
    }
    for (final profile in [
      'android-strongbox',
      'android-tee',
      'ios-keychain-device-passcode',
    ]) {
      final parsed = VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': profile,
        'recoveryEligible': true,
      });
      expect(parsed.state, VaultState.locked);
      expect(parsed.profile, profile);
      expect(parsed.recoveryEligible, isTrue);
    }
    expect(
      () => VaultInventory.fromNative({
        'version': 1,
        'state': 'networkMismatch',
        'recoveryEligible': true,
        'profile': 'ios-keychain-device-passcode',
      }),
      throwsA(isA<NativeFailure>()),
    );
    for (final value in [
      {'version': 1, 'state': 'networkMismatch', 'recoveryEligible': false},
      {
        'version': 1,
        'state': 'networkMismatch',
        'inspectionCode': 'IOS-N04',
        'recoveryEligible': false,
      },
    ]) {
      expect(
        () => VaultInventory.fromNative(value),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test(
    'malformed or expanded inventory cannot be treated as empty or ready',
    () {
      for (final source in <Map<String, dynamic>>[
        {},
        {'version': 2, 'state': 'empty'},
        {'version': true, 'state': 'empty'},
        {'version': 1.0, 'state': 'empty'},
        {'version': 1, 'state': 'ready'},
        {'version': 1, 'state': 'empty'},
        {'version': 1, 'state': 'empty', 'recoveryEligible': 'false'},
        {'version': 1, 'state': 'locked', 'recoveryEligible': true},
        {
          'version': 1,
          'state': 'locked',
          'profile': 'software',
          'recoveryEligible': true,
        },
        {
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-user-presence',
          'recoveryEligible': true,
        },
        {
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-device-passcode',
          'recoveryEligible': false,
        },
        {
          'version': 1,
          'state': 'empty',
          'profile': null,
          'recoveryEligible': false,
        },
        {'version': 1, 'state': 'empty', 'recoveryEligible': true},
        {'version': 1, 'state': 'networkMismatch', 'recoveryEligible': true},
        {
          'version': 1,
          'state': 'empty',
          'recoveryEligible': false,
          'seed': 'unexpected',
        },
      ]) {
        expect(
          () => VaultInventory.fromNative(source),
          fails('invalid_vault_inventory'),
        );
      }
    },
  );

  test('platform inventory sends no data or key-access command', () async {
    mockCredentialMethods(messenger, channel, (call) async {
      expect(call.method, 'vaultInventory');
      expect(call.arguments, isNull);
      return {'version': 1, 'state': 'empty', 'recoveryEligible': false};
    });
    expect(
      (await PlatformVaultClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).inventory()).state,
      VaultState.empty,
    );
  });

  test('deliberate entry uses its strict version-two channel method', () async {
    mockCredentialMethods(messenger, channel, (call) async {
      expect(call.method, 'vaultInspect');
      expect(call.arguments, {'version': 2});
      return {
        'version': 2,
        'status': 'opened',
        'inventory': {
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-device-passcode',
          'recoveryEligible': true,
        },
      };
    });
    expect(
      ((await PlatformVaultClient(
                credentialOperations: const TerminalCredentialRunner(),
              ).inspect())
              as VaultEntryOpened)
          .inventory
          .state,
      VaultState.locked,
    );
  });

  test(
    'entry variants admit only exact current, non-secret envelopes',
    () async {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => {'version': 2, 'status': 'cancelled'},
      );
      expect(
        await PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).inspect(),
        isA<VaultEntryCancelled>(),
      );
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => {
          'version': 2,
          'status': 'observed',
          'inventory': inventoryFor(VaultState.unavailable),
        },
      );
      expect(
        await PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).inspect(),
        isA<VaultEntryObserved>(),
      );
      for (final value in <Object?>[
        null,
        inventoryFor(VaultState.locked),
        {'version': 1, 'status': 'cancelled'},
        {'version': 2.0, 'status': 'cancelled'},
        {'version': 2, 'status': 'setup'},
        {'version': 2, 'status': 'setup', 'slots': 2},
        {
          'version': 2,
          'status': 'cancelled',
          'inventory': inventoryFor(VaultState.locked),
        },
        {
          'version': 2,
          'status': 'opened',
          'inventory': inventoryFor(VaultState.empty),
        },
        {
          'version': 2,
          'status': 'observed',
          'inventory': inventoryFor(VaultState.locked),
        },
        {
          'version': 2,
          'status': 'opened',
          'inventory': inventoryFor(VaultState.locked),
          'root': [],
        },
        {
          'version': 2,
          'status': 'ready',
          'inventory': inventoryFor(VaultState.locked),
        },
      ]) {
        mockCredentialMethods(messenger, channel, (_) async => value);
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).inspect(),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test('pure Lock requires an exact ACK and never treats a lost reply as storage corruption', () async {
    mockCredentialMethods(messenger, channel, (call) async {
      expect(call.method, 'lockVaultWallet');
      expect(call.arguments, {'version': 1});
      return {'version': 1, 'status': 'locked'};
    });
    await PlatformVaultClient(
      credentialOperations: const TerminalCredentialRunner(),
    ).lockWallet();
    for (final reply in [
      null,
      {'version': 1, 'status': 'pending'},
      {'version': 1, 'status': 'locked', 'extra': true},
    ]) {
      mockCredentialMethods(messenger, channel, (_) async => reply);
      await expectLater(
        PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).lockWallet(),
        fails('wallet_lock_unconfirmed'),
      );
    }
  });

  test(
    'painted foreground Lock adds only its public boolean to the same command',
    () async {
      mockCredentialMethods(messenger, channel, (call) async {
        expect(call.method, 'lockVaultWallet');
        expect(call.arguments, {'version': 1, 'publicFramePainted': true});
        return {'version': 1, 'status': 'locked'};
      });
      await PlatformVaultClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).lockWallet(publicFramePainted: true);
    },
  );

  test('unlock settings exposes only current credential metadata', () async {
    final reply = {
      'version': 1,
      'method': 'password',
      'biometricName': 'Touch ID',
      'biometricEnabled': true,
      'biometricAvailable': false,
    };
    mockCredentialMethods(messenger, channel, (call) async {
      expect(call.method, 'readVaultUnlockSettings');
      expect(call.arguments, isNull);
      return reply;
    });
    final settings = await PlatformVaultClient(
      credentialOperations: const TerminalCredentialRunner(),
    ).readUnlockSettings();
    expect(settings.credentialLabel, 'Password');
    expect(settings.biometricName, 'Touch ID');
    expect(settings.biometricEnabled, isTrue);
    expect(settings.biometricAvailable, isFalse);

    for (final invalid in [
      {...reply, 'walletId': 'private'},
      {...reply, 'version': 1.0},
      {...reply, 'method': 'device'},
      {...reply, 'biometricName': 'Unknown'},
      {...reply, 'biometricEnabled': 1},
    ]) {
      mockCredentialMethods(messenger, channel, (_) async => invalid);
      await expectLater(
        PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).readUnlockSettings(),
        fails('invalid_vault_unlock_settings'),
      );
    }
  });

  test(
    'biometric configuration sends its version and requires a terminal result',
    () async {
      for (final status in ['configured', 'cancelled']) {
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'configureVaultBiometrics');
          expect(call.arguments, {'version': 1});
          return {'version': 1, 'status': status};
        });
        await PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).configureBiometrics();
      }
      for (final result in [
        null,
        {'version': 1, 'status': 'pending'},
        {'version': 1, 'status': 'configured', 'unexpected': true},
      ]) {
        mockCredentialMethods(messenger, channel, (_) async => result);
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).configureBiometrics(),
          fails('invalid_biometric_configuration_result'),
        );
      }
    },
  );

  test('inspection codes accept only fixed values bound to a failed state', () {
    for (final code in VaultInspectionCode.values) {
      final parsed = VaultInventory.fromNative(
        inventoryFor(code.state, inspectionCode: code.wireId),
      );
      expect(parsed.inspectionCode, code);
      expect(parsed.profile, isNull);
      for (final state in VaultState.values.where(
        (state) => state != code.state,
      )) {
        expect(
          () => VaultInventory.fromNative(
            inventoryFor(state, inspectionCode: code.wireId),
          ),
          fails('invalid_vault_inventory'),
        );
      }
    }
    for (final value in <Object?>[
      null,
      'IOS-A99',
      'private provider detail',
      4,
      {},
      [],
    ]) {
      expect(
        () => VaultInventory.fromNative({
          'version': 1,
          'state': 'inconsistent',
          'recoveryEligible': false,
          'inspectionCode': value,
        }),
        fails('invalid_vault_inventory'),
      );
    }
  });

  test(
    'platform inventory fails closed on a missing or malformed response',
    () async {
      for (final reply in [
        null,
        {'version': 1, 'state': 'unknown', 'recoveryEligible': false},
      ]) {
        mockCredentialMethods(messenger, channel, (_) async => reply);
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).inventory(),
          fails('invalid_vault_inventory'),
        );
      }
    },
  );

  test(
    'provider failures expose stable codes without private messages',
    () async {
      for (final code in [
        'vault_busy',
        'vault_inactive',
        'vault_storage',
        'invalid_vault_inventory',
        'provider-private-code',
      ]) {
        mockCredentialMethods(messenger, channel, (_) async {
          throw PlatformException(
            code: code,
            message: 'private provider context',
          );
        });
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).inventory(),
          fails(
            code == 'provider-private-code'
                ? 'vault_inventory_unavailable'
                : code,
          ),
        );
      }
    },
  );

  test('platform inventory retains only strict fixed diagnostics', () async {
    for (final details in <Object?>[
      {'version': 1, 'phase': 'inventory', 'reason': 'viewing-absent'},
      {
        'version': 1,
        'phase': 'inventory',
        'reason': 'viewing-absent',
        'body': 'provider-private body',
      },
    ]) {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw PlatformException(
          code: 'provider-private-code',
          message: 'provider-private body',
          details: details,
        ),
      );
      try {
        await PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).inventory();
        fail('inventory should fail');
      } on NativeFailure catch (failure) {
        expect(failure.code, 'vault_inventory_unavailable');
        if (details is Map && details.length == 3) {
          expect(failure.diagnostic?.phase, 'inventory');
          expect(failure.diagnostic?.reason, 'viewing-absent');
        } else {
          expect(failure.diagnostic, isNull);
        }
      }
    }
  });

  test('platform inspection retains a fixed protected read reason', () async {
    mockCredentialMethods(messenger, channel, (call) async {
      expect(call.method, 'vaultInspect');
      throw PlatformException(
        code: 'vault_storage',
        message: 'provider-private body',
        details: const {
          'version': 1,
          'phase': 'protected-read',
          'reason': 'missing-entitlement',
        },
      );
    });

    try {
      await PlatformVaultClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).inspect();
      fail('inspection should fail');
    } on NativeFailure catch (failure) {
      expect(failure.code, 'vault_storage');
      expect(failure.diagnostic?.phase, 'protected-read');
      expect(failure.diagnostic?.reason, 'missing-entitlement');
    }
  });

  test(
    'platform inspection preserves typed custody failures and diagnostics',
    () async {
      for (final entry in {
        'vault_custody_missing': CustodyFaultKind.missing,
        'vault_custody_corrupt': CustodyFaultKind.corrupt,
      }.entries) {
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'vaultInspect');
          throw PlatformException(
            code: entry.key,
            message: 'provider-private body',
            details: {
              'version': 1,
              'phase': 'protected-attributes',
              'reason': entry.value == CustodyFaultKind.missing
                  ? 'missing'
                  : 'corrupt',
            },
          );
        });
        try {
          await PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).inspect();
          fail('inspection should fail');
        } on CustodyFault catch (failure) {
          expect(failure.kind, entry.value);
          expect(failure.diagnostic?.phase, 'protected-attributes');
          expect(
            failure.diagnostic?.reason,
            entry.value == CustodyFaultKind.missing ? 'missing' : 'corrupt',
          );
        }
      }
    },
  );

  test('platform inspection retains the fixed network mismatch code', () async {
    mockCredentialMethods(messenger, channel, (_) async {
      throw PlatformException(code: 'vault_network_mismatch');
    });
    await expectLater(
      PlatformVaultClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).inspect(),
      fails('vault_network_mismatch'),
    );
  });

  test('channel diagnostics map only fixed codes and never provider text', () {
    for (final entry in {
      'vault_busy': 'APP-I01',
      'vault_inactive': 'APP-I02',
      'vault_storage': 'APP-I03',
      'invalid_vault_inventory': 'APP-I04',
      'provider-private-context': 'APP-I05',
      'vault_authentication_required': 'APP-I05',
    }.entries) {
      expect(VaultInspectionCode.fromFailure(entry.key).wireId, entry.value);
    }
  });
  test(
    'setup interruption metadata admits only the fixed empty-wallet code',
    () {
      final empty = inventoryFor(VaultState.empty);
      expect(VaultInventory.fromNative(empty).setupInterrupted, isFalse);
      expect(
        VaultInventory.fromNative({
          ...empty,
          'setupInterruption': 'vault_recovery_interrupted',
        }).setupInterrupted,
        isTrue,
      );
      for (final code in [null, true, 1, 'vault_native']) {
        expect(
          () =>
              VaultInventory.fromNative({...empty, 'setupInterruption': code}),
          fails('invalid_vault_inventory'),
        );
      }
      for (final state in VaultState.values.where(
        (state) => state != VaultState.empty,
      )) {
        expect(
          () => VaultInventory.fromNative({
            ...inventoryFor(state),
            'setupInterruption': 'vault_recovery_interrupted',
          }),
          fails('invalid_vault_inventory'),
        );
      }
    },
  );

  test(
    'rendered setup interruption acknowledgement uses the exact bounded map',
    () async {
      for (final status in ['acknowledged', 'absent']) {
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'acknowledgeSetupInterruption');
          expect(call.arguments, {
            'version': 1,
            'code': 'vault_recovery_interrupted',
          });
          return {'version': 1, 'status': status};
        });
        await PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).acknowledgeSetupInterruption();
      }
      for (final response in [
        null,
        {'version': 1.0, 'status': 'acknowledged'},
        {'version': 2, 'status': 'acknowledged'},
        {'version': 1, 'status': 'unknown'},
        {'version': 1, 'status': 'acknowledged', 'extra': true},
      ]) {
        mockCredentialMethods(messenger, channel, (_) async => response);
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).acknowledgeSetupInterruption(),
          fails('invalid_setup_interruption_ack'),
        );
      }
    },
  );
}
