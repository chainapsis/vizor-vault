import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';

void main() {
  testWidgets('terminal Close and system Back retain the same exit owner', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    final semantics = tester.ensureSemantics();
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(body: Text('Previous route')),
      ),
    );
    void close() {
      exits++;
      navigator.currentState!.pop();
    }

    Future<void> open() async {
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => ResultScaffold(
            hero: const ResultBadge(tone: ResultTone.warn),
            title: ScreenCopy.reviewExpired,
            detail: '',
            onClose: close,
            actions: [
              VaultButton.secondary(label: ScreenCopy.close, onPressed: close),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open();
    expect(
      tester
          .getSemantics(find.text(ScreenCopy.reviewExpired))
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    expect(find.byType(CloseButtonRound), findsNothing);
    expect(find.byType(BackChevron), findsNothing);
    await tester.tap(find.text(ScreenCopy.close));
    await tester.pumpAndSettle();
    expect(exits, 1);
    expect(find.text('Previous route'), findsOneWidget);
    await open();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, 2);
    expect(find.text('Previous route'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('an explicit previous step retains Back', (tester) async {
    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ResultScaffold(
          hero: const ResultBadge(tone: ResultTone.warn),
          title: 'Protection could not be confirmed',
          detail: '',
          showBack: true,
          onBack: () => backs++,
          actions: [
            VaultButton.secondary(
              label: ScreenCopy.close,
              onPressed: () => backs++,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CloseButtonRound), findsNothing);
    await tester.tap(find.byType(BackChevron));
    expect(backs, 1);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(backs, 2);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'support Close retires only its floating sheet in ${brightness.name}',
      (tester) async {
        tester.view
          ..physicalSize = const Size(320, 740)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var exits = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: ResultScaffold(
              hero: const ResultBadge(tone: ResultTone.danger),
              title: ScreenCopy.requestSigningFailed,
              detail: ScreenCopy.prepareNewRequest,
              onClose: () => exits++,
              actions: [
                const ResultSupportAction(support: Text('Code: synthetic')),
                VaultButton.secondary(
                  label: ScreenCopy.close,
                  onPressed: () => exits++,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Code: synthetic'), findsNothing);
        await tester.tap(find.text(ScreenCopy.detailsForSupport));
        await tester.pumpAndSettle();
        expect(find.byType(VaultFloatingSheet), findsOneWidget);
        expect(
          find.byKey(const ValueKey('vault-sheet-close-circle')),
          findsOneWidget,
        );
        expect(find.text('Code: synthetic'), findsOneWidget);
        final close = find.descendant(
          of: find.byType(VaultFloatingSheet),
          matching: find.text(ScreenCopy.close),
        );
        await tester.ensureVisible(close);
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(find.byType(VaultFloatingSheet), findsNothing);
        expect(find.byType(ResultScaffold), findsOneWidget);
        expect(exits, 0);
        await tester.tap(find.text(ScreenCopy.close));
        expect(exits, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
