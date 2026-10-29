import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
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
    final signer = VaultController(CustodyObservationNative());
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
    app.inspectProtection();
    await app.runCapabilityProbe();
    expect(app.canAttemptRecovery, isTrue);
    final materialApp = MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(viewport?.brightness ?? Brightness.light),
      home: ProtectionScreen(controller: app, setupMode: mode),
    );
    await tester.pumpWidget(
      captureKey == null
          ? materialApp
          : RepaintBoundary(key: captureKey, child: materialApp),
    );
    await tester.pumpAndSettle();
    return (app, recovery);
  }

  testWidgets(
    'physical dice entry is secondary and launches only its native mode',
    (tester) async {
      final (_, recovery) = await pumpEntry(tester);
      expect(
        vaultControlDescendant<FilledButton>(VaultSemanticIds.setupCreate),
        findsOneWidget,
      );
      expect(find.text('Create wallet'), findsOneWidget);
      expect(find.text('Create with physical dice'), findsNothing);
      await tester.scrollUntilVisible(find.text('Other options'), 180);
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.setupOtherOptions));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      final rows = tester
          .widgetList<HazeSettingsRow>(
            find.descendant(
              of: find.byType(BottomSheet),
              matching: find.byType(HazeSettingsRow),
            ),
          )
          .toList(growable: false);
      expect(rows.map((row) => row.label), [
        'Restore wallet',
        'Create with physical dice',
      ]);
      expect(rows.every((row) => row.showChevron == true), isTrue);
      expect(rows.every((row) => row.onTap != null), isTrue);
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Divider),
        ),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Create with physical dice').hitTestable(),
        180,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(vaultControl(VaultSemanticIds.setupCreateWithDice));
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
        vaultControlDescendant<FilledButton>(VaultSemanticIds.setupRestore),
        findsOneWidget,
      );
      expect(find.text('Restore wallet'), findsOneWidget);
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
      await tester.tap(vaultControl(VaultSemanticIds.setupOtherOptions));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Create with physical dice').hitTestable(),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await captureDesignSurface(
        tester,
        boundaryKey: key,
        scenario: 'sheet-other-options',
        viewport: viewport,
        primaryControls: ['Restore wallet', 'Create with physical dice'],
        evidence: {
          'surface': 'existing floating details sheet',
          'publicSyntheticFixture': true,
          'secretFieldsInDart': false,
          'nativeSelectorOnly': 'createDice',
        },
      );
    });
  }
}
