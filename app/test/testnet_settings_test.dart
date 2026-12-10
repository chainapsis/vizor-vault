import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/passphrase_wallet_badge.dart';
import 'package:vizor_vault/features/wallet/widgets/testnet_badge.dart';

import 'support/account_avatar_fakes.dart';
import 'support/account_name_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('com.keplr.vizor.vault/native');
  late int network, epoch;
  late List<MethodCall> calls;
  Future<Object?> Function(MethodCall)? reply;
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  setUp(() async {
    network = 1;
    epoch = signerNetworkState.epoch + 1;
    calls = [];
    reply = null;
    WalletSelectionController.observe('0100000000000000');
    mockCredentialMethods(binding.defaultBinaryMessenger, native, (call) async {
      calls.add(call);
      if (call.method == 'networkState') {
        return {'version': 1, 'network': network, 'epoch': epoch};
      }
      if (call.method == 'walletSelectionSession') {
        return {'version': 1, 'session': '0100000000000000'};
      }
      if (call.method == 'networkSwitch') {
        if (reply != null) return reply!(call);
        network = (call.arguments as Map)['target'] as int;
        return {'version': 1, 'network': network, 'epoch': ++epoch};
      }
      if (call.method.endsWith('SigningRead') ||
          call.method == 'oneTimeAddressVerificationRead') {
        return {'version': 1, 'enabled': false};
      }
      throw MissingPluginException(call.method);
    });
    await verifyNativeSignerNetwork();
  });
  tearDown(
    () => binding.defaultBinaryMessenger.setMockMethodCallHandler(native, null),
  );

  Future<AppController> makeApp({
    RequestCamera? camera,
    EditorStore? names,
  }) async {
    final signer = VaultController(CustodyObservationNative());
    late final MemoryVaultService selectedVault;
    final app = AppController(
      signer,
      credentialOperations: const TerminalCredentialRunner(),
      vaultService: selectedVault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      ),
      // The platform publishes passphrase and vault replies on one session stream.
      passphraseService: PassphraseFake(sessions: selectedVault.sessions),
      accountDisplayNameStore:
          names ??
          (EditorStore()
            ..stored = AccountDisplayName.fromLocalInput('Daily spending')),
      accountAvatarStore: MemoryAvatarStore()..stored = AccountAvatar.profile06,
      requestCameraService: camera,
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    return app;
  }

  Future<void> finish(WidgetTester tester, Future<void> operation) async {
    var done = false;
    unawaited(operation.then((_) => done = true));
    for (var frame = 0; frame < 150 && !done; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(done, isTrue);
    await tester.pumpAndSettle();
  }

  Future<void> mount(
    WidgetTester tester,
    AppController app,
    TargetPlatform platform,
  ) async {
    configureCaptureViewport(tester, (
      name: '375-light',
      size: const Size(375, 812),
      textScale: 1.0,
      brightness: Brightness.light,
    ), safeArea: true);
    app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        home: ListenableBuilder(
          listenable: app,
          builder: (_, _) => ProductShell(controller: app),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(vaultControl(VaultSemanticIds.settingsTestnet));
    await tester.pumpAndSettle();
  }

  SemanticsProperties state(WidgetTester tester) => tester
      .widget<Semantics>(vaultControl(VaultSemanticIds.settingsTestnet))
      .properties;

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'Mainnet return keeps Settings geometry during metadata reads $platform',
      (tester) async {
        final names = EditorStore()
          ..stored = AccountDisplayName.fromLocalInput('Daily spending');
        final app = await makeApp(names: names);
        await app.switchNetwork(true);
        await mount(tester, app, platform);
        final row = vaultControl(VaultSemanticIds.settingsTestnet);
        final original = tester.getRect(row);
        final profile = Completer<AccountDisplayName?>();
        names.onLoad = () => profile.future;
        await tester.tap(row);
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            tester.getRect(row),
            original,
            reason: 'Settings row moved on frame $frame',
          );
          expect(find.text('Daily spending'), findsOneWidget);
        }
        expect(app.accountNames.busy, isTrue);
        profile.complete(names.stored);
        await tester.pumpAndSettle();
        expect(tester.getRect(row), original);
        expect(state(tester).toggled, isFalse);
        expect(
          calls.where((call) => call.method == 'networkSwitch'),
          hasLength(2),
        );
      },
    );

    testWidgets(
      'Testnet is explicit and stays old until native activation $platform',
      (tester) async {
        final app = await makeApp();
        await mount(tester, app, platform);
        expect(state(tester).toggled, isFalse);
        expect(state(tester).enabled, isTrue);
        final pending = Completer<Object?>();
        reply = (_) => pending.future;
        await tester.tap(vaultControl(VaultSemanticIds.settingsTestnet));
        await tester.pump();
        expect(app.networkBusy, isTrue);
        expect(state(tester).toggled, isFalse);
        expect(state(tester).enabled, isFalse);
        expect(calls.where((c) => c.method == 'networkSwitch'), hasLength(1));
        network = 2;
        pending.complete({'version': 1, 'network': network, 'epoch': ++epoch});
        for (var frame = 0; frame < 100 && app.networkBusy; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(state(tester).toggled, isTrue);
        expect(state(tester).enabled, isTrue);
        expect(app.hasLockedVault, isTrue);
        expect(app.section, AppSection.settings);
      },
    );

    testWidgets(
      'a refused Testnet activation keeps Mainnet and shows retry copy $platform',
      (tester) async {
        final app = await makeApp();
        await mount(tester, app, platform);
        reply = (_) => throw PlatformException(code: 'vault_busy');
        await tester.tap(vaultControl(VaultSemanticIds.settingsTestnet));
        await tester.pumpAndSettle();
        expect(kSignerNetwork, 'mainnet');
        expect(state(tester).toggled, isFalse);
        expect(state(tester).enabled, isTrue);
        expect(
          find.text('The network could not be changed. Try again.'),
          findsOneWidget,
        );
        expect(app.hasLockedVault, isTrue);
      },
    );
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'hidden vault cannot switch and keeps its selected network $platform',
      (tester) async {
        final app = await makeApp();
        await finish(tester, app.switchNetwork(true));
        await finish(tester, app.openPassphraseWallet());
        await mount(tester, app, platform);
        expect(app.hasPassphraseWallet, isTrue);
        expect(state(tester).toggled, isTrue);
        expect(state(tester).enabled, isFalse);
        expect(state(tester).hint, contains('Close the hidden vault'));
        expect(find.textContaining('Restarts on Mainnet'), findsNothing);
        final row = vaultControl(VaultSemanticIds.settingsTestnet);
        expect(
          find.descendant(
            of: row,
            matching: find.byWidgetPredicate(
              (w) => w is Opacity && w.opacity == .4,
            ),
          ),
          findsOneWidget,
        );
        calls.clear();
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.text('Close the hidden vault first'), findsOneWidget);
        await finish(tester, app.switchNetwork(false));
        expect(kSignerNetwork, 'testnet');
        expect(app.hasPassphraseWallet, isTrue);
        expect(calls.where((c) => c.method == 'networkSwitch'), isEmpty);
      },
    );
  }

  testWidgets('request permission waiting prevents a network mutation', (
    tester,
  ) async {
    final permission = Completer<bool>();
    final camera = RequestCamera()..onPermission = () => permission.future;
    final app = await makeApp(camera: camera);
    final pending = app.openRequestReview();
    await tester.pump();
    expect(app.canSwitchNetwork, isFalse);
    calls.clear();
    await app.switchNetwork(true);
    expect(calls.where((c) => c.method == 'networkSwitch'), isEmpty);
    expect(kSignerNetwork, 'mainnet');
    permission.complete(false);
    await finish(tester, pending);
    await finish(tester, app.closeRequestReview());
  });

  testWidgets(
    'Testnet and hidden pills share the fixed Home row at 375 by 812',
    (tester) async {
      final app = await makeApp();
      await mount(tester, app, TargetPlatform.iOS);
      app.selectSection(AppSection.home);
      await tester.pumpAndSettle();
      final lock = find.byKey(const ValueKey('home-lock-artwork'));
      final before = tester.getRect(lock);
      await finish(tester, app.switchNetwork(true));
      expect(find.byType(TestnetBadge), findsOneWidget);
      expect(tester.getRect(lock), before);
      await finish(tester, app.openPassphraseWallet());
      final testnet = tester.getRect(find.byType(TestnetBadge));
      final hidden = tester.getRect(find.byType(PassphraseWalletBadge));
      expect(testnet.center.dy, closeTo(hidden.center.dy, 1));
      expect(testnet.overlaps(hidden), isFalse);
      expect(tester.getRect(lock), before);
      for (final scroll in tester.stateList<ScrollableState>(
        find.byType(Scrollable),
      )) {
        expect(scroll.position.maxScrollExtent, 0);
      }
      expect(find.text('Daily spending'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester, app.lockWallet());
      expect(
        kSignerNetwork,
        'testnet',
        reason: 'Same-process Lock does not reset the network.',
      );
    },
  );
}
