import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';

SpendReview _reviewWithMemo(String text) {
  final fields = spendReviewFields('ordinary');
  final bytes = utf8.encode(text);
  final output = (fields['outputs'] as List).first as Map<String, dynamic>;
  output['memo'] = [...bytes, ...List<int>.filled(512 - bytes.length, 0)];
  output['memo_kind'] = 'text';
  return SpendReview.fromVerifiedFacts(fields);
}

List<VerifiedValueOutput> _outputs(SpendReview review) => [
  for (final output in review.outputs)
    VerifiedValueOutput(
      ownership: output.role == SpendOutputRole.ownedInternal
          ? VerifiedOutputOwnership.retained
          : VerifiedOutputOwnership.recipient,
      amountZat: output.amountZat,
      poolLabel: ScreenCopy.ironwood,
      address: output.address,
      role: output.role,
      addressKind: output.addressKind,
      memo: output.memo == null
          ? null
          : VerifiedMemoFacts(
              displayText: output.memo!.displayText,
              rawHex: output.memo!.hex,
            ),
    ),
];

Widget _frame(Widget child, {TextDirection direction = TextDirection.ltr}) =>
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: Directionality(
          textDirection: direction,
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: child,
            ),
          ),
        ),
      ),
    );

Widget _recipient(VerifiedValueOutput output) => SpendRecipientSummary(
  output: output,
  index: 0,
  count: 1,
  semanticIndex: 0,
  publicSource: false,
  crossPool: false,
);

void main() {
  setUpAll(loadCaptureFonts);

  for (final (width, scale) in [(390.0, 1.0), (320.0, 2.0)]) {
    testWidgets(
      'long escaped details memo stays below its label $width/$scale',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'memo',
          size: Size(width, 844),
          textScale: scale,
          brightness: Brightness.light,
        ), safeArea: true);
        final review = _reviewWithMemo('memo${'\u200b' * 64}');
        final memo = review.payments.single.memo!.displayText;
        expect(memo, 'memo${r'\u200b' * 64}');
        await tester.pumpWidget(_frame(_recipient(_outputs(review).first)));

        final label = find.text(ScreenCopy.memo);
        final value = find.text(memo);
        expect(value, findsOneWidget);
        expect(
          tester.getTopLeft(value).dy,
          greaterThan(tester.getBottomLeft(label).dy),
        );
        expect(tester.getTopLeft(value).dx, tester.getTopLeft(label).dx);
        expect(tester.getRect(value).right, lessThanOrEqualTo(width - 20));
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: label, matching: find.byType(RichText)),
        );
        expect(
          paragraph.getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 4),
          ),
          hasLength(1),
          reason: 'Memo must remain a single label line',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final direction in TextDirection.values) {
    testWidgets(
      'details memo preserves RTL numeric order and semantics $direction',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'rtl-memo',
          size: const Size(390, 844),
          textScale: 1,
          brightness: Brightness.light,
        ));
        final semantics = tester.ensureSemantics();
        try {
          final review = _reviewWithMemo('שלום 123 456\u200b');
          final memo = review.payments.single.memo!.displayText;
          expect(memo, r'שלום 123 456\u200b');
          await tester.pumpWidget(
            _frame(_recipient(_outputs(review).first), direction: direction),
          );

          final field = find.byWidgetPredicate(
            (widget) => widget is Text && widget.semanticsLabel == memo,
          );
          expect(field, findsOneWidget);
          final paint = tester.widget<Text>(field).data!;
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: field, matching: find.byType(RichText)),
          );
          List<TextBox> boxes(String group) => paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: paint.indexOf(group),
              extentOffset: paint.indexOf(group) + group.length,
            ),
          );
          expect(boxes('123'), hasLength(1));
          expect(boxes('456'), hasLength(1));
          expect(boxes('123').single.left, lessThan(boxes('456').single.left));
          expect(
            paint,
            contains(
              '\u2066'
              r'\u200b'
              '\u2069',
            ),
          );
          expect(find.bySemanticsLabel(memo), findsOneWidget);
          expect(memo, isNot(contains('\u2066')));
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  testWidgets(
    'detail sheet retains exact memo bytes and recipient identifiers',
    (tester) async {
      configureCaptureViewport(tester, (
        name: 'memo-bytes',
        size: const Size(390, 844),
        textScale: 1,
        brightness: Brightness.light,
      ));
      final review = _reviewWithMemo('שלום 123 456\u200b');
      final memo = review.payments.single.memo!;
      final semantics = tester.ensureSemantics();
      try {
        final bytes = List<int>.of(memo.bytes);
        final hex = memo.hex;
        final digest = List<int>.of(review.requestDigest);
        await tester.pumpWidget(
          _frame(
            SpendReviewDetails(
              review: review,
              retainedZat: syntheticRetainedZat(review),
              outputs: _outputs(review),
              singleSendAccountLabel: ModelCopy.account0,
            ),
          ),
        );
        final summary = tester.widget<Semantics>(
          find.byKey(const ValueKey('verified-value-output-summary-0')),
        );
        expect(
          summary.properties.identifier,
          VaultSemanticIds.reviewOutputSummary(0),
        );
        final recipient = find.byKey(const ValueKey('verified-value-output-0'));
        expect(recipient, findsOneWidget);
        expect(find.bySemanticsLabel(memo.displayText), findsOneWidget);
        final technical = find.byKey(
          const ValueKey('review-technical-details'),
        );
        await tester.ensureVisible(technical);
        await tester.tap(technical);
        await tester.pumpAndSettle();
        final raw = tester.widget<ReviewMemoBytes>(
          find.byKey(const ValueKey('verified-value-output-memo-bytes-0')),
        );
        expect(raw.rawHex, hex);
        expect(memo.bytes, bytes);
        expect(memo.hex, hex);
        expect(review.requestDigest, digest);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('ordinary summary rows retain their horizontal layout', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: 'summary',
      size: const Size(390, 844),
      textScale: 1,
      brightness: Brightness.light,
    ));
    await tester.pumpWidget(
      _frame(
        const ReviewSheetSummaryRow(
          label: ScreenCopy.signingWith,
          value: ReviewSigningAccountValue(accountLabel: ModelCopy.account0),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('review-route-horizontal')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('review-route-stacked')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
