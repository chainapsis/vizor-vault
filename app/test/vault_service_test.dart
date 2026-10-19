import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/custody_fault.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/vault_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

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
      VaultState.locked || VaultState.networkMismatch => true,
      _ => false,
    },
    if (const {VaultState.locked, VaultState.networkMismatch}.contains(state))
      'profile': 'ios-keychain-device-passcode',
    'inspectionCode': ?inspectionCode,
  };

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
      VaultInventory.fromNative(inventoryFor(VaultState.networkMismatch)).state,
      VaultState.networkMismatch,
    );
    final genericMismatch = VaultInventory.fromNative({
      'version': 1,
      'state': 'networkMismatch',
      'recoveryEligible': false,
    });
    expect(genericMismatch.profile, isNull);
    expect(genericMismatch.recoveryEligible, isFalse);
    final blockedIosMismatch = VaultInventory.fromNative({
      'version': 1,
      'state': 'networkMismatch',
      'inspectionCode': 'IOS-N04',
      'recoveryEligible': false,
    });
    expect(
      blockedIosMismatch.inspectionCode,
      VaultInspectionCode.iosForeignNetwork,
    );
    expect(blockedIosMismatch.profile, isNull);
    expect(blockedIosMismatch.recoveryEligible, isFalse);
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
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'vaultInventory');
      expect(call.arguments, isNull);
      return {'version': 1, 'state': 'empty', 'recoveryEligible': false};
    });
    expect((await PlatformVaultService().inventory()).state, VaultState.empty);
  });

  test(
    'deliberate inspection uses its separate argument-free channel method',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'vaultInspect');
        expect(call.arguments, isNull);
        return {
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-device-passcode',
          'recoveryEligible': true,
        };
      });
      expect((await PlatformVaultService().inspect()).state, VaultState.locked);
    },
  );

  test('inspection codes accept only fixed values bound to a failed state', () {
    for (final code in VaultInspectionCode.values) {
      final parsed = VaultInventory.fromNative(
        inventoryFor(code.state, inspectionCode: code.wireId),
      );
      expect(parsed.inspectionCode, code);
      expect(
        parsed.profile,
        code.state == VaultState.networkMismatch
            ? 'ios-keychain-device-passcode'
            : isNull,
      );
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
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          PlatformVaultService().inventory(),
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
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(
            code: code,
            message: 'private provider context',
          );
        });
        await expectLater(
          PlatformVaultService().inventory(),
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
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(
          code: 'provider-private-code',
          message: 'provider-private body',
          details: details,
        ),
      );
      try {
        await PlatformVaultService().inventory();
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
    messenger.setMockMethodCallHandler(channel, (call) async {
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
      await PlatformVaultService().inspect();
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
        messenger.setMockMethodCallHandler(channel, (call) async {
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
          await PlatformVaultService().inspect();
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
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'vault_network_mismatch');
    });
    await expectLater(
      PlatformVaultService().inspect(),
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
      'vault_authentication_required': 'APP-I10',
    }.entries) {
      expect(VaultInspectionCode.fromFailure(entry.key).wireId, entry.value);
    }
  });
}
