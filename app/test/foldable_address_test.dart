import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';

/// Only a hybrid address is longer than the review address bound. It opens as
/// its two ends with a control that shows all of it; every other address is
/// shown whole and has no control.
String _hybridAddress(String fixture) =>
    ((jsonDecode(File('../fixtures/app/nu9/$fixture').readAsStringSync())
                as Map)['content']
            as Map)['payment']['address']
        as String;

const _show = 'Show full address';
const _hide = 'Hide full address';

/// The button under a folded address.
final _control = find.descendant(
  of: find.byType(FoldableAddress),
  matching: find.byType(Pressable),
);

/// What the address paints, apart from the control under it.
String _painted(WidgetTester tester) {
  final texts = find.descendant(
    of: find.byType(FoldableAddress),
    matching: find.byType(RichText),
  );
  final control = find.descendant(
    of: _control,
    matching: find.byType(RichText),
  );
  final own = texts.evaluate().toSet().difference(control.evaluate().toSet());
  return (own.single.renderObject! as RenderParagraph).text.toPlainText(
    includeSemanticsLabels: false,
  );
}

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 342, child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('the fold starts above the review address bound', () {
    expect(ResponseLimits.maximumReviewAddressBytes, 512);
    expect(FoldableAddress.shownEachEnd, 24);
    expect(FoldableAddress.folds('u1${'a' * 510}'), isFalse);
    expect(FoldableAddress.folds('u1${'a' * 511}'), isTrue);
    expect(ScreenCopy.showFullAddress, _show);
    expect(ScreenCopy.hideFullAddress, _hide);
  });

  for (final (name, address) in [
    ('transparent', 't1JEqX7n7BoFB9YXmjrJdYE6iEQsDG4iECM'),
    ('testnet transparent', 'tmSyntheticPresentationAddressAAAAAA'),
    ('shielded', 'u1${'q' * 104}'),
    ('testnet shielded', 'utest1${'q' * 104}'),
    ('post-quantum transparent', 'tu1${'p' * 88}'),
    ('testnet post-quantum transparent', 'tutest1${'p' * 88}'),
    ('the longest unfolded', 'u1${'a' * 510}'),
  ]) {
    testWidgets('a $name address is shown whole with no control', (
      tester,
    ) async {
      expect(address.length, lessThanOrEqualTo(512));
      await _pump(tester, FoldableAddress(address));
      final block = tester.widget<AddressBlock>(find.byType(AddressBlock));
      expect(block.address, address);
      expect(_painted(tester), address);
      expect(_control, findsNothing);
      expect(find.text(_show), findsNothing);
      expect(find.text(_hide), findsNothing);
      expect(find.textContaining('…'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (network, fixture, length) in [
    ('testnet', 'hybrid_payment.json', 2625),
    ('mainnet', 'mainnet_hybrid_payment.json', 2621),
  ]) {
    testWidgets('a $network hybrid address opens as its two ends and shows '
        'all $length characters on demand', (tester) async {
      final address = _hybridAddress(fixture);
      expect(address.length, length);
      final summary =
          '${address.substring(0, 24)}…${address.substring(length - 24)}';
      expect(summary.length, 49);
      expect(FoldableAddress.summary(address), summary);
      final semantics = tester.ensureSemantics();
      try {
        await _pump(tester, FoldableAddress(address));

        void expectFolded() {
          // The two ends are not the whole address, so no AddressBlock.
          expect(find.byType(AddressBlock), findsNothing);
          expect(_painted(tester), summary);
          expect(find.text(_show), findsOneWidget);
          expect(find.text(_hide), findsNothing);
          final control = tester
              .getSemantics(find.text(_show))
              .getSemanticsData();
          expect(control.label, _show);
          expect(control.flagsCollection.isButton, isTrue);
          expect(control.flagsCollection.isExpanded, ui.Tristate.isFalse);
          expect(control.hasAction(ui.SemanticsAction.tap), isTrue);
        }

        expectFolded();
        // The label sits in the middle of a 48-point target, clear of the
        // address above it.
        final target = tester.getRect(_control);
        expect(target.height, 48);
        expect(tester.getCenter(find.text(_show)).dy, target.center.dy);
        final folded = tester.getSize(find.byType(FoldableAddress)).height;
        // At most three lines of the address and the control under them.
        expect(folded, lessThanOrEqualTo(3 * 24 + 48));

        await tester.tap(find.text(_show));
        await tester.pumpAndSettle();
        final block = tester.widget<AddressBlock>(find.byType(AddressBlock));
        expect(block.address, address);
        final painted = _painted(tester);
        expect(painted.length, length);
        expect(painted, address);
        expect(find.textContaining('…'), findsNothing);
        expect(find.text(_show), findsNothing);
        final control = tester
            .getSemantics(find.text(_hide))
            .getSemanticsData();
        expect(control.label, _hide);
        expect(control.flagsCollection.isExpanded, ui.Tristate.isTrue);
        expect(
          tester.getSize(find.byType(FoldableAddress)).height,
          greaterThan(folded * 10),
        );

        await tester.ensureVisible(find.text(_hide));
        await tester.pumpAndSettle();
        await tester.tap(find.text(_hide));
        await tester.pumpAndSettle();
        expectFolded();
        expect(tester.getSize(find.byType(FoldableAddress)).height, folded);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    });
  }

  for (final direction in TextDirection.values) {
    testWidgets('a folded recipient card fits 272 points at twice the text '
        'size $direction', (tester) async {
      final address = _hybridAddress('hybrid_payment.json');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Directionality(
            textDirection: direction,
            child: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 272,
                      child: PayeeCard(
                        kind: ScreenCopy.shieldedHybridKind,
                        address: address,
                        transparent: false,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The two ends read left to right in either direction.
      expect(_painted(tester), FoldableAddress.summary(address));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text(FoldableAddress.summary(address)),
          matching: find.byType(RichText),
        ),
      );
      expect(paragraph.textDirection, TextDirection.ltr);
      expect(paragraph.didExceedMaxLines, isFalse);
      final control = tester.getRect(_control);
      expect(control.height, greaterThanOrEqualTo(48));
      expect(control.left, greaterThanOrEqualTo(0));
      expect(control.right, lessThanOrEqualTo(272));

      await tester.tap(find.text(_show));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_painted(tester), address);
      await tester.ensureVisible(find.text(_hide));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_hide));
      await tester.pumpAndSettle();
      expect(_painted(tester), FoldableAddress.summary(address));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a folded address is never announced as the full one', (
    tester,
  ) async {
    final address = _hybridAddress('hybrid_payment.json');
    final summary = FoldableAddress.summary(address);
    final semantics = tester.ensureSemantics();
    for (final (label, folded, whole) in [
      (null, 'Shortened address, $summary', 'Full address, $address'),
      ('Delegate', 'Shortened address, Delegate', 'Delegate'),
    ]) {
      await _pump(
        tester,
        FoldableAddress(key: UniqueKey(), address, semanticsLabel: label),
      );
      expect(tester.getSemantics(find.text(summary)).label, folded);
      await tester.tap(find.text(_show));
      await tester.pumpAndSettle();
      expect(tester.getSemantics(find.byType(AddressBlock)).label, whole);
    }
    semantics.dispose();
  });

  testWidgets('another address starts folded again', (tester) async {
    final first = _hybridAddress('hybrid_payment.json');
    final second = _hybridAddress('mainnet_hybrid_payment.json');
    await _pump(tester, FoldableAddress(first));
    await tester.tap(find.text(_show));
    await tester.pumpAndSettle();
    expect(find.byType(AddressBlock), findsOneWidget);
    await _pump(tester, FoldableAddress(second));
    expect(find.byType(AddressBlock), findsNothing);
    expect(_painted(tester), FoldableAddress.summary(second));
  });

  testWidgets('a recipient card keeps the control apart from its row', (
    tester,
  ) async {
    final address = _hybridAddress('hybrid_payment.json');
    final semantics = tester.ensureSemantics();
    try {
      await _pump(
        tester,
        PayeeCard(
          kind: ScreenCopy.shieldedHybridKind,
          address: address,
          transparent: false,
        ),
      );
      // The control is its own button; the row's label and value are not
      // folded into it, and it does not turn the row into a button.
      final control = tester.getSemantics(find.text(_show)).getSemanticsData();
      expect(control.label, _show);
      expect(control.flagsCollection.isButton, isTrue);
      final row = tester.getSemantics(find.text(ScreenCopy.to));
      expect(row.getSemanticsData().flagsCollection.isButton, isFalse);
      expect(row.getSemanticsData().hasAction(ui.SemanticsAction.tap), isFalse);

      await tester.tap(find.text(_show));
      await tester.pumpAndSettle();
      final whole = tester.getSemantics(find.byType(AddressBlock));
      expect(whole.label, ScreenCopy.fullAddress(address));
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('a regular recipient card stays one row with no control', (
    tester,
  ) async {
    const address =
        'u1abcdefghijkmnpqrstuvwxyz23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
    final semantics = tester.ensureSemantics();
    try {
      await _pump(
        tester,
        const PayeeCard(
          kind: ScreenCopy.shieldedAddressKind,
          address: address,
          transparent: false,
        ),
      );
      expect(_control, findsNothing);
      final row = tester.getSemantics(find.byType(AddressBlock));
      expect(row.label, contains(ScreenCopy.to));
      expect(row.label, contains(ScreenCopy.fullAddress(address)));
    } finally {
      semantics.dispose();
    }
  });
}
