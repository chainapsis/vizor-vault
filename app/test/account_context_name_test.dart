import 'support/wallet_display_lookup_fake.dart';

// Host widgets and public synthetic labels only; no platform builds.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/account_name_fakes.dart';
import 'support/current_account_display_fixture.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });
  for (final hidden in [false, true]) {
    testWidgets(
      'native persona across Home, account QR, address, Settings hidden=$hidden',
      (tester) async {
        final viewport = captureViewports[1];
        configureCaptureViewport(tester, viewport, safeArea: true);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final passphrase = PassphraseFake()
          ..selected = hidden
              ? WalletContextKind.passphrase
              : WalletContextKind.base;
        final store = EditorStore();
        const baseName = 'Moonlit Envoy';
        const hiddenName = 'Valiant Pioneer';
        String currentName() =>
            passphrase.selected == WalletContextKind.passphrase
            ? hiddenName
            : baseName;
        final accounts = RecordingAccountService();
        accounts.onReveal = () async => AccountDisplay.fromNative(
          currentAccountDisplayFixture(),
          lifetime: const UntimedQrLifetime(),
        );
        accounts.onReceiveAddressReveal = () async =>
            AccountDisplay.fromReceiveAddress({
              'ok': true,
              'kind': 'receiveAddress',
              'network': kSignerNetwork,
              'address':
                  '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'a' * 76}',
              'frame': {'size': 21, 'modules': '1' * 441},
            }, lifetime: const UntimedQrLifetime());
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async => switch (call.method) {
            'walletSelectionSession' => {
              'version': 1,
              'session': '0100000000000000',
            },
            'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 1},
            'selectedWalletDisplayIdentity' => DisplayProjectionFixture(
              shortId: '3BBB E910',
              avatar: 2,
              name: currentName(),
            ).wire,
            'beginQrPresentation' => {
              'version': 1,
              'id': (call.arguments as Map)['id'],
              'status': 'active',
            },
            'endQrPresentation' => {
              'version': 1,
              'id': (call.arguments as Map)['id'],
              'status': 'ended',
            },
            _ => throw MissingPluginException(call.method),
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            sessions: passphrase.sessions,
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          networkService: RemovalNetworkService(),
          passphraseService: passphrase,
          accountDisplayNameStore: store,
          accountService: accounts,
        );
        addTearDown(app.dispose);
        addTearDown(signer.dispose);
        await app.refreshInventory();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(Brightness.light),
              home: ListenableBuilder(
                listenable: app,
                builder: (_, _) => ProductShell(controller: app),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        void check() {
          expect(app.homeWalletName, currentName());
          expect(app.accountDisplayName.customLabel, currentName());
          expect(app.signingAccountLabel, currentName());
          expect(
            find.textContaining(currentName(), findRichText: true),
            findsWidgets,
          );
          expect(find.text('Vault 1'), findsNothing);
          expect(find.text('Wallet'), findsNothing);
          expect(tester.takeException(), isNull);
        }

        Future<void> capture(String surface) => captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'account-name-${hidden ? 'hidden' : 'base-empty'}-$surface',
          viewport: viewport,
          primaryControls: const [],
        );
        check();
        await capture('home');
        for (final flow in [
          CredentialFlow.account,
          CredentialFlow.quantumSafeAddress,
          CredentialFlow.signing,
          CredentialFlow.phrase,
        ]) {
          expect(app.credentialContext(flow).vault!.name, currentName());
        }
        app.openAccountReveal();
        app.acknowledgeAccount(true);
        await app.revealAccount();
        await tester.pumpAndSettle();
        check();
        await capture('account');
        await app.closeAccountReveal();
        await tester.pumpAndSettle();
        app.openReceiveAddress();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        check();
        await capture('address');
        await app.closeAccountReveal();
        app.selectSection(AppSection.settings);
        await tester.pumpAndSettle();
        check();
        await capture('settings');
        expect(store.saves, 0);
        expect(store.clears, 0);
        expect(store.stored, isNull);
        if (!hidden) {
          await app.openPassphraseWallet();
          await tester.pumpAndSettle();
          expect(app.homeWalletName, hiddenName);
          expect(app.returnVaultName, baseName);
          expect(app.returnVaultName, isNot(hiddenName));
          await app.closePassphraseWallet();
          await tester.pumpAndSettle();
          expect(app.returnVaultName, isNull);
          expect(app.homeWalletName, baseName);
        }
        app.onLifecycle(AppLifecycleState.paused);
        await tester.pump();
        expect(app.walletDisplayIdentity, isNull);
        expect(app.returnVaultName, isNull);
      },
    );
  }
}
