import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  const address =
      'utest1recipientaddresswithenoughcharactersforseveralfourcharactergroups';
  VerifiedValueFlowFacts facts({
    String accountLabel = 'Main',
    String? pool = 'Ironwood',
    String? source = 'Ironwood',
    String action = 'Send',
    bool crossPool = false,
    List<VerifiedValueOutput>? outputs,
    int headlineAmountZat = 200000,
  }) => VerifiedValueFlowFacts(
    headlineAmountZat: headlineAmountZat,
    source: VerifiedValueSource(
      accountLabel: accountLabel,
      selectedInputZat: 1000000,
      poolLabel: source,
    ),
    outputs:
        outputs ??
        [
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 200000,
            poolLabel: pool,
            address: address,
            memo: const VerifiedMemoFacts(
              displayText: 'For the field guide',
              rawHex: '00a1',
            ),
          ),
          const VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 790000,
            poolLabel: 'Ironwood',
            address: 'utest1change',
          ),
        ],
    networkFeeZat: 10000,
    externalDebitZat: 210000,
    action: action,
    crossPoolAmountsPublic: crossPool,
  );
  test('facts snapshot supplied outputs without mutating authorization', () {
    final outputs = <VerifiedValueOutput>[];
    final snapshot = facts(outputs: outputs);
    outputs.add(
      const VerifiedValueOutput(
        ownership: VerifiedOutputOwnership.recipient,
        amountZat: 1,
        poolLabel: 'Ironwood',
      ),
    );
    expect(snapshot.outputs, isEmpty);
    expect(() => snapshot.outputs.clear(), throwsUnsupportedError);
  });
  testWidgets(
    'exact recipient amount, route, fee, change and debit appear in order',
    (tester) async {
      await pump(tester, facts());
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('review-action-amount')))
            .label,
        'Send 0.002 TAZ',
      );
      expect(find.text('Private payment'), findsOneWidget);
      expect(find.text('Network fee'), findsOneWidget);
      expect(find.text('Back to you'), findsOneWidget);
      expect(find.text('Total'), findsOneWidget);
      expect(find.text('Main'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is VaultAmountText && widget.amount == 210000,
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(ReviewRoute),
          matching: find.bySemanticsLabel(
            RegExp(RegExp.escape('Recipient pool, Ironwood')),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is VaultChunkedValue && w.value == address,
        ),
        findsOneWidget,
      );
      expect(find.text('For the field guide'), findsOneWidget);
      expect(find.text('Raw memo bytes'), findsNothing);
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.reviewTransactionDetails),
      );
      await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
      await tester.pumpAndSettle();
      expect(find.text('Raw memo bytes'), findsNothing);
      final technical = find.byKey(const ValueKey('review-technical-details'));
      await tester.ensureVisible(technical);
      await tester.tap(technical);
      await tester.pumpAndSettle();
      expect(find.text('Raw memo bytes'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape('Recipient 1, 0.002 TAZ'))),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.bySemanticsLabel(
            RegExp(RegExp.escape('Back to you, 0.0079 TAZ')),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.bySemanticsLabel(
            RegExp(RegExp.escape('Recipient pool, Ironwood')),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape('Change pool, Ironwood'))),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is VaultChunkedValue && w.value == '00a1',
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is VaultChunkedValue && w.value == 'utest1change',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final (pool, source, cross, title) in [
    ('Transparent', 'Ironwood', false, 'Public recipient'),
    ('Ironwood', 'Transparent', false, 'Includes public funds'),
    ('Ironwood', 'Orchard', true, 'Shielded recipient'),
    (null, null, false, 'Checked payment'),
  ]) {
    testWidgets('privacy reflects only verified $pool from $source', (
      tester,
    ) async {
      await pump(tester, facts(pool: pool, source: source, crossPool: cross));
      expect(find.text(title), findsOneWidget);
      expect(find.text('Private payment'), findsNothing);
      if (cross) {
        expect(
          find.text('Amounts moving between pools are public.'),
          findsOneWidget,
        );
      }
    });
  }
  testWidgets(
    'missing pool and address remain absent; no fabricated route tag',
    (tester) async {
      await pump(tester, facts(source: null, pool: null));
      final route = tester.widget<ReviewRoute>(find.byType(ReviewRoute));
      expect(route.sourcePool, isNull);
      expect(route.destinations.single.pool, isNull);
      expect(find.text('Unified receiver'), findsNothing);
    },
  );
  testWidgets('zero and multiple retained outputs remain distinct', (
    tester,
  ) async {
    await pump(
      tester,
      facts(
        outputs: const [
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 990000,
            poolLabel: 'Ironwood',
            address: address,
          ),
        ],
      ),
    );
    expect(
      find.byKey(const ValueKey('verified-value-no-change')),
      findsNothing,
    );
    await pump(
      tester,
      facts(
        outputs: const [
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 200000,
            poolLabel: 'Ironwood',
            address: address,
          ),
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 390000,
            poolLabel: 'Ironwood',
          ),
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 400000,
            poolLabel: 'Orchard',
          ),
        ],
      ),
    );
    expect(find.text('Back to you 1 of 2'), findsOneWidget);
    expect(find.text('Back to you 2 of 2'), findsOneWidget);
  });
  testWidgets('bar is omitted when the supplied amounts do not reconcile', (
    tester,
  ) async {
    await pump(tester, facts(outputs: const []));
    expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
    expect(find.text('Network fee'), findsOneWidget);
  });
  for (final brightness in Brightness.values) {
    testWidgets('320 at 200% keeps complete values in $brightness', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(tester, facts(), brightness: brightness);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byWidgetPredicate(
          (w) => w is VaultChunkedValue && w.value == address,
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets(
    '320x568 at 200% keeps approved total, account and amount units together',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await pump(tester, facts(accountLabel: 'Account 0'));
      await tester.pumpAndSettle();

      final total = find.text('Total');
      expect(total, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(total);
      expect(paragraph.didExceedMaxLines, isFalse);
      final totalText = paragraph.text.toPlainText();
      final totalBoxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: totalText.length),
      );
      expect(totalBoxes, isNotEmpty);
      // Negative source tracking contributes half its spacing at the first
      // glyph; that typographic bearing does not mean the word is clipped.
      final tracking = (paragraph.text as TextSpan).style!.letterSpacing!;
      expect(tracking, -0.41);
      final leadingBearing = tracking / 2;
      for (final box in totalBoxes) {
        expect(box.left, greaterThanOrEqualTo(leadingBearing - 0.01));
        expect(box.right, lessThanOrEqualTo(paragraph.size.width + 0.5));
      }
      final account = find.text('Account 0');
      expect(account, findsOneWidget);
      final accountParagraph = tester.renderObject<RenderParagraph>(account);
      expect(accountParagraph.didExceedMaxLines, isFalse);
      final accountText = accountParagraph.text.toPlainText();
      expect(
        accountParagraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: accountText.length),
        ),
        hasLength(1),
      );
      final amount = find.byWidgetPredicate(
        (widget) => widget is VaultAmountText && widget.amount == 210000,
      );
      final amountText = find.descendant(
        of: amount,
        matching: find.byType(RichText),
      );
      final amountParagraph = tester.renderObject<RenderParagraph>(amountText);
      final renderedAmount = amountParagraph.text.toPlainText(
        includeSemanticsLabels: false,
      );
      expect(renderedAmount, contains('\u00a0TAZ'));
      final amountTracking =
          (amountParagraph.text as TextSpan).style!.letterSpacing!;
      expect(amountTracking, -0.41);
      for (final box in amountParagraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: renderedAmount.length),
      )) {
        expect(box.left, greaterThanOrEqualTo(amountTracking / 2 - 0.01));
        expect(box.right, lessThanOrEqualTo(amountParagraph.size.width + 0.5));
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final memoCase
      in <({String name, String rawHex, String? prefix, int trailingZeros})>[
        (
          name: 'all zero',
          rawHex: List.filled(512, '00').join(),
          prefix: null,
          trailingZeros: 512,
        ),
        (
          name: 'zero in the middle',
          rawHex: 'f50001${List.filled(509, '00').join()}',
          prefix: 'f50001',
          trailingZeros: 509,
        ),
        (
          name: 'nonzero final byte',
          rawHex: List.generate(
            512,
            (index) => (index % 255 + 1).toRadixString(16).padLeft(2, '0'),
          ).join(),
          prefix: null,
          trailingZeros: 0,
        ),
      ]) {
    testWidgets('memo details preserve ${memoCase.name} bytes', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReviewMemoBytes(rawHex: memoCase.rawHex),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      if (memoCase.trailingZeros == 0) {
        expect(
          find.bySemanticsLabel('Raw memo bytes, ${memoCase.rawHex}'),
          findsOneWidget,
        );
        expect(find.textContaining('zero bytes'), findsNothing);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is VaultChunkedValue && widget.value == memoCase.rawHex,
          ),
          findsOneWidget,
        );
      } else {
        final collapsedSemantics = memoCase.prefix == null
            ? 'Raw memo bytes, ${memoCase.trailingZeros} zero bytes'
            : 'Raw memo bytes, ${memoCase.prefix}, plus ${memoCase.trailingZeros} zero bytes';
        expect(find.bySemanticsLabel(collapsedSemantics), findsOneWidget);
        expect(
          find.bySemanticsLabel('Raw memo bytes, ${memoCase.rawHex}'),
          findsNothing,
        );
        expect(
          find.text('+ ${memoCase.trailingZeros} zero bytes'),
          findsOneWidget,
        );
        if (memoCase.prefix case final prefix?) {
          expect(
            find.byWidgetPredicate(
              (widget) => widget is VaultChunkedValue && widget.value == prefix,
            ),
            findsOneWidget,
          );
        }
        expect(
          find.byKey(const ValueKey('review-memo-bytes-full')),
          findsNothing,
        );
        await tester.tap(vaultControl(VaultSemanticIds.reviewMemoExpand));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VaultChunkedValue>(
                find.byKey(const ValueKey('review-memo-bytes-full')),
              )
              .value,
          memoCase.rawHex,
        );
        expect(
          find.bySemanticsLabel('Raw memo bytes, ${memoCase.rawHex}'),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('memo disclosure reports the actual byte count', (tester) async {
    const rawHex = '00a10000';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ReviewMemoBytes(rawHex: rawHex)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Show all 4 memo bytes'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Raw memo bytes, 00a1, plus 2 zero bytes'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Raw memo bytes, $rawHex'), findsNothing);
  });

  for (final scale in [1.0, 1.3, 1.4]) {
    testWidgets(
      'recipient card shows the whole amount and unit at 375 wide, text $scale',
      (tester) async {
        tester.view.physicalSize = const Size(375, 800);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.all(16),
                child: VerifiedRecipient(
                  output: VerifiedValueOutput(
                    ownership: VerifiedOutputOwnership.recipient,
                    amountZat: 123456789012,
                    poolLabel: 'Unified address',
                  ),
                  index: 1,
                  count: 3,
                  compact: false,
                  asCard: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = tester.getRect(
          find.byKey(const ValueKey('verified-recipient-card-1')),
        );
        final amount = tester.getRect(
          find.descendant(
            of: find.byType(VaultAmountText),
            matching: find.byType(RichText),
          ),
        );
        expect(amount.right, lessThanOrEqualTo(card.right - 16 + .5));
        expect(amount.left, greaterThanOrEqualTo(card.left + 16 - .5));
        final label = tester.getRect(
          find.byKey(const ValueKey('verified-value-output-summary-1')),
        );
        if (scale == 1.0) {
          expect(amount.top, lessThan(label.bottom), reason: 'Fits beside.');
        } else {
          expect(
            amount.top,
            greaterThanOrEqualTo(label.bottom),
            reason: 'Too long to sit beside its label, so it stacks.',
          );
        }
        expect(
          tester
              .getSize(
                find.descendant(
                  of: find.byType(VaultAmountText),
                  matching: find.byType(FittedBox),
                ),
              )
              .height,
          tester
              .renderObject<RenderBox>(
                find.descendant(
                  of: find.byType(VaultAmountText),
                  matching: find.byType(RichText),
                ),
              )
              .size
              .height,
          reason: 'The amount keeps the reader\'s text size.',
        );
        expect(
          tester
              .stateList<ScrollableState>(find.byType(Scrollable))
              .where((state) => state.position.axis == Axis.horizontal),
          isEmpty,
          reason: 'No part of the amount is reachable only by a hidden scroll.',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}

Future<void> pump(
  WidgetTester tester,
  VerifiedValueFlowFacts facts, {
  Brightness brightness = Brightness.light,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildAppTheme(brightness),
    home: Scaffold(
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: VerifiedValueFlow(
            facts: facts,
            detailsSemanticsIdentifier:
                VaultSemanticIds.reviewTransactionDetails,
          ),
        ),
      ),
    ),
  ),
);
