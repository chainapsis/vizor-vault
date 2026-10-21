import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/signer_network.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  late int network, epoch;
  late List<MethodCall> calls;
  Future<Object?> Function(MethodCall)? switchReply;

  setUp(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    network = 1;
    epoch = signerNetworkState.epoch + 1;
    calls = [];
    switchReply = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'networkState') {
        return {'version': 1, 'network': network, 'epoch': epoch};
      }
      if (call.method == 'networkSwitch') {
        if (switchReply != null) return switchReply!(call);
        network = (call.arguments as Map)['target'] as int;
        return {'version': 1, 'network': network, 'epoch': ++epoch};
      }
      throw MissingPluginException();
    });
    await verifyNativeSignerNetwork();
    calls.clear();
  });
  tearDown(
    () =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
  );

  AppController controller(MemoryVaultService vault) {
    final signer = SealController(CustodyObservationNative());
    final result = AppController(
      signer,
      vaultService: vault,
      passphraseService: PassphraseFake(),
    );
    addTearDown(result.dispose);
    addTearDown(signer.dispose);
    return result;
  }

  test(
    'native state requires an exact supported network and positive epoch',
    () {
      for (final invalid in [
        null,
        1,
        {'version': 1, 'network': 0, 'epoch': 1},
        {'version': 1, 'network': 1, 'epoch': 0},
        {'version': 1, 'network': 1, 'epoch': 1.0},
        {'version': 1, 'network': 1, 'epoch': 1, 'extra': true},
      ]) {
        expect(
          () => RuntimeNetworkState.parse(invalid),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test(
    'empty target commits without creating a vault or showing loading',
    () async {
      final vault = MemoryVaultService();
      final app = controller(vault);
      await app.refreshInventory();
      app.selectSection(AppSection.settings);
      final pending = Completer<Object?>();
      switchReply = (_) => pending.future;
      final operation = app.switchNetwork(true);
      await Future<void>.delayed(Duration.zero);
      expect(app.networkBusy && app.busy, isTrue);
      expect(kSignerNetwork, 'mainnet');
      expect(app.stage, AppStage.welcome);
      expect(app.canSwitchNetwork, isFalse);
      pending.complete({'version': 1, 'network': 2, 'epoch': ++epoch});
      await operation;
      expect(app.stage, AppStage.welcome);
      expect(kSignerNetwork, 'testnet');
      expect(vault.authenticatedInspections, 0);
      expect(calls.single.method, 'networkSwitch');
      expect(calls.single.arguments, {'version': 1, 'target': 2});
    },
  );

  test('cancelled target preserves the original Home and inventory', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    final original = app.inventory;
    switchReply = (_) => throw PlatformException(code: 'vault_cancelled');
    await app.switchNetwork(true);
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(identical(app.inventory, original), isTrue);
    expect(app.hasLockedVault, isTrue);
    expect(kSignerNetwork, 'mainnet');
    expect(app.networkMessage, isNull);
  });

  test('target fault and busy never become a source storage fault', () async {
    final app = controller(
      MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      ),
    );
    await app.refreshInventory();
    for (final code in ['vault_busy', 'vault_custody_corrupt']) {
      switchReply = (_) => throw PlatformException(
        code: code,
        details: {
          'version': 1,
          'phase': 'protected-attributes',
          'reason': 'IOS-A03',
        },
      );
      await app.switchNetwork(true);
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(kSignerNetwork, 'mainnet');
      expect(app.networkMessage, isNotNull);
      if (code == 'vault_custody_corrupt') {
        expect(app.networkFailure?.diagnostic?.reason, 'IOS-A03');
        expect(app.custodyFault, isNull);
      }
    }
  });

  test('an unverifiable activation reply blocks the wallet until native state is checked', () async {
    final app = controller(
      MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      ),
    );
    await app.refreshInventory();
    switchReply = (_) async => {'version': 1, 'network': 2};
    await app.switchNetwork(true);
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasLockedVault, isFalse);
    expect(app.canViewRecoveryWords, isFalse);
  });

  test(
    'a real selected-target inventory failure is fail closed after commit',
    () async {
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      final app = controller(vault);
      await app.refreshInventory();
      vault.onInventory = () => throw const NativeFailure('vault_storage');
      await app.switchNetwork(true);
      expect(kSignerNetwork, 'testnet');
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);
    },
  );

  testWidgets('Welcome Settings can switch networks before creating a wallet', (
    tester,
  ) async {
    await tester.pumpWidget(
      SealApp(
        controller: SealController(CustodyObservationNative()),
        vaultService: MemoryVaultService(),
        passphraseService: PassphraseFake(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('welcome-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('testnet-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('testnet-switch')));
    await tester.pumpAndSettle();
    expect(kSignerNetwork, 'testnet');
    expect(find.text('Storage could not be checked'), findsNothing);
    expect(find.text('Privacy\nby default'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
