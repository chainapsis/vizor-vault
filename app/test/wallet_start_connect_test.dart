import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/current_account_display_fixture.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

class _Rig {
  _Rig(this.metadata, int? height) {
    expect(kSignerNetwork, 'mainnet');
    final receipt = currentAccountDisplayFixture(walletStartHeight: height);
    display = AccountDisplay.fromNative(
      receipt,
      lifetime: const UntimedQrLifetime(),
    );
    account.onReveal = () async => display;
    app = AppController(
      signer,
      passphraseService: passphrase,
      vaultService: vault,
      accountService: account,
    );
  }
  final VaultSetupMetadata? metadata;
  late final AccountDisplay display;
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: RecoveryProfile.androidStrongBox.wireId,
  );
  final account = RecordingAccountService();
  final passphrase = PassphraseFake();
  late final AppController app;
  Future<void> open() async {
    await app.refreshInventory();
    app.setupMetadata = metadata;
    app.setupMetadataKnown = true;
    app.openAccountReveal();
  }

  Future<void> close() async {
    await app.closeAccountReveal();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
  }
}

VaultSetupMetadata _metadata(String kind) {
  final session = WalletSelectionController.latest ?? '0100000000000000';
  WalletSelectionController.observe(session);
  return VaultSetupMetadata(
    origin: kind == 'created'
        ? VaultSetupOrigin.created
        : VaultSetupOrigin.restored,
    month: '2026-11',
    session: session,
    network: PresentationNetwork.mainnet,
    startKind: switch (kind) {
      'month' => VaultWalletStartKind.month,
      'height' => VaultWalletStartKind.height,
      _ => VaultWalletStartKind.none,
    },
    startValue: switch (kind) {
      'month' => 202205,
      'height' => 419200,
      _ => null,
    },
    effectiveHeight: switch (kind) {
      'created' => 3493200,
      'month' => 1643200,
      'height' => 419200,
      _ => null,
    },
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'networkState');
      return {'version': 1, 'network': 1, 'epoch': 3};
    });
    await verifyNativeSignerNetwork();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });
  for (final viewport in captureViewports) {
    for (final kind in ['created', 'month', 'height', 'none', 'unknown']) {
      testWidgets('wallet start Connect $kind ${viewport.name}', (
        tester,
      ) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        configureCaptureViewport(tester, viewport, safeArea: true);
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final session = WalletSelectionController.latest ?? '0100000000000000';
        final messenger = binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'walletSelectionSession':
              return {'version': 1, 'session': session};
            case 'selectedWalletSummary':
              expectSync(call.arguments, {'version': 2, 'session': session});
              return {'version': 2, 'number': 1, 'count': 1};
            default:
              throw MissingPluginException();
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final metadata = kind == 'unknown' ? null : _metadata(kind);
        final height = metadata?.effectiveHeight;
        final rig = _Rig(metadata, height);
        addTearDown(rig.close);
        await rig.open();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: ListenableBuilder(
                listenable: rig.app,
                builder: (_, _) => AccountScreen(
                  controller: rig.app,
                  presentationService: _Presentation(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(rig.account.reveals, isEmpty);
        expect(rig.app.accountDisplay, isNull);
        expect(find.text('Connect Vizor Wallet'), findsOneWidget);
        final authenticatedReads = rig.vault.authenticatedInspections;
        final show = find.text('Show account QR');
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'wallet-start-consent-$kind',
          viewport: viewport,
          primaryControls: const ['Show account QR'],
        );
        final showStep = find.text('Tap Show account QR below.');
        final startStep = find.text(
          'Scan the QR, then pick when the wallet started.',
        );
        expect(
          tester.getTopLeft(showStep).dy,
          lessThan(tester.getTopLeft(startStep).dy),
        );
        expect(find.text('Vizor Wallet · 2nd phone'), findsNWidgets(2));
        expect(find.text('Vizor Vault · This phone'), findsOneWidget);
        expect(
          find.descendant(of: find.byKey(boundary), matching: startStep),
          findsOneWidget,
        );
        expect(find.textContaining('May 2022'), findsNothing);
        expect(find.textContaining('November 2026'), findsNothing);
        await tester.ensureVisible(startStep);
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'wallet-start-howto-$kind',
          viewport: viewport,
          primaryControls: const ['Show account QR'],
        );
        expect(rig.account.reveals, isEmpty);
        expect(rig.app.accountDisplay, isNull);
        expect(show.hitTestable(), findsOneWidget);
        await tester.tap(show);
        await tester.pumpAndSettle();
        expect(rig.account.reveals, hasLength(1));
        expect(rig.vault.authenticatedInspections, authenticatedReads);
        expect(
          find.byKey(const ValueKey('account-share-metadata')),
          findsOneWidget,
        );
        expect(rig.app.homeWalletName, 'Vault 1');
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('account-share-metadata')),
            matching: find.text(rig.app.homeWalletName),
          ),
          findsOneWidget,
        );
        expect(
          rig.app.accountDisplay,
          isNotNull,
          reason: '${rig.app.stage} ${rig.app.accountMessage}',
        );
        expect(rig.app.accountDisplay!.walletStartHeight, height);
        await tester.pumpAndSettle();
        final month = switch (kind) {
          'created' => 'November 2026',
          _ => null,
        };
        expect(
          find.byKey(const ValueKey('account-birthdate')),
          month == null ? findsNothing : findsOneWidget,
        );
        if (month != null) {
          expect(find.text(month), findsOneWidget);
          expect(find.text('Start date to pick'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('account-wallet-start')),
            findsNothing,
          );
        } else {
          final summary = switch (kind) {
            'height' => ScreenCopy.walletStartHeightSummary(height!),
            'month' || 'none' => 'Pick when you first created this vault.',
            _ => ScreenCopy.unknownWalletStartSummary,
          };
          expect(
            find.byKey(const ValueKey('account-wallet-start')),
            findsOneWidget,
          );
          expect(find.text(summary), findsOneWidget);
          final startLine = tester.widget<Text>(find.text(summary));
          expect(startLine.style!.fontSize, 16);
          expect(startLine.style!.height, 22 / 16);
          if (kind == 'month' || kind == 'none') {
            expect(find.text('May 2022'), findsNothing);
            expect(find.text('November 2026'), findsNothing);
          }
        }
        expect(find.text(ScreenCopy.accountQrAccessCaution), findsOneWidget);
        if (kind == 'month') {
          expect(
            find.text(ScreenCopy.sharedWalletStartHeight(height!)),
            findsOneWidget,
          );
        } else {
          expect(find.textContaining('Shared as block'), findsNothing);
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'wallet-start-qr-$kind',
          viewport: viewport,
          primaryControls: const ['Done'],
        );
        if (month == null && viewport.textScale > 1) {
          await tester.ensureVisible(
            find.byKey(const ValueKey('account-wallet-start')),
          );
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'wallet-start-qr-line-$kind',
            viewport: viewport,
            primaryControls: const ['Done'],
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
  testWidgets(
    'a mismatched preview never labels the actual QR with the wrong month',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final metadata = _metadata('month');
      final rig = _Rig(metadata, 419200);
      addTearDown(rig.close);
      await rig.open();
      rig.app.acknowledgeAccount(true);
      await rig.app.revealAccount();
      expect(rig.app.accountStartMetadata, isNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AccountScreen(
            controller: rig.app,
            presentationService: _Presentation(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('account-birthdate')), findsNothing);
      expect(rig.app.accountDisplay!.walletStartHeight, 419200);
      expect(
        find.text(ScreenCopy.walletStartHeightSummary(419200)),
        findsOneWidget,
      );
      expect(find.textContaining('May 2022'), findsNothing);
      expect(find.textContaining('Shared as block'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'a retired preview session cannot supply the month for a new receipt',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final metadata = _metadata('month');
      final rig = _Rig(metadata, 1643200);
      addTearDown(rig.close);
      await rig.open();
      WalletSelectionController.observe('ffffffffffffffff');
      rig.app.acknowledgeAccount(true);
      await rig.app.revealAccount();
      expect(rig.app.accountStartMetadata, isNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AccountScreen(
            controller: rig.app,
            presentationService: _Presentation(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('account-birthdate')), findsNothing);
      expect(rig.app.accountDisplay!.walletStartHeight, 1643200);
      expect(
        find.text(ScreenCopy.walletStartHeightSummary(1643200)),
        findsOneWidget,
      );
      expect(find.textContaining('May 2022'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('hidden Connect never reuses a stale base month', (tester) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final rig = _Rig(_metadata('created'), null);
    rig.passphrase.selected = WalletContextKind.passphrase;
    addTearDown(rig.close);
    await rig.open();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AccountScreen(
          controller: rig.app,
          presentationService: _Presentation(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Scan the QR, then pick when the wallet started.'),
      findsOneWidget,
    );
    expect(find.textContaining('November 2026'), findsNothing);
    expect(rig.account.reveals, isEmpty);
    final show = find.text('Show account QR');
    await tester.ensureVisible(show);
    await tester.tap(show);
    await tester.pumpAndSettle();
    expect(rig.account.reveals, hasLength(1));
    expect(rig.app.accountStartMetadata, isNull);
    expect(
      rig.app.accountDisplay,
      isNotNull,
      reason: '${rig.app.stage} ${rig.app.accountMessage}',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AccountScreen(
          controller: rig.app,
          presentationService: _Presentation(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-birthdate')), findsNothing);
    expect(find.byKey(const ValueKey('account-wallet-start')), findsNothing);
    expect(find.text(ScreenCopy.pickWalletStartOnVizor), findsOneWidget);
    expect(find.textContaining('November 2026'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'a hidden context rejects a receipt that contains a base height',
    () async {
      final rig = _Rig(_metadata('created'), 3493200);
      rig.passphrase.selected = WalletContextKind.passphrase;
      addTearDown(rig.close);
      await rig.open();
      rig.app.acknowledgeAccount(true);
      await rig.app.revealAccount();
      expect(rig.app.accountDisplay, isNull);
      expect(rig.account.reveals, hasLength(1));
      expect(rig.display.isClosed, isTrue);
      expect(rig.app.accountMessage, AppMessage.accountRevealStorage);
    },
  );

  test('a cross-network preview cannot supply a month for the QR', () async {
    final value = _metadata('month');
    final wrongNetwork = VaultSetupMetadata(
      origin: value.origin,
      month: value.month,
      session: value.session,
      network: PresentationNetwork.testnet,
      startKind: value.startKind,
      startValue: value.startValue,
      effectiveHeight: value.effectiveHeight,
    );
    final rig = _Rig(wrongNetwork, 1643200);
    addTearDown(rig.close);
    await rig.open();
    rig.app.acknowledgeAccount(true);
    await rig.app.revealAccount();
    expect(rig.app.accountDisplay!.walletStartHeight, 1643200);
    expect(rig.app.accountStartMetadata, isNull);
  });
}
