import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'hidden_vault_notice_test.dart' show mountSettings, tapHiddenVault;
import 'support/vault_semantic_finders.dart';

void expectVisibleSeparators(WidgetTester tester) {
  final separators = find.descendant(
    of: find.byWidgetPredicate(
      (widget) => widget is SizedBox && widget.height == .5,
    ),
    matching: find.byType(ColoredBox),
  );
  expect(separators, findsWidgets);
  for (final element in separators.evaluate()) {
    final separator = find.byElementPredicate(
      (candidate) => candidate == element,
    );
    final rect = tester.getRect(separator);
    final card = tester.getRect(
      find
          .ancestor(of: separator, matching: find.byType(ClipRSuperellipse))
          .first,
    );
    expect(
      rect.width,
      greaterThan(0),
      reason: 'A separator must paint a line.',
    );
    expect(rect.height, .5);
    expect(rect.left, closeTo(card.left + 18, .01));
    expect(rect.right, closeTo(card.right - 18, .01));
  }
}

void main() {
  for (final hidden in [false, true]) {
    testWidgets('Settings separators span their card inset hidden=$hidden', (
      tester,
    ) async {
      await mountSettings(tester, readyProfile: true);
      if (hidden) await tapHiddenVault(tester);
      expectVisibleSeparators(tester);
    });
  }

  testWidgets('Auto-lock option separators span their card inset', (
    tester,
  ) async {
    await mountSettings(
      tester,
      readyProfile: true,
      native: (call) async => switch (call.method) {
        'autoLockRead' => {'version': 1, 'seconds': 60},
        _ => throw MissingPluginException(),
      },
    );
    final row = vaultControl(VaultSemanticIds.settingsAutoLock);
    await Scrollable.ensureVisible(tester.element(row), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(
      vaultControl('vault.settings.auto_lock.immediately'),
      findsOneWidget,
    );
    expectVisibleSeparators(tester);
  });
}
