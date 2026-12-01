import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/app/navigation/vault_entry_transition.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  Widget page({int serial = 1, bool reduced = false, VoidCallback? onScan}) =>
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: VaultEntryTransition(
            completionSerial: serial,
            child: Scaffold(
              body: Center(
                child: FilledButton(
                  key: const ValueKey('scan-request-test-action'),
                  onPressed: onScan ?? () {},
                  child: const Text('Scan Request'),
                ),
              ),
            ),
          ),
        ),
      );

  testWidgets('existing vault and reduced motion are immediately usable', (
    tester,
  ) async {
    for (final config in [(0, false), (1, true)]) {
      await tester.pumpWidget(page(serial: config.$1, reduced: config.$2));
      expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
      expect(find.bySemanticsLabel('Scan Request'), findsOneWidget);
    }
  });

  testWidgets('a confirmed setup reveals Home without a Continue overlay', (
    tester,
  ) async {
    var scans = 0;
    await tester.pumpWidget(page(onScan: () => ++scans));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsOneWidget);
    expect(find.bySemanticsLabel('Scan Request'), findsNothing);
    expect(vaultControl(VaultSemanticIds.actionContinue), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    expect(vaultControl(VaultSemanticIds.actionContinue), findsNothing);
    await tester.pump(VaultMotion.paperReveal);
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(find.bySemanticsLabel('Scan Request'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('scan-request-test-action')));
    expect(scans, 1);
    await tester.pumpWidget(page(onScan: () => ++scans));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reveal finishes once without taking focus and permits keyboard traversal',
    (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pump(VaultMotion.paperReveal);
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
      expect(
        Focus.of(
          tester.element(
            find.descendant(
              of: find.byKey(const ValueKey('scan-request-test-action')),
              matching: find.byType(Text),
            ),
          ),
        ).hasFocus,
        isFalse,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        Focus.of(
          tester.element(
            find.descendant(
              of: find.byKey(const ValueKey('scan-request-test-action')),
              matching: find.byType(Text),
            ),
          ),
        ).hasFocus,
        isTrue,
      );
      await tester.pumpWidget(page());
      expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    },
  );

  testWidgets('background and route removal interrupt without replay', (
    tester,
  ) async {
    await tester.pumpWidget(page());
    await tester.pump(const Duration(milliseconds: 250));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(page());
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    await tester.pumpWidget(page(serial: 2));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(VaultMotion.paperReveal);
    expect(tester.takeException(), isNull);
  });

  testWidgets('enabling reduced motion interrupts the current reveal', (
    tester,
  ) async {
    await tester.pumpWidget(page());
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(page(reduced: true));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(find.bySemanticsLabel('Scan Request'), findsOneWidget);
  });

  testWidgets('iOS reduce motion makes Home immediately usable', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(page());
    expect(
      tester.platformDispatcher.accessibilityFeatures.disableAnimations,
      isFalse,
    );
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(find.bySemanticsLabel('Scan Request'), findsOneWidget);
  });

  testWidgets('iOS reduce motion interrupts without replay when disabled', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(page());
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsOneWidget);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    await tester.pump();
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(find.bySemanticsLabel('Scan Request'), findsOneWidget);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pump();
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
  });
}
