import 'dart:ui' show CheckedState;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

/// Drives only the current personal confirmations, without fabricating facts.
Future<void> confirmPreparationChecks(WidgetTester tester) async {
  const ids = [
    VaultSemanticIds.setupConfirmPhonePasscode,
    VaultSemanticIds.setupConfirmOffline,
    VaultSemanticIds.setupConfirmAirplane,
    VaultSemanticIds.setupConfirmWifi,
    VaultSemanticIds.setupConfirmBluetooth,
    VaultSemanticIds.setupConfirmLocation,
    VaultSemanticIds.setupConfirmUpdate,
    VaultSemanticIds.setupConfirmPaper,
  ];
  final semantics = tester.ensureSemantics();
  try {
    await tester.pump();
    expect(vaultControl(VaultSemanticIds.setupConfirmUpdate), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.setupConfirmPaper), findsOneWidget);
    for (var pass = 0; pass < ids.length * 2; pass++) {
      String? next;
      for (final id in ids) {
        final control = vaultControl(id);
        if (control.evaluate().isEmpty) continue;
        await Scrollable.ensureVisible(tester.element(control), alignment: .5);
        await tester.pumpAndSettle();
        final data = tester.getSemantics(control).getSemanticsData();
        expect(data.identifier, id);
        expect(data.label, isNotEmpty);
        expect(
          data.flagsCollection.isChecked,
          isIn([CheckedState.isFalse, CheckedState.isTrue]),
        );
        if (data.flagsCollection.isChecked == CheckedState.isFalse) {
          next = id;
          break;
        }
      }
      if (next == null) return;
      final control = vaultControl(next);
      await Scrollable.ensureVisible(tester.element(control), alignment: .5);
      await tester.pumpAndSettle();
      expect(control.hitTestable(), findsOneWidget);
      await tester.tap(control);
      await tester.pumpAndSettle();
      expect(
        tester
            .getSemantics(control)
            .getSemanticsData()
            .flagsCollection
            .isChecked,
        CheckedState.isTrue,
      );
    }
    fail('Preparation confirmations did not stabilize within the bounded taps');
  } finally {
    semantics.dispose();
  }
}

/// Uses the enabled checklist action and waits for its three public checks.
Future<void> checkPhoneThroughPreparation(WidgetTester tester) async {
  await confirmPreparationChecks(tester);
  final action = vaultControl(VaultSemanticIds.setupCheckProtection);
  await Scrollable.ensureVisible(tester.element(action), alignment: .5);
  await tester.pumpAndSettle();
  expect(action.hitTestable(), findsOneWidget);
  await tester.tap(action);
  await tester.pump();
  for (var category = 0; category < 3; category++) {
    await tester.pump(const Duration(milliseconds: 420));
  }
  await tester.pumpAndSettle();
}

/// Finds the widget that owns a stable app semantic identifier.
///
/// Visible-copy assertions stay separate from control lookup so wording can be
/// tested without also acting as the control's identity.
Finder vaultControl(String identifier) => find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.identifier == identifier,
  description: 'control with semantic identifier "$identifier"',
);

/// Finds a typed control inside the stable semantic identifier owner.
Finder vaultControlDescendant<T extends Widget>(String identifier) =>
    find.descendant(of: vaultControl(identifier), matching: find.byType(T));

/// Finds the typed component that built the stable semantic identifier owner.
Finder vaultControlAncestor<T extends Widget>(String identifier) =>
    find.ancestor(of: vaultControl(identifier), matching: find.byType(T));

/// Finds the semantics node exported for an app control.
SemanticsFinder vaultSemanticsControl(String identifier) =>
    find.semantics.byPredicate(
      (node) => node.identifier == identifier,
      describeMatch: (plurality) =>
          '${plurality.name} control with semantic identifier "$identifier"',
    );

/// Sets the one switch on Connect Vizor Wallet, so a test asks for the
/// account QR it means.
Future<void> setAccountQrPostQuantumKeys(
  WidgetTester tester,
  bool include,
) async {
  final control = vaultControl(VaultSemanticIds.accountExportPostQuantum);
  if (tester.widget<Semantics>(control).properties.toggled == include) return;
  await tester.ensureVisible(control);
  await tester.pumpAndSettle();
  await tester.tap(control);
  await tester.pumpAndSettle();
  expect(tester.widget<Semantics>(control).properties.toggled, include);
}
