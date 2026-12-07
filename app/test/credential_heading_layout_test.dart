import 'dart:ui' as ui;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';

import 'support/design_capture.dart';

const _amount = '20999999.12345678 ZEC';

Widget _host(Widget child, {double scale = 2, double width = 272}) =>
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(
          textScaler: TextScaler.linear(scale),
          padding: const EdgeInsets.only(top: 47, bottom: 34),
        ),
        child: Scaffold(
          body: Center(
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    );

SemanticsNode _horizontalScrollNode(SemanticsNode root) {
  SemanticsNode? found;
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.hasAction(SemanticsAction.scrollLeft) ||
        data.hasAction(SemanticsAction.scrollRight)) {
      found = node;
    }
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root);
  expect(found, isNotNull, reason: root.toStringDeep());
  return found!;
}

CredentialSigningHeading _signing(String amount) => CredentialSigningHeading(
  instruction: 'Enter your PIN',
  headline: 'To sign $amount',
  amountDisplay: amount,
  availableWidth: 272,
);

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets('fitting signing heading keeps the shared layout', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_signing('1 ZEC'), scale: 1));
    expect(find.byType(VaultCredentialHeading), findsOneWidget);
    expect(find.text('To sign 1 ZEC'), findsOneWidget);
    expect(find.byType(Scrollable), findsNothing);
  });

  testWidgets('overflowing amount stays intact and both ends are reachable', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(_host(_signing(_amount)));
      await tester.pump();
      expect(find.bySemanticsLabel('To sign $_amount'), findsOneWidget);
      final text = tester.widget<Text>(find.text(_amount));
      expect(text.softWrap, isFalse);
      expect(text.maxLines, 1);
      expect(text.overflow, isNull);
      final viewport = find.byType(SingleChildScrollView);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      expect(position.pixels, 0);
      expect(position.maxScrollExtent, greaterThan(0));
      final scrollNode = _horizontalScrollNode(tester.getSemantics(viewport));
      tester.binding.performSemanticsAction(
        ui.SemanticsActionEvent(
          type: SemanticsAction.scrollLeft,
          viewId: tester.view.viewId,
          nodeId: scrollNode.id,
        ),
      );
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      await tester.drag(viewport, const Offset(-1000, 0));
      await tester.pumpAndSettle();
      expect(position.pixels, position.maxScrollExtent);
      // The unchanged currency suffix is within the viewport at its far end.
      expect(
        tester.getRect(find.text(_amount)).right,
        closeTo(tester.getRect(viewport).right, 0.01),
      );
      await tester.drag(viewport, const Offset(1000, 0));
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      final scrollbar = tester.widget<Scrollbar>(find.byType(Scrollbar));
      expect(scrollbar.thumbVisibility, isTrue);
      expect(scrollbar.trackVisibility, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('a changed native display starts at its leading edge', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_signing(_amount)));
    final viewport = find.byType(SingleChildScrollView);
    await tester.drag(viewport, const Offset(-1000, 0));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      greaterThan(0),
    );
    await tester.pumpWidget(_host(_signing('20999998.87654321 ZEC')));
    await tester.pump();
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      0,
    );
  });

  testWidgets('an oversized setup word remains whole and scrollable', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        _host(
          const CredentialTitle('Choose a password', availableWidth: 160),
          width: 160,
        ),
      );
      expect(find.bySemanticsLabel('Choose a password'), findsOneWidget);
      expect(find.text('password'), findsOneWidget);
      final text = tester.widget<Text>(find.text('password'));
      expect(text.softWrap, isFalse);
      final wordViewport = find.ancestor(
        of: find.text('password'),
        matching: find.byType(SingleChildScrollView),
      );
      await tester.drag(wordViewport, const Offset(-1000, 0));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(
            find.ancestor(
              of: find.text('password'),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      expect(position.maxScrollExtent, greaterThan(0));
      expect(position.pixels, position.maxScrollExtent);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
