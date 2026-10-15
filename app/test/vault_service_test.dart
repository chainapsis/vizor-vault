import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

  test('inventory accepts only the defined storage states and profiles', () {
    for (final state in VaultState.values.where(
      (state) => state != VaultState.locked,
    )) {
      final parsed = VaultInventory.fromNative({
        'version': 1,
        'state': state.name,
      });
      expect(parsed.state, state);
      expect(parsed.profile, isNull);
    }
    for (final profile in [
      'android-strongbox',
      'android-tee',
      'ios-keychain-user-presence',
    ]) {
      final parsed = VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': profile,
      });
      expect(parsed.state, VaultState.locked);
      expect(parsed.profile, profile);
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
        {'version': 1, 'state': 'locked'},
        {'version': 1, 'state': 'locked', 'profile': 'software'},
        {'version': 1, 'state': 'empty', 'profile': null},
        {'version': 1, 'state': 'empty', 'seed': 'unexpected'},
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
      return {'version': 1, 'state': 'empty'};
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
          'profile': 'ios-keychain-user-presence',
        };
      });
      expect((await PlatformVaultService().inspect()).state, VaultState.locked);
    },
  );

  test('inspection codes accept only fixed values bound to a failed state', () {
    for (final code in VaultInspectionCode.values) {
      final parsed = VaultInventory.fromNative({
        'version': 1,
        'state': code.state.name,
        'inspectionCode': code.wireId,
      });
      expect(parsed.inspectionCode, code);
      expect(parsed.profile, isNull);
      for (final state in VaultState.values.where(
        (state) => state != code.state,
      )) {
        expect(
          () => VaultInventory.fromNative({
            'version': 1,
            'state': state.name,
            if (state == VaultState.locked)
              'profile': 'ios-keychain-user-presence',
            'inspectionCode': code.wireId,
          }),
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
        {'version': 1, 'state': 'unknown'},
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

  test('channel diagnostics map only fixed codes and never provider text', () {
    for (final entry in {
      'vault_busy': 'APP-I01',
      'vault_inactive': 'APP-I02',
      'vault_storage': 'APP-I03',
      'invalid_vault_inventory': 'APP-I04',
      'provider-private-context': 'APP-I05',
    }.entries) {
      expect(VaultInspectionCode.fromFailure(entry.key).wireId, entry.value);
    }
  });
}
