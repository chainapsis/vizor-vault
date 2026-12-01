import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'network': 1, 'epoch': 3},
    );
    await verifyNativeSignerNetwork();
    messenger.setMockMethodCallHandler(channel, null);
  });
  for (final kind in VaultWalletStartKind.values) {
    testWidgets(
      'Connect leaves wallet-start values to the validated QR: $kind',
      (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.setupMetadata = VaultSetupMetadata(
          origin: VaultSetupOrigin.restored,
          month: '2026-11',
          startKind: kind,
          startValue: kind == VaultWalletStartKind.month
              ? 202205
              : kind == VaultWalletStartKind.height
              ? 419200
              : null,
        );
        rig.app.setupMetadataKnown = true;
        rig.app.openAccountReveal();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: AccountScreen(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Connect Vizor Wallet'), findsOneWidget);
        expect(
          find.text('Go to Import account › Connect Vizor Vault.'),
          findsOneWidget,
        );
        final show = find.text('Tap Show account QR below.');
        final start = find.text(
          'Scan the QR, then pick when the wallet started.',
        );
        expect(
          tester.getTopLeft(show).dy,
          lessThan(tester.getTopLeft(start).dy),
        );
        expect(find.textContaining('May 2022'), findsNothing);
        expect(find.textContaining('419200'), findsNothing);
        expect(
          vaultControl(VaultSemanticIds.accountExportApprove).hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(SlideToApprove), findsNothing);
        expect(
          find.text(
            "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
          ),
          findsOneWidget,
        );
        expect(rig.account.reveals, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'the button preserves admission and prevents duplicate native disclosure',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      final pending = Completer<AccountDisplay>();
      rig.account.onReveal = () => pending.future;
      await rig.app.refreshInventory();
      rig.app.openAccountReveal();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: ListenableBuilder(
            listenable: rig.app,
            builder: (_, _) => AccountScreen(controller: rig.app),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final show = vaultControl(VaultSemanticIds.accountExportApprove);
      final button = vaultControlAncestor<VaultButton>(
        VaultSemanticIds.accountExportApprove,
      );
      await tester.ensureVisible(show);
      await tester.tap(show);
      await tester.pump();
      expect(rig.account.reveals, hasLength(1));
      expect(tester.widget<VaultButton>(button).onPressed, isNull);
      pending.completeError(const NativeFailure('vault_denied'));
      await tester.pumpAndSettle();
      expect(rig.account.reveals, hasLength(1));
      expect(rig.app.accountDisplay, isNull);
      expect(rig.app.accountMessage, isNotNull);
      expect(tester.widget<VaultButton>(button).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );
}
