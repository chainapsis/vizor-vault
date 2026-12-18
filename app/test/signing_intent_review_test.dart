import 'package:flutter/rendering.dart' show RenderParagraph;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/disclosure_row.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';

import 'support/synthetic_round_amounts.dart';
import 'support/design_capture.dart';
import 'support/payment_round_test_fixtures.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/product_review_harness.dart';

import 'package:vizor_vault/core/design/widgets/review_currency.dart';
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';

import 'dart:async';

import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';

Map<String, dynamic> _selfPaymentRound({
  required bool external,
  required bool zeroValue,
}) {
  final source = syntheticHistoricalPaymentRound(
    'output-roles/self-mainnet.native-review.json',
  );
  final content = source['content'] as Map<String, dynamic>;
  final member = (content['members'] as List).single as Map<String, dynamic>;
  final review = member['review'] as Map<String, dynamic>;
  final outputs = (review['outputs'] as List).cast<Map<String, dynamic>>();
  final payment = outputs.singleWhere(
    (output) => output['role'] == 'owned_external_payment',
  );
  payment['role'] = external ? 'external_payment' : 'owned_external_payment';
  if (!zeroValue) return withSyntheticRoundAmounts(source);

  final retained = outputs.singleWhere(
    (output) => output['role'] == 'owned_internal',
  );
  final amount = payment['amount_zat'] as int;
  payment['amount_zat'] = 0;
  retained['amount_zat'] = (retained['amount_zat'] as int) + amount;
  review['external_payment_zat'] = 0;

  final memberPools = (review['pool_balances'] as List)
      .cast<Map<String, dynamic>>();
  final paymentPool = memberPools.singleWhere(
    (pool) => pool['pool'] == payment['pool'],
  );
  paymentPool['output_zat'] = (paymentPool['output_zat'] as int) - amount;
  paymentPool['net_zat'] = (paymentPool['net_zat'] as int) + amount;
  final retainedPool = memberPools.singleWhere(
    (pool) => pool['pool'] == retained['pool'],
  );
  retainedPool['output_zat'] = (retainedPool['output_zat'] as int) + amount;
  retainedPool['net_zat'] = (retainedPool['net_zat'] as int) - amount;

  final roundPools = (content['pools'] as List).cast<Map<String, dynamic>>();
  final roundPaymentPool = roundPools.singleWhere(
    (pool) => pool['pool'] == payment['pool'],
  );
  roundPaymentPool['owned_output_zat'] =
      (roundPaymentPool['owned_output_zat'] as int) - amount;
  roundPaymentPool['net_zat'] =
      (int.parse(roundPaymentPool['net_zat'] as String) + amount).toString();
  final roundRetainedPool = roundPools.singleWhere(
    (pool) => pool['pool'] == retained['pool'],
  );
  roundRetainedPool['owned_output_zat'] =
      (roundRetainedPool['owned_output_zat'] as int) + amount;
  roundRetainedPool['net_zat'] =
      (int.parse(roundRetainedPool['net_zat'] as String) - amount).toString();
  return withSyntheticRoundAmounts(source);
}

typedef _SyntheticOrdinaryPair = ({
  Map<String, dynamic> source,
  String binding,
});

// Display-only repetition; this does not establish native batch admission.
_SyntheticOrdinaryPair _syntheticOrdinaryPair() {
  final capture = independentReviewCapture('ordinary-send-review.json');
  final original = jsonEncode(capture);
  final binding = capture['review_binding'] as String;
  final parent = NativeSigningRoundReview.fromNative(
    capture,
    expectedBinding: binding,
  );
  expect(parent.operationId, capture['operation_id']);
  expect(parent.requestDigest, capture['request_digest']);
  expect(parent.reviewBinding, binding);
  expect(parent.network.name, 'mainnet');
  expect(parent.memberCount, 1);
  expect(parent.members.single.ordinal, 0);
  final displayCopy = jsonDecode(original) as Map<String, dynamic>;
  final synthetic = repeatIndependentRoundMembers(displayCopy, count: 2);
  expect(synthetic['member_count'], 2);
  expect(
    (synthetic['content']['members'] as List).map(
      (member) => member['ordinal'],
    ),
    [0, 1],
  );
  expect(jsonEncode(capture) == original, isTrue);
  addTearDown(() {
    expect(jsonEncode(capture) == original, isTrue);
    expect(
      jsonEncode(independentReviewCapture('ordinary-send-review.json')) ==
          original,
      isTrue,
    );
  });
  return (source: synthetic, binding: binding);
}

