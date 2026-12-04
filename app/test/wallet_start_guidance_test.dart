import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Metadata implements SetupMetadataClient {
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
          final start = find.text(
            'Scan the QR, then pick when the wallet started.',
          );
          final show = find.text('Show account QR');
          expect(start, findsOneWidget);
          expect(show.hitTestable(), findsOneWidget);
          expect(find.text(ScreenCopy.connectCheckWalletStart), findsNothing);
          expect(find.textContaining('November 2026'), findsNothing);
          expect(find.textContaining('May 2022'), findsNothing);
          expect(account.reveals, isEmpty);
          expect(app.accountDisplay, isNull);
          await tester.ensureVisible(start);
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'wallet-start-pending-howto-$mode',
            viewport: viewport,
            primaryControls: const ['Show account QR'],
            evidence: {
              'renderingDartFile':
                  'app/lib/features/account/screens/connect_wallet_screen.dart',
              'context': mode,
              'metadataRead': 'pending',
            },
          );
          pending.completeError(const NativeFailure('vault_storage'));
          await tester.pumpAndSettle();
          expect(app.setupMetadataKnown, isFalse);
          expect(start, findsOneWidget);
          expect(find.text(ScreenCopy.connectCheckWalletStart), findsNothing);
          expect(account.reveals, isEmpty);
          expect(app.accountDisplay, isNull);
          if (mode == 'hidden') {
            // A late base-context read must not leak its known month into the
            // hidden guide. This exercises metadata suppression separately
            // from the pending-read/unknown guidance above.
            app.setupMetadata = VaultSetupMetadata(
              origin: VaultSetupOrigin.restored,
              month: '2026-11',
              session: WalletSelectionController.latest ?? '0100000000000000',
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
            expect(start, findsOneWidget);
            expect(find.text(ScreenCopy.connectCheckWalletStart), findsNothing);
            expect(find.textContaining('November 2026'), findsNothing);
            expect(find.textContaining('May 2022'), findsNothing);
            expect(account.reveals, isEmpty);
            expect(app.accountDisplay, isNull);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
