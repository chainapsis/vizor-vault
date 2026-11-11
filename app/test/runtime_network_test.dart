import 'package:vault/data/wallet_selection_session.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_icon.dart';
import 'package:vault/ui/copy/vault_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';
import 'package:vault/ui/welcome_screen.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/uiux_round1_capture.dart' show precacheVisibleImages;

void main() {
  WalletSelectionSession.observe('0100000000000000');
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
      if (call.method == 'walletSelectionSession') {
        return {'version': 1, 'session': '0100000000000000'};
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

  AppController controller(
    MemoryVaultService vault, {
    RetirementService? retirement,
  }) {
    final signer = VaultController(CustodyObservationNative());
    final result = AppController(
      signer,
      vaultService: vault,
      retirementService: retirement,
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

  test('empty wallet cannot switch networks or begin a second setup', () async {
    final vault = MemoryVaultService();
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    expect(app.canSwitchNetwork, isFalse);
    await app.switchNetwork(true);
    expect(app.stage, AppStage.welcome);
    expect(kSignerNetwork, 'mainnet');
    expect(vault.authenticatedInspections, 0);
    expect(calls, isEmpty);
  });

  test('successful target preserves Settings', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    await app.switchNetwork(true);
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.hasLockedVault, isTrue);
    expect(kSignerNetwork, 'testnet');
    await app.switchNetwork(false);
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.hasLockedVault, isTrue);
    expect(kSignerNetwork, 'mainnet');
  });

  test('cancelled target preserves Settings and inventory', () async {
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
    expect(AppCopy.optional(app.networkMessage), isNull);
  });

  test(
    'busy preserves selection but a shared custody fault blocks the wallet',
    () async {
      final app = controller(
        MemoryVaultService(
          state: VaultState.locked,
          profile: 'ios-keychain-device-passcode',
        ),
      );
      await app.refreshInventory();
      app.selectSection(AppSection.settings);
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
        expect(kSignerNetwork, 'mainnet');
        if (code == 'vault_custody_corrupt') {
          expect(app.stage, AppStage.storageBlocked);
          expect(app.hasLockedVault, isFalse);
          expect(app.custodyFault?.diagnostic?.reason, 'IOS-A03');
        } else {
          expect(app.stage, AppStage.shell);
          expect(app.section, AppSection.settings);
          expect(app.hasLockedVault, isTrue);
          expect(AppCopy.optional(app.networkMessage), isNotNull);
        }
      }
    },
  );

  test('a non-blocking failure preserves Settings', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    switchReply = (_) => throw PlatformException(code: 'vault_unavailable');
    await app.switchNetwork(true);
    expect(kSignerNetwork, 'mainnet');
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.hasLockedVault, isTrue);
    expect(app.networkFailure, isNotNull);
    expect(AppCopy.optional(app.networkMessage), isNotNull);
  });

  for (final (code, message) in [
    ('vault_authentication_failed', AppMessage.authenticationFailed),
    ('vault_authentication_locked', AppMessage.authenticationLocked),
    ('vault_authentication_timeout', AppMessage.authenticationTimeout),
    ('vault_authentication_unavailable', AppMessage.authenticationUnavailable),
  ]) {
    test('$code preserves Settings with its exact retry reason', () async {
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      final app = controller(vault);
      await app.refreshInventory();
      app.selectSection(AppSection.settings);
      final original = app.inventory;
      switchReply = (_) => throw PlatformException(code: code);

      await app.switchNetwork(true);

      expect(kSignerNetwork, 'mainnet');
      expect(app.stage, AppStage.shell);
      expect(app.section, AppSection.settings);
      expect(identical(app.inventory, original), isTrue);
      expect(app.hasLockedVault, isTrue);
      expect(app.networkMessage, message);
      expect(app.custodyFault, isNull);
    });
  }

  test('an empty target still leaves the shell for Welcome', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    switchReply = (_) async {
      network = 2;
      vault.state = VaultState.empty;
      vault.profile = null;
      vault.recoveryEligible = false;
      return {'version': 1, 'network': network, 'epoch': ++epoch};
    };
    await app.switchNetwork(true);
    expect(kSignerNetwork, 'testnet');
    expect(app.stage, AppStage.welcome);
    expect(app.hasLockedVault, isFalse);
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

  test(
    'confirmed selected-slot removal hides every wallet until restart',
    () async {
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      final retirement = RecordingRetirementService();
      final app = controller(vault, retirement: retirement);
      await app.refreshInventory();
      await app.switchNetwork(true);
      expect(kSignerNetwork, 'testnet');
      retirement.onLaunch = (_) async {
        vault.state = VaultState.empty;
        vault.profile = null;
        vault.recoveryEligible = false;
        network = 1;
        epoch++;
        return RetirementStatus.removed;
      };
      app.openRetirement();
      await app.launchRetirement();
      expect(app.stage, AppStage.walletRemoved);
      expect(kSignerNetwork, 'testnet');
      expect(app.canSwitchNetwork, isFalse);
      expect(calls.where((call) => call.method == 'networkState'), isEmpty);
    },
  );

  test(
    'cancelled removal preserves Testnet and never reads a reset selection',
    () async {
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      final retirement = RecordingRetirementService();
      final app = controller(vault, retirement: retirement);
      await app.refreshInventory();
      await app.switchNetwork(true);
      app.openRetirement();
      await app.launchRetirement();
      expect(kSignerNetwork, 'testnet');
      expect(calls.where((call) => call.method == 'networkState'), isEmpty);
    },
  );

  testWidgets('successful Settings switch stays on Settings', (tester) async {
    final signer = VaultController(CustodyObservationNative());
    addTearDown(signer.dispose);
    await tester.pumpWidget(
      VaultApp(
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
      ),
    );
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(
      vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(
      vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
    );
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    final networkRow = find.byKey(const ValueKey('network-row'));
    await tester.scrollUntilVisible(networkRow, 200);
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    expect(tester.widget<VaultListRow>(networkRow).value, 'Mainnet');
    await tester.tap(networkRow);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('network-mainnet-option')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('network-testnet-option')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('network-mainnet-option')),
        matching: find.byWidgetPredicate(
          (widget) => widget is VaultIcon && widget.glyph == VaultGlyph.check,
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('network-mainnet-option')));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'networkSwitch'), isEmpty);
    expect(find.byKey(const ValueKey('network-mainnet-option')), findsNothing);
    await tester.tap(networkRow);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('network-testnet-option')));
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    expect(kSignerNetwork, 'testnet');
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    expect(tester.widget<VaultListRow>(networkRow).value, 'Testnet');
    await tester.tap(networkRow);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('network-mainnet-option')));
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    expect(kSignerNetwork, 'mainnet');
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    expect(tester.widget<VaultListRow>(networkRow).value, 'Mainnet');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('empty Welcome has no Settings route', (tester) async {
    final app = controller(MemoryVaultService());
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    await tester.pumpWidget(MaterialApp(home: ProductShell(controller: app)));
    await tester.pumpAndSettle();
    expect(app.stage, AppStage.welcome);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.settingsEntry),
      findsNothing,
    );
    expect(find.text('Create wallet'), findsOneWidget);
    expect(find.text('Restore wallet'), findsOneWidget);
  });
}
