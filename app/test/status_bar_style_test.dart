import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/visual_capture_helpers.dart' show loadCaptureFonts;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final brightness in Brightness.values) {
    testWidgets(
      'a screen without its own status style does not inherit Home icons in $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        AppController controller(MemoryVaultService vault) => AppController(
          VaultController(CustodyObservationNative()),
          vaultService: vault,

          networkService: RemovalNetworkService(),
          passphraseService: PassphraseFake(sessions: vault.sessions)
            ..selected = WalletContextKind.base,
        );
        Widget host(AppController app) => MaterialApp(
          theme: buildAppTheme(brightness),
          home: ProductShell(controller: app),
        );

        final home = controller(
          MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
        );
        await home.refreshInventory();
        await tester.pumpWidget(host(home));
        await tester.pumpAndSettle();
        expect(find.byType(HomeContent), findsOneWidget);
        expect(
          SystemChrome.latestStyle?.statusBarIconBrightness,
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
        );

        final pending = Completer<VaultInventory>();
        final loading = controller(
          MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          )..onInventory = () => pending.future,
        );
        await tester.pumpWidget(host(loading));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(loading.stage, AppStage.loading);
        expect(find.byType(StorageScreen), findsOneWidget);
        expect(find.byType(AppBar), findsNothing);
        expect(
          SystemChrome.latestStyle?.statusBarIconBrightness,
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
        );
        expect(SystemChrome.latestStyle?.statusBarBrightness, brightness);
      },
    );
  }
}
