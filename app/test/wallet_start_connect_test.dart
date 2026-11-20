import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/data/wallet_selection_session.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Presentation implements QrPresentationService {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

class _Rig {
  _Rig(this.metadata, int? height) {
    expect(kSignerNetwork, 'mainnet');
    display = AccountDisplay.fromNative(
      jsonDecode(
        File('test/fixtures/wallet-start/${height ?? 'none'}.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>,
      lifetime: const UntimedQrLifetime(),
    );
    account.onReveal = () async => display;
    app = AppController(
      signer,
      passphraseService: passphrase,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: RecoveryProfile.androidStrongBox.wireId,
      ),
      accountService: account,
    );
  }
  final VaultSetupMetadata? metadata;
  late final AccountDisplay display;
  final signer = VaultController(CustodyObservationNative());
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
  final session = WalletSelectionSession.latest ?? '0100000000000000';
  WalletSelectionSession.observe(session);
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
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'wallet-start-consent-$kind',
          viewport: viewport,
          primaryControls: const ["I'm ready, show my QR code"],
        );
        await tester.ensureVisible(find.text(ScreenCopy.details));
        await tester.tap(find.text(ScreenCopy.details));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(ScreenCopy.howToConnect));
        await tester.tap(find.text(ScreenCopy.howToConnect));
        await tester.pumpAndSettle();
        expect(find.text(ScreenCopy.connectConfirmAccount), findsOneWidget);
        final last = height == null
            ? switch (metadata?.origin) {
                VaultSetupOrigin.created => ScreenCopy.createdWalletStart(
                  'November 2026',
                ),
                VaultSetupOrigin.restored => ScreenCopy.restoredWalletStart(
                  'November 2026',
                ),
                null => ScreenCopy.unknownWalletStart,
              }
            : ScreenCopy.connectCheckWalletStart;
        expect(
          tester.getTopLeft(find.text(ScreenCopy.connectConfirmAccount)).dy,
          lessThan(tester.getTopLeft(find.text(last)).dy),
        );
        expect(
          find.text(ScreenCopy.connectOtherPhone.toUpperCase()),
          findsNWidgets(2),
        );
        expect(
          find.text(ScreenCopy.connectThisPhone.toUpperCase()),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(boundary),
            matching: find.text(ScreenCopy.connectConfirmAccount),
          ),
          findsOneWidget,
          reason: 'The capture boundary must include the Navigator sheet, not only its underlay.',
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'wallet-start-howto-$kind',
          viewport: viewport,
          primaryControls: const ['Close'],
        );
        if (viewport.textScale > 1) {
          await tester.ensureVisible(
            find.text(ScreenCopy.walletStartEarlierFootnote),
          );
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'wallet-start-howto-end-$kind',
            viewport: viewport,
            primaryControls: const ['Close'],
          );
        }
        await tester.tap(find.byTooltip('Close').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Close').last);
        await tester.pumpAndSettle();
        rig.app.acknowledgeAccount(true);
        await rig.app.revealAccount();
        expect(
          rig.app.accountDisplay,
          isNotNull,
          reason: '${rig.app.stage} ${rig.app.accountMessage}',
        );
        expect(rig.app.accountDisplay!.walletStartHeight, height);
        await tester.pumpAndSettle();
        final month = switch (kind) {
          'created' => 'November 2026',
          'month' => 'May 2022',
          _ => null,
        };
        expect(
          find.byKey(const ValueKey('account-birthdate')),
          month == null ? findsNothing : findsOneWidget,
        );
        if (month != null) {
          expect(find.text(ScreenCopy.birthdateMonth(month)), findsOneWidget);
          expect(
            find.byKey(const ValueKey('account-wallet-start')),
            findsNothing,
          );
        } else {
          final summary = switch (kind) {
            'height' => ScreenCopy.walletStartHeightSummary(height!),
            'none' => ScreenCopy.restoredWalletStartSummary('November 2026'),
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
        }
        expect(find.text(ScreenCopy.accountQrAccessCaution), findsOneWidget);
        expect(find.textContaining('Shared as block'), findsNothing);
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
      WalletSelectionSession.observe('ffffffffffffffff');
      rig.app.acknowledgeAccount(true);
      await rig.app.revealAccount();
      expect(rig.app.accountStartMetadata, isNull);
      await tester.pumpWidget(
        MaterialApp(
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
        home: AccountScreen(
          controller: rig.app,
          presentationService: _Presentation(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(ScreenCopy.details));
    await tester.tap(find.text(ScreenCopy.details));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(ScreenCopy.howToConnect));
    await tester.tap(find.text(ScreenCopy.howToConnect));
    await tester.pumpAndSettle();
    expect(find.text(ScreenCopy.unknownWalletStart), findsOneWidget);
    expect(find.textContaining('November 2026'), findsNothing);
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();
    rig.app.acknowledgeAccount(true);
    await rig.app.revealAccount();
    expect(
      rig.app.accountDisplay,
      isNotNull,
      reason: '${rig.app.stage} ${rig.app.accountMessage}',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AccountScreen(
          controller: rig.app,
          presentationService: _Presentation(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-birthdate')), findsNothing);
    expect(find.text(ScreenCopy.unknownWalletStartSummary), findsOneWidget);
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