void main() {
  test('historical batch-details fixture keeps provenance and is refused', () {
    final capture = independentReviewCapture('ordinary-send-review.json');
    final original = jsonEncode(capture);
    NativeSigningRoundReview.fromNative(
      capture,
      expectedBinding: capture['review_binding'] as String,
    );
    addTearDown(() => expect(jsonEncode(capture) == original, isTrue));
    const filename = 'signing_round_schema2_review.json';
    final file = File('../fixtures/app/$filename');
    final source = file.readAsStringSync();
    final provenance = jsonDecode(
      File('../fixtures/app/signing_round_schema2_review.provenance.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    final publication = jsonDecode(
      File('../fixtures/app/wire-compaction-provenance.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    final projection = (publication['files'] as List).cast<Map>().singleWhere(
      (entry) => entry['path'] == 'app/test/fixtures/$filename',
    );
    final checksum = Process.runSync('python3', [
      '-c',
      'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
      file.path,
    ]);
    const expected =
        '21d2bf8efdc2ecb23bc43312eca1ed764189abda5e3be08409570d490695c55b';
    expect(checksum.exitCode, 0);
    expect((checksum.stdout as String).trim(), expected);
    expect(provenance['sha256'], expected);
    expect(provenance['source'], 'wire-compaction-provenance.json');
    expect(provenance['publicFixturesOnly'], isTrue);
    expect(publication['publicFixturesOnly'], isTrue);
    expect(publication['factsEdited'], isFalse);
    expect(projection['sha256'], expected);
    expect(projection['bytes'], file.lengthSync());
    final old = jsonDecode(source) as Map<String, dynamic>;
    expect(old['schema_version'], 2);
    expect(
      () => NativeSigningRoundReview.fromNative(
        old,
        expectedBinding: old['review_binding'] as String,
      ),
      throwsFormatException,
    );
    expect(file.readAsStringSync(), source);
  });

  for (final sourceMessage in [false, true]) {
    testWidgets(
      'RTL memo preserves numeric group paint order and exact semantic text sourceMessage=$sourceMessage',
      (tester) async {
        const memo = 'שלום 123 456';
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: Directionality(
                textDirection: TextDirection.rtl,
                child: Scaffold(
                  body: SizedBox(
                    width: 390,
                    child: sourceMessage
                        ? const ReviewMessageRow(value: memo)
                        : const IntentSummaryRow(
                            label: ScreenCopy.memo,
                            value: memo,
                          ),
                  ),
                ),
              ),
            ),
          );
          final field = find.byWidgetPredicate(
            (w) => w is Text && w.semanticsLabel == memo,
          );
          expect(field, findsOneWidget);
          final text = tester.widget<Text>(field).data!;
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: field, matching: find.byType(RichText)),
          );
          final first = paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: text.indexOf('123'),
              extentOffset: text.indexOf('123') + 3,
            ),
          );
          final second = paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: text.indexOf('456'),
              extentOffset: text.indexOf('456') + 3,
            ),
          );
          expect(first.single.left, lessThan(second.single.left));
          expect(tester.widget<Text>(field).semanticsLabel, memo);
          // MergeSemantics embeds the LTR message within the RTL page.
          expect(
            tester.getSemantics(field).label,
            sourceMessage ? 'Memo\n\u202a$memo\u202c' : memo,
          );
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  DetailRow detailRow(WidgetTester tester, String label) => tester.widget(
    find.byWidgetPredicate(
      (widget) => widget is DetailRow && widget.label == label,
    ),
  );
  String headline(WidgetTester tester) =>
      tester.widget<AmountHero>(find.byType(AmountHero)).amount;
  Finder fullAddress(String address) => find.byWidgetPredicate(
    (widget) => widget is VaultChunkedValue && widget.value == address,
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'a multi-recipient transaction keeps every address amount and memo $scale',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'recipients',
          size: scale == 1 ? const Size(390, 844) : const Size(320, 740),
          textScale: scale,
          brightness: Brightness.light,
        ), safeArea: true);
        final source = coinRoundCapture('send');
        final (:round, controller: _, :service) = await pumpProductReview(
          tester,
          source,
        );
        final payments = round.members.single.review.review.payments;
        expect(payments.length, greaterThan(1));
        for (final payment in payments) {
          expect(fullAddress(payment.address), findsOneWidget);
          expect(
            find.text(round.network.amount(payment.amountZat)),
            findsOneWidget,
          );
        }
        expect(find.text(ScreenCopy.memo), findsNWidgets(payments.length));
        expect(
          headline(tester),
          formatReviewZecAmount(round.presentation.headlineZat),
        );
        expect(service.approvals, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a linked round discloses each transaction in place', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: 'linked',
      size: const Size(390, 844),
      textScale: 1,
      brightness: Brightness.light,
    ), safeArea: true);
    final (:round, controller: _, :service) = await pumpProductReview(
      tester,
      coinRoundCapture('linked_tex'),
    );
    for (final (index, member) in round.members.indexed) {
      final disclosure = find.byKey(
        ValueKey('review-transaction-details-${member.ordinal}'),
      );
      final row = find.descendant(
        of: disclosure,
        matching: find.text(
          ScreenCopy.transactionOf(index + 1, round.members.length),
        ),
      );
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<VaultAmountText>(
              find.descendant(
                of: disclosure,
                matching: find.byType(VaultAmountText),
              ),
            )
            .map((amount) => amount.amount),
        contains(member.review.review.feeZat),
      );
      expect(
        tester
            .widgetList<VaultChunkedValue>(
              find.descendant(
                of: disclosure,
                matching: find.byType(VaultChunkedValue),
              ),
            )
            .map((value) => value.value),
        [
          for (final output in member.review.review.outputs)
            if (!round.isIntermediateOutput(member.ordinal, output))
              output.address,
        ],
      );
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
    }
    expect(
      detailRow(tester, 'Total leaving').value,
      round.network.amount(round.totalLeavingZat),
    );
    expect(service.approvals, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('approval progress replaces the slider in the dock $scale', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'progress',
        size: scale == 1 ? const Size(375, 812) : const Size(320, 740),
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      final (controller: _, :round, :service) = await pumpProductReview(
        tester,
        productSpendRound('ordinary'),
      );
      expect(round.isPayment, isTrue);
      final finish = Completer<SharedSpendResponse>();
      service.onFinish = (_, _) => finish.future;
      final before = tester.getRect(find.byType(ReviewApprovalDock));
      await tester.drag(
        find.byKey(const ValueKey('slide-to-approve-knob')),
        const Offset(400, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(SlideToApprove), findsNothing);
      final progress = find.byKey(const ValueKey('review-approval-progress'));
      final caption = find.text(ScreenCopy.signingRequest);
      expect(caption.hitTestable(), findsOneWidget);
      final pill = tester.getRect(progress);
      expect(pill.height, greaterThanOrEqualTo(56));
      expect(pill.contains(tester.getRect(caption).topLeft), isTrue);
      expect(pill.contains(tester.getRect(caption).bottomRight), isTrue);
      final dock = tester.getRect(find.byType(ReviewApprovalDock));
      expect((dock.left, dock.right), (before.left, before.right));
      expect(dock.bottom, before.bottom);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('batch details list every frozen transaction', (tester) async {
    final (:round, controller: _, service: _) = await pumpProductReview(
      tester,
      _syntheticOrdinaryPair().source,
    );
    await openProductReviewDetails(tester);
    expect(find.byType(RoundDetailsScreen), findsOneWidget);
    for (var index = 0; index < round.members.length; index++) {
      expect(
        find.text(
          ScreenCopy.transactionOf(index + 1, round.members.length),
          skipOffstage: false,
        ),
        findsWidgets,
      );
    }
    expect(find.byType(ReviewActionAmount), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('voting presents the frozen delegation and its provenance', (
    tester,
  ) async {
    final fixture = RecordingSharedSpendService(canonicalRound: true);
    final (:round, controller: _, service: _) = await pumpProductReview(
      tester,
      fixture.votingRoundReview('ab' * 32),
    );
    final voting = round.voting!;
    expect(headline(tester), formatReviewZecAmount(voting.delegatedAmountZat));
    expect(fullAddress(voting.hotkeyAddress), findsOneWidget);
    expect(find.text(ScreenCopy.noFundsSent), findsOneWidget);
    expect(find.text(voting.roundName), findsOneWidget);
    expect(find.text('Snapshot height'), findsOneWidget);
    expect(find.textContaining('no expiry'), findsNothing);
    expect(find.text('Raw note amount'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('an exact move stays readable at 320/200 $brightness', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'precise',
        size: const Size(320, 740),
        textScale: 2.0,
        brightness: brightness,
      ), safeArea: true);
      final (:round, controller: _, service: _) = await pumpProductReview(
        tester,
        productSpendRound('migration-full-precision'),
        brightness: brightness,
        vaultName: 'Daily spending vault',
      );
      expect(headline(tester), formatReviewZecAmount(14222500001));
      expect(
        find.textContaining('142.22500001', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('Daily spending vault', skipOffstage: false),
        findsOneWidget,
      );
      await openProductReviewDetails(tester);
      expect(
        tester
            .widgetList<AddressBlock>(
              find.byType(AddressBlock, skipOffstage: false),
            )
            .map((block) => block.address),
        contains(
          round.members.single.review.review.internalOutputs.single.address,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final external in [false, true]) {
    for (final zeroValue in [false, true]) {
      for (final count in [1, 2]) {
        if (external && !zeroValue) continue;
        testWidgets(
          'self payment external=$external zero=$zeroValue members=$count keeps its ownership',
          (tester) async {
            final single = _selfPaymentRound(
              external: external,
              zeroValue: zeroValue,
            );
            final (:round, controller: _, service: _) = await pumpProductReview(
              tester,
              count == 1
                  ? single
                  : repeatIndependentRoundMembers(single, count: count),
            );
            for (final member in round.members) {
              final payment = member.review.review.payments.single;
              expect(payment.amountZat, zeroValue ? 0 : 10000);
              expect(
                payment.role,
                external
                    ? SpendOutputRole.externalPayment
                    : SpendOutputRole.ownedExternalPayment,
              );
            }
            expect(round.hasExternalPayment, external);
            // A move inside the vault says so; a payment shows its recipient.
            expect(
              find.text('Stays in'),
              external ? findsNothing : findsOneWidget,
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets('a zero-value external send stays an external send', (
    tester,
  ) async {
    final fixture = RecordingSharedSpendService(canonicalRound: true);
    final (:round, controller: _, service: _) = await pumpProductReview(
      tester,
      zeroExternalPaymentRoundMembersForDisplay(
        fixture.defaultRoundReview('ab' * 32),
        count: 1,
      ),
    );
    final payment = round.members.single.review.review.payments.single;
    expect(round.hasExternalPayment, isTrue);
    expect(payment.amountZat, 0);
    expect(headline(tester), formatReviewZecAmount(0));
    expect(fullAddress(payment.address), findsOneWidget);
    expect(find.text('Stays in'), findsNothing);
    expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
  });

  for (final path in [
    'sapling-self.json',
    'sapling-consolidation.json',
    'owned-external.json',
    'mixed.json',
  ]) {
    testWidgets('decision Change never repeats a shown recipient ($path)', (
      tester,
    ) async {
      final (:round, controller: _, service: _) = await pumpProductReview(
        tester,
        currentPaymentRound(path),
      );
      final change = find.widgetWithText(DetailRow, ScreenCopy.change);
      final internal = round.members
          .expand((member) => member.review.review.internalOutputs)
          .fold<int>(0, (sum, output) => sum + output.amountZat);
      if (change.evaluate().isEmpty) {
        // Only a move without a separate recipient omits Change.
        expect(round.hasExternalPayment, isFalse, reason: path);
        return;
      }
      expect(internal, greaterThan(0), reason: path);
      final shown = tester
          .widgetList<DetailRow>(find.byType(DetailRow))
          .where((row) => row.label != ScreenCopy.change)
          .map((row) => row.value);
      expect(
        shown,
        isNot(contains(tester.widget<DetailRow>(change).value)),
        reason: path,
      );
    });
  }

  testWidgets(
    'independent review shows recipients and the native aggregate debit',
    (tester) async {
      final (:round, controller: _, service: _) = await pumpProductReview(
        tester,
        currentPaymentRound('owned-transparent.json'),
      );
      for (final member in round.members) {
        for (final output in member.review.review.payments) {
          expect(fullAddress(output.address), findsOneWidget);
        }
      }
      expect(
        detailRow(tester, 'Total leaving').value,
        round.network.amount(round.totalLeavingZat),
      );
      expect(
        find.descendant(
          of: find.byType(VaultCautionCard),
          matching: find.textContaining(
            'Transparent addresses and amounts for this vault and 1 recipient',
          ),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'summary rows keep exact values, reading size and stacking $scale',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'summary',
          size: scale == 1 ? const Size(390, 844) : const Size(320, 740),
          textScale: scale,
          brightness: Brightness.light,
        ));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: const IntentSummaryRow(
                  label: ScreenCopy.networkFee,
                  amountZat: 115000,
                ),
              ),
            ),
          ),
        );
        final label = find.text(ScreenCopy.networkFee);
        final value = find.byType(VaultAmountText);
        expect(tester.widget<VaultAmountText>(value).amount, 115000);
        if (scale == 2) {
          expect(
            tester.getTopLeft(value).dy - tester.getBottomLeft(label).dy,
            closeTo(4, .01),
          );
          expect(tester.getTopLeft(value).dx, tester.getTopLeft(label).dx);
          expect(
            tester.widget<VaultAmountText>(value).textAlign,
            TextAlign.start,
          );
        } else {
          expect(tester.getTopLeft(value).dy, tester.getTopLeft(label).dy);
          expect(
            tester.getTopLeft(value).dx,
            greaterThan(tester.getTopLeft(label).dx),
          );
          expect(
            tester.widget<VaultAmountText>(value).textAlign,
            TextAlign.end,
          );
        }
        const memo =
            'A complete memo remains readable at the selected text size.';
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: IntentSummaryRow(label: ScreenCopy.memo, value: memo),
              ),
            ),
          ),
        );
        final memoLabel = find.text(ScreenCopy.memo);
        final memoValue = find.text(memo);
        expect(memoValue, findsOneWidget);
        expect(tester.widget<Text>(memoLabel).style?.fontSize, 16);
        // Large text uses the existing two-line disclosure preview role.
        expect(
          tester.widget<Text>(memoValue).style?.fontSize,
          scale == 2 ? 16 : 17,
        );
        expect(tester.widget<Text>(memoValue).semanticsLabel, memo);
        if (scale == 2) {
          expect(
            tester.getTopLeft(memoValue).dy -
                tester.getBottomLeft(memoLabel).dy,
            closeTo(4, .01),
          );
          expect(
            tester.getTopLeft(memoValue).dx,
            tester.getTopLeft(memoLabel).dx,
          );
          expect(tester.widget<Text>(memoValue).textAlign, TextAlign.start);
          expect(find.byType(VaultDisclosureRow), findsOneWidget);
          expect(tester.widget<Text>(memoValue).maxLines, 2);
          expect(
            tester.widget<Text>(memoValue).overflow,
            TextOverflow.ellipsis,
          );
          await tester.tap(memoLabel);
          await tester.pumpAndSettle();
          final fullMemo = tester.widget<Text>(find.text(memo));
          expect(fullMemo.data, memo);
          expect(fullMemo.semanticsLabel, memo);
          expect(fullMemo.maxLines, isNull);
          expect(fullMemo.overflow, isNull);
        } else {
          expect(find.byType(VaultDisclosureRow), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final (count, scale) in [(2, 1.0), (3, 1.0), (3, 2.0)]) {
    testWidgets('$count-member shielding keeps its count and warning $scale', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'shielding',
        size: scale == 1 ? const Size(390, 844) : const Size(320, 740),
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      final fixture = RecordingSharedSpendService(canonicalRound: true);
      final (:round, controller: _, service: _) = await pumpProductReview(
        tester,
        shieldingRoundMembersForDisplay(
          fixture.defaultRoundReview('ab' * 32),
          count: count,
        ),
      );
      expect(find.text(ScreenCopy.reviewShielding), findsOneWidget);
      expect(
        headline(tester),
        formatReviewZecAmount(round.shieldedValueIncreaseZat),
      );
      expect(
        find.textContaining(ScreenCopy.transparentAmounts),
        findsOneWidget,
      );
      final label = find.text(ScreenCopy.transactionCount(count));
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: label, matching: find.byType(RichText)),
      );
      final text = paragraph.text.toPlainText();
      final start = text.indexOf('transactions');
      // The longest word stays on one line at the largest supported text.
      expect(
        paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: start,
            extentOffset: start + 'transactions'.length,
          ),
        ),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
