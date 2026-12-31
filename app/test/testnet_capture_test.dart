// Host-only public identity evidence; no device, custody or credential entry.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/account_name_fakes.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/passphrase_fakes.dart';
import 'support/wallet_display_lookup_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
    await loadMaterialSymbolsTestFont();
  });
  testWidgets('capture public Testnet Home and Experimental settings', (
    tester,
  ) async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    var epoch = signerNetworkState.epoch + 1;
    var network = 1;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    final hidden = PassphraseFake(sessions: vault.sessions);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'networkState') {
            return {'version': 1, 'network': network, 'epoch': epoch};
          }
          if (call.method == 'walletSelectionSession') {
            return {'version': 1, 'session': '0100000000000000'};
          }
          if (call.method == 'networkSwitch') {
            network = (call.arguments as Map)['target'] as int;
            return terminalCredentialReply(call, {
              'version': 1,
              'network': network,
              'epoch': ++epoch,
            });
          }
          if (call.method == 'selectedWalletDisplayIdentity') {
            return hidden.selected == WalletContextKind.base
                ? const DisplayProjectionFixture(
                    name: 'Daily spending',
                    shortId: 'E628 55DC',
                    avatar: 6,
                  ).wire
                : const DisplayProjectionFixture.hidden().wire;
          }
          if (call.method == 'appVersion') {
            return {
              'version': 1,
              'name': '0.0.3',
              'build': 'public-host',
              'supportedNetworkUpgrade': 'public fixture',
            };
          }
          if (call.method == 'autoLockRead') {
            return {'version': 1, 'delaySeconds': 0};
          }
          if (call.method == 'oneTimeAddressVerificationRead') {
            return {'version': 1, 'enabled': false};
          }
          throw MissingPluginException(call.method);
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    WalletSelectionController.observe('0100000000000000');
    await verifyNativeSignerNetwork();
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      credentialOperations: const TerminalCredentialRunner(),
      vaultService: vault,
      passphraseService: hidden,
      accountDisplayNameStore: EditorStore()
        ..stored = AccountDisplayName.fromLocalInput('Daily spending'),
      accountAvatarStore: MemoryAvatarStore()..stored = AccountAvatar.profile06,
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    const viewport = (
      name: '375-light',
      size: Size(375, 812),
      textScale: 1.0,
      brightness: Brightness.light,
    );
    configureCaptureViewport(tester, viewport, safeArea: true);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: app,
              builder: (_, _) => ProductShell(controller: app),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> capture(String scenario) => captureDesignSurface(
      tester,
      boundaryKey: boundary,
      scenario: scenario,
      viewport: viewport,
      primaryControls: const [],
      evidence: const {
        'surface':
            'Flutter host rendering; native/GPU behavior not established',
        'identity': 'Public synthetic name and bundled profile picture',
        'lightModeOnly': true,
      },
    );
    Future<void> finish(Future<void> operation) async {
      var done = false;
      unawaited(operation.then((_) => done = true));
      for (var frame = 0; frame < 150 && !done; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(done, isTrue);
      await tester.pumpAndSettle();
    }

    Future<void> experimental(String scenario) async {
      app.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        tester.element(find.text('Experimental')),
        alignment: .1,
      );
      await tester.pumpAndSettle();
      await capture(scenario);
    }

    await experimental('experimental-mainnet');
    await finish(app.switchNetwork(true));
    expect(kSignerNetwork, 'testnet');
    await experimental('experimental-testnet');
    app.selectSection(AppSection.home);
    await tester.pumpAndSettle();
    await capture('home-testnet');
    await finish(app.openPassphraseWallet());
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
    await capture('home-testnet-hidden');
    await experimental('experimental-hidden');
  }, skip: const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isEmpty);
}
