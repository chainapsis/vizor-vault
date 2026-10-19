import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  Future<(AppController, RecordingRecoveryService)> pumpEntry(
    WidgetTester tester, {
    RecoveryMode mode = RecoveryMode.create,
    CaptureViewport? viewport,
    GlobalKey? captureKey,
  }) async {
    final signer = SealController(CustodyObservationNative());
    final recovery = RecordingRecoveryService();
    final app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: MemoryVaultService(),
      recoveryService: recovery,
      accountService: RecordingAccountService(),
      addressService: RecordingAddressService(),
      sharedSpendService: RecordingSharedSpendService(),
    );
    addTearDown(app.dispose);
    addTearDown(signer.dispose);
    await app.refreshInventory();
    app.begin();
    for (var i = 0; i < 4; i++) {
      app.setPreparationItem(i, checked: true);
    }
    app.inspectProtection();
    await app.runCapabilityProbe();
    expect(app.canAttemptRecovery, isTrue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(viewport?.brightness ?? Brightness.light),
        home: RepaintBoundary(
          key: captureKey,
          child: ProtectionScreen(controller: app, setupMode: mode),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (app, recovery);
  }

  testWidgets(
    'physical dice entry is secondary and launches only its native mode',
    (tester) async {
      final (_, recovery) = await pumpEntry(tester);
      expect(
        find.widgetWithText(FilledButton, 'Create wallet'),
        findsOneWidget,
      );
      expect(find.text('Create with physical dice'), findsNothing);
      await tester.scrollUntilVisible(find.text('Other options'), 180);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other options'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Create with physical dice').hitTestable(),
        180,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Create with physical dice'));
      await tester.pumpAndSettle();
      expect(recovery.calls, [
        (RecoveryMode.createDice, RecoveryProfile.androidStrongBox),
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'restore keeps the existing primary action without a dice entry',
    (tester) async {
      await pumpEntry(tester, mode: RecoveryMode.restore);
      expect(
        find.widgetWithText(FilledButton, 'Restore wallet'),
        findsOneWidget,
      );
      expect(
        find.text('Create with physical dice').hitTestable(),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final viewport in captureViewports) {
    testWidgets('physical dice secondary entry ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport);
      final key = GlobalKey();
      await pumpEntry(tester, viewport: viewport, captureKey: key);
      await tester.scrollUntilVisible(find.text('Other options'), 120);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other options'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Create with physical dice').hitTestable(),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await captureDesignSurface(
        tester,
        boundaryKey: key,
        scenario: 'dice-create-secondary-entry-v2',
        viewport: viewport,
        primaryControls: ['Create wallet'],
        evidence: {
          'secretFieldsInDart': false,
          'nativeSelectorOnly': 'createDice',
        },
      );
    });
  }
}
