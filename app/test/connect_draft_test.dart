import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/slide_to_approve.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart' show loadCaptureFonts;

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
    testWidgets('Connect only instructs a known start month: $kind', (
      tester,
    ) async {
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
      expect(find.text('Tap the button below on this phone.'), findsOneWidget);
      expect(
        find.text("Point Vizor Wallet's camera at this screen."),
        findsOneWidget,
      );
      expect(
        find.text('Set the birth date to May 2022'),
        kind == VaultWalletStartKind.month ? findsOneWidget : findsNothing,
      );
      expect(
        find.text("I'm ready, show my QR code").hitTestable(),
        findsOneWidget,
      );
      expect(find.byType(SlideToApprove), findsNothing);
      expect(find.text(ScreenCopy.viewingAccessWarning), findsOneWidget);
      expect(rig.account.reveals, isEmpty);
      await tester.ensureVisible(find.text('Details'));
      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.viewingAccessPayments), findsOneWidget);
      expect(find.text(ScreenCopy.viewingAccessCannotSpend), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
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
      await tester.tap(find.text("I'm ready, show my QR code"));
      await tester.pump();
      expect(rig.account.reveals, hasLength(1));
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      pending.completeError(const NativeFailure('vault_denied'));
      await tester.pumpAndSettle();
      expect(rig.account.reveals, hasLength(1));
      expect(rig.app.accountDisplay, isNull);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
