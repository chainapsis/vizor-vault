import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/data/wallet_selection_session.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Metadata implements SetupMetadataService {
  Future<VaultSetupMetadata?> Function()? read;
  @override
  Future<VaultSetupMetadata?> load() async {
    if (read == null) throw const NativeFailure('vault_storage');
    return read!();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  setUpAll(loadCaptureFonts);
  Future<void> openHowTo(WidgetTester tester) async {
    await tester.ensureVisible(find.text(ScreenCopy.details));
    await tester.tap(find.text(ScreenCopy.details));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(ScreenCopy.howToConnect));
    await tester.tap(find.text(ScreenCopy.howToConnect));
    await tester.pumpAndSettle();
  }

  var epoch = 10;
  Future<void> network(int value) async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async {
      return {'version': 1, 'network': value, 'epoch': ++epoch};
    });
    await verifyNativeSignerNetwork();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  }

  tearDown(() => network(1));

  for (final viewport in captureViewports) {
    for (final mode in ['mainnet', 'testnet', 'hidden']) {
      testWidgets(
        '$mode Connect uses only guidance that can match its QR ${viewport.name}',
        (tester) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          configureCaptureViewport(tester, viewport, safeArea: true);
          await network(mode == 'testnet' ? 2 : 1);
          final signer = VaultController(CustodyObservationNative());
          final account = RecordingAccountService();
          final metadata = _Metadata();
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            accountService: account,
            passphraseService: PassphraseFake(),
            setupMetadataService: metadata,
          );
          addTearDown(() async {
            app.dispose();
            signer.dispose();
            await account.privacy.close();
          });
          await app.refreshInventory();
          if (mode == 'hidden') await app.openPassphraseWallet();
          expect(app.hasPassphraseWallet, mode == 'hidden');
          expect(app.setupMetadataKnown, isFalse);
          final pending = Completer<VaultSetupMetadata?>();
          metadata.read = () => pending.future;
          app.openAccountReveal();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: AccountScreen(controller: app),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await openHowTo(tester);
          final hintAllowed = mode == 'mainnet';
          expect(
            find.text(ScreenCopy.connectCheckWalletStart),
            hintAllowed ? findsOneWidget : findsNothing,
            reason:
                'Pending metadata cannot imply a hint on Testnet or hidden QR.',
          );
          expect(
            find.text(ScreenCopy.unknownWalletStart),
            hintAllowed ? findsNothing : findsOneWidget,
          );
          await tester.ensureVisible(
            find.text(
              hintAllowed
                  ? ScreenCopy.connectCheckWalletStart
                  : ScreenCopy.unknownWalletStart,
            ),
          );
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'wallet-start-pending-howto-$mode',
            viewport: viewport,
            primaryControls: const ['Close'],
            evidence: {
              'renderingDartFile': 'app/lib/ui/account_screen.dart',
              'context': mode,
              'metadataRead': 'pending',
            },
          );
          pending.completeError(const NativeFailure('vault_storage'));
          await tester.pumpAndSettle();
          expect(app.setupMetadataKnown, isFalse);
          expect(
            find.text(ScreenCopy.connectCheckWalletStart),
            hintAllowed ? findsOneWidget : findsNothing,
          );
          if (mode == 'hidden') {
            await tester.tap(find.byTooltip('Close').last);
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('Close').last);
            await tester.pumpAndSettle();
            // A late base-context read must not leak its known month into the
            // hidden guide. This exercises metadata suppression separately
            // from the pending-read/unknown guidance above.
            app.setupMetadata = VaultSetupMetadata(
              origin: VaultSetupOrigin.restored,
              month: '2026-11',
              session: WalletSelectionSession.latest ?? '0100000000000000',
              network: PresentationNetwork.mainnet,
              startKind: VaultWalletStartKind.month,
              startValue: 202205,
              effectiveHeight: 1643200,
            );
            app.setupMetadataKnown = true;
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(viewport.brightness),
                home: AccountScreen(controller: app),
              ),
            );
            await tester.pumpAndSettle();
            await openHowTo(tester);
            expect(find.text(ScreenCopy.unknownWalletStart), findsOneWidget);
            expect(find.text(ScreenCopy.connectCheckWalletStart), findsNothing);
            expect(find.textContaining('November 2026'), findsNothing);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
