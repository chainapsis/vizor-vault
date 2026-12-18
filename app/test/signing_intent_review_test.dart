import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/disclosure_row.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/synthetic_round_amounts.dart';
import 'support/design_capture.dart';
import 'support/payment_round_test_fixtures.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/vault_icon_finders.dart';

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
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'recipient cards keep all frozen addresses amounts and memos $scale',
      (t) async {
        configureCaptureViewport(t, (
          name: 'recipients',
          size: scale == 1 ? const Size(390, 844) : const Size(320, 740),
          textScale: scale,
          brightness: Brightness.light,
        ), safeArea: true);
        final semantics = t.ensureSemantics();
        try {
          final review = spendReviewFixture('many-recipients');
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: Scaffold(
                body: SafeArea(
                  child: SingleChildScrollView(
                    child: VaultIdentityScope(
                      name: 'Vault 1',
                      shortId: null,
                      child: SigningIntentReview(
                        amountZat: review.externalPaymentZat,
                        action: ScreenCopy.youSend,
                        accountName: AccountDisplayName.defaultAccount0,
                        review: review,
                        memberAmounts: syntheticMemberAmounts(review),
                        detailsContent: SpendReviewBody(
                          review: review,
                          retainedZat: syntheticRetainedZat(review),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          final last = find.byKey(
            ValueKey('verified-recipient-card-${review.payments.length - 1}'),
          );
          expect(
            find.byType(VerifiedRecipient),
            findsNWidgets(review.payments.length),
          );
          expect(
            t.widget<VaultIcon>(findVaultIcon(VaultGlyph.people)).color,
            const Color(0xFFA83861),
          );
          for (final (i, output) in review.payments.indexed) {
            final card = find.byKey(ValueKey('verified-recipient-card-$i'));
            expect(
              find.bySemanticsIdentifier(
                VaultSemanticIds.reviewOutputSummary(i),
              ),
              findsOneWidget,
            );
            expect(
              find.bySemanticsIdentifier(VaultSemanticIds.reviewOutputPool(i)),
              findsOneWidget,
            );

            expect(
              find.descendant(
                of: card,
                matching: find.byWidgetPredicate(
                  (w) => w is VaultChunkedValue && w.value == output.address,
                ),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: card,
                matching: find.byWidgetPredicate(
                  (w) => w is VaultAmountText && w.amount == output.amountZat,
                ),
              ),
              findsOneWidget,
            );
            if (output.memo?.decodedText case final memo?) {
              expect(
                find.descendant(of: card, matching: find.text(memo)),
                findsOneWidget,
              );
            }
            final details = find.byKey(ValueKey('review-recipient-details-$i'));
            final detailsAction = find.descendant(
              of: details,
              matching: find.text(ScreenCopy.details),
            );
            await t.ensureVisible(detailsAction);
            await t.tap(detailsAction);
            await t.pumpAndSettle();
            expect(
              find.descendant(
                of: details,
                matching: find.text(ScreenCopy.recipientPool),
              ),
              findsOneWidget,
            );
            expect(
              find.byKey(ValueKey('verified-recipient-card-$i')),
              findsOneWidget,
            );
            await t.ensureVisible(detailsAction);
            await t.tap(detailsAction);
            await t.pumpAndSettle();
            expect(
              find.descendant(
                of: details,
                matching: find.text(ScreenCopy.recipientPool),
              ),
              findsNothing,
            );
          }
          expect(
            t.getRect(last).bottom,
            lessThan(t.getRect(find.text(ScreenCopy.networkFee)).top),
          );
          expect(find.text('Memo 1'), findsNothing);
          expect(
            find.bySemanticsIdentifier(VaultSemanticIds.reviewApprove),
            findsNothing,
          );
          expect(t.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
  testWidgets(
    'batch details start with transaction facts and retain main review facts',
    (tester) async {
      final synthetic = _syntheticOrdinaryPair();
      final source = synthetic.source;
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: synthetic.binding,
      );
      final accountName = AccountDisplayName.fromLocalInput('Daily spending');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: (accountName).customLabel!,
                shortId: null,
                child: SigningIntentReview(
                  amountZat: review.presentation.headlineZat,
                  action: ScreenCopy.youSend,
                  accountName: accountName,
                  roundReview: review,
                  detailsContent: SigningRoundReviewBody(
                    review: review,
                    showSigningAccount: true,
                    accountName: accountName,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(
        find.byType(VerifiedRecipient),
        findsNWidgets(review.members.length),
      );
      final addresses = tester
          .widgetList<VerifiedRecipient>(find.byType(VerifiedRecipient))
          .map((card) => card.output.address);
      expect(
        addresses,
        review.members.expand(
          (member) =>
              member.review.review.payments.map((payment) => payment.address),
        ),
      );
      expect(
        tester
            .widgetList<VaultAmountText>(find.byType(VaultAmountText))
            .map((amount) => amount.amount),
        containsAll([review.feeZat, review.totalLeavingZat]),
      );

      for (final member in review.members) {
        final disclosure = find.byKey(
          ValueKey('review-transaction-details-${member.ordinal}'),
        );
        final row = find.descendant(
          of: disclosure,
          matching: find.text(
            ScreenCopy.transactionOf(
              review.members.indexOf(member) + 1,
              review.members.length,
            ),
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
          find.descendant(
            of: disclosure,
            matching: find.byType(VaultChunkedValue),
          ),
          findsWidgets,
        );
        expect(find.byType(BottomSheet), findsNothing);
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
      }

      await tester.ensureVisible(find.text(ScreenCopy.transactionDetails));
      await tester.tap(find.text(ScreenCopy.transactionDetails));
      await tester.pumpAndSettle();

      final sheet = find.byType(BottomSheet);
      expect(sheet, findsOneWidget);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text(
            ScreenCopy.transactionOf(1, review.members.length),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sheet, matching: find.byType(ReviewActionAmount)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: sheet,
          matching: find.byType(CurrentReviewActionAmount),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: sheet, matching: find.byType(VerifiedRecipient)),
        findsNothing,
      );
      expect(
        find.descendant(of: sheet, matching: find.text(ScreenCopy.networkFee)),
        findsNWidgets(1 + review.members.length),
      );
      for (final member in review.members) {
        final section = find.byKey(ValueKey('round-member-${member.ordinal}'));
        expect(section, findsOneWidget);
        final amounts = tester
            .widgetList<VaultAmountText>(
              find.descendant(
                of: section,
                matching: find.byType(VaultAmountText),
              ),
            )
            .map((text) => text.amount);
        expect(
          amounts,
          containsAll(
            member.review.review.payments.map((payment) => payment.amountZat),
          ),
        );
      }
      expect(
        find.descendant(of: sheet, matching: find.text(ScreenCopy.signingWith)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.descendant(
            of: sheet,
            matching: find.byKey(const ValueKey('verified-value-source')),
          ),
          matching: find.text('Daily spending'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'voting presents the frozen delegation and its snapshot provenance',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      final source = service.votingRoundReview('ab' * 32);
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      final voting = round.voting!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Vault 1',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: voting.delegatedAmountZat,
                  action: ScreenCopy.youDelegate,
                  accountName: AccountDisplayName.defaultAccount0,
                  roundReview: round,
                  detailsContent: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text(ScreenCopy.votingPower), findsOneWidget);
      expect(find.text(ScreenCopy.noExpiry), findsNothing);
      expect(find.textContaining('no expiry'), findsNothing);
      expect(find.text(ScreenCopy.delegationRecipientLabel), findsOneWidget);
      expect(
        tester.widget<VaultChunkedValue>(find.byType(VaultChunkedValue)).value,
        voting.hotkeyAddress,
      );
      expect(find.text(ScreenCopy.noFundsSent), findsOneWidget);
      expect(find.text(voting.roundName), findsOneWidget);
      expect(find.text('${voting.snapshotHeight}'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(ScreenCopy.snapshotHeight)).dy -
            tester.getTopLeft(find.text(ScreenCopy.votingRoundLabel)).dy,
        greaterThanOrEqualTo(49),
      );
      final votingFacts = find
          .ancestor(
            of: find.text(ScreenCopy.votingRoundLabel),
            matching: find.byType(VaultSurface),
          )
          .first;
      expect(
        find.descendant(of: votingFacts, matching: find.byType(Divider)),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(find.text(voting.roundName)).style!.fontWeight,
        FontWeight.w400,
      );
      expect(
        tester
            .widget<Text>(find.text('${voting.snapshotHeight}'))
            .style!
            .fontWeight,
        FontWeight.w400,
      );
      expect(
        tester.widget<VaultIcon>(findVaultIcon(VaultGlyph.shield)).color,
        const Color(0xFFA83861),
      );
      expect(find.text(ScreenCopy.snapshotFromWallet), findsOneWidget);
      expect(find.text('Raw note amount'), findsNothing);
      expect(tester.takeException(), isNull);
      await service.dispose();
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'exact move and full local alias remain available at 320/200 $brightness',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'precise',
          size: const Size(320, 740),
          textScale: 2.0,
          brightness: brightness,
        ), safeArea: true);
        final review = spendReviewFixture('migration-full-precision');
        final alias = AccountDisplayName.fromLocalInput('Daily spending vault');
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: SingleChildScrollView(
                child: VaultIdentityScope(
                  name: (alias).customLabel!,
                  shortId: null,
                  child: SigningIntentReview(
                    amountZat: 14222500001,
                    action: ScreenCopy.youMove,
                    review: review,
                    memberAmounts: syntheticMemberAmounts(review),
                    accountName: alias,
                    detailsContent: SpendReviewBody(
                      review: review,
                      retainedZat: syntheticRetainedZat(review),
                      accountName: alias,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text(ScreenCopy.youMove), findsOneWidget);
        expect(
          find.textContaining('142.22500001', findRichText: true),
          findsOneWidget,
        );
        final from = tester.widget<Text>(
          find.byKey(const ValueKey('intent-from-alias')),
        );
        expect(from.maxLines, isNull);
        expect(from.textSpan!.toPlainText(), 'From ${alias.customLabel}');
        expect(
          tester
              .widgetList<VaultChunkedValue>(find.byType(VaultChunkedValue))
              .map((value) => value.value),
          contains(review.internalOutputs.single.address),
        );
        await tester.ensureVisible(find.text(ScreenCopy.transactionDetails));
        await tester.tap(find.text(ScreenCopy.transactionDetails));
        await tester.pumpAndSettle();
        final accountName = find.widgetWithText(
          VaultFactRow,
          ScreenCopy.accountNameTitle,
        );
        expect(
          find.descendant(
            of: accountName,
            matching: find.text(alias.customLabel!),
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                (widget.data ?? widget.textSpan?.toPlainText() ?? '')
                        .replaceAll('\u00a0', ' ') ==
                    'Account 0',
          ),
          findsWidgets,
        );
        expect(find.text('Funding'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'single zero-value external recipient stays visible and external',
    (tester) async {
      final source = _selfPaymentRound(external: true, zeroValue: true);
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      ).members.single.review.review;
      final payment = review.payments.single;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Vault 1',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: review.externalPaymentZat,
                  action: ScreenCopy.youSend,
                  review: review,
                  memberAmounts: syntheticMemberAmounts(review),
                  accountName: AccountDisplayName.defaultAccount0,
                  detailsContent: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );

      expect(payment.role, SpendOutputRole.externalPayment);
      expect(payment.amountZat, 0);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is VaultChunkedValue && widget.value == payment.address,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is CurrentReviewActionAmount && widget.amountZat == 0,
        ),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.privateIntent), findsOneWidget);
      expect(find.text(ScreenCopy.staysInWallet), findsNothing);
    },
  );

  testWidgets(
    'single owned-external recipient stays in wallet at positive and zero values',
    (tester) async {
      for (final zeroValue in [false, true]) {
        final source = _selfPaymentRound(external: false, zeroValue: zeroValue);
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        );
        final review = round.members.single.review.review;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: SingleChildScrollView(
                child: VaultIdentityScope(
                  name: 'Vault 1',
                  shortId: null,
                  child: SigningIntentReview(
                    amountZat: review.externalPaymentZat,
                    action: ScreenCopy.youSend,
                    review: review,
                    memberAmounts: syntheticMemberAmounts(review),
                    accountName: AccountDisplayName.defaultAccount0,
                    detailsContent: const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(
          review.payments.single.role,
          SpendOutputRole.ownedExternalPayment,
        );
        expect(review.payments.single.amountZat, zeroValue ? 0 : 10000);
        expect(
          round.members.single.amounts.destinationZat,
          zeroValue ? 0 : 10000,
        );
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is CurrentReviewActionAmount &&
                widget.amountZat == (zeroValue ? 0 : 10000),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            zeroValue ? ScreenCopy.staysInWallet : ScreenCopy.crossPoolAmounts,
          ),
          findsWidgets,
        );
        if (zeroValue) {
          expect(
            find.textContaining(ScreenCopy.crossPoolAmounts),
            findsNothing,
          );
        }
        expect(find.text(ScreenCopy.privateIntent), findsNothing);
      }
    },
  );

  testWidgets(
    'zero-value external round recipient is visible and is not called internal',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(service.dispose);
      final source = service.roundReview('ab' * 32);
      final content = source['content'] as Map<String, dynamic>;
      final member =
          (content['members'] as List).single as Map<String, dynamic>;
      final review = member['review'] as Map<String, dynamic>;
      final outputs = (review['outputs'] as List).cast<Map<String, dynamic>>();
      final external = outputs.singleWhere(
        (output) => output['role'] == 'external_payment',
      );
      final retained = outputs.singleWhere(
        (output) => output['role'] == 'owned_internal',
      );
      final originalAmount = external['amount_zat'] as int;
      final externalAddress = external['address'] as String;
      external['amount_zat'] = 0;
      retained['amount_zat'] = (retained['amount_zat'] as int) + originalAmount;
      review['external_payment_zat'] = 0;
      review['external_debit_zat'] = review['fee_zat'];
      final aggregate = (content['pools'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((pool) => pool['pool'] == external['pool']);
      aggregate['external_output_zat'] = 0;
      aggregate['owned_output_zat'] =
          (aggregate['owned_output_zat'] as int) + originalAmount;
      aggregate['net_zat'] = review['fee_zat'].toString();
      content['total_leaving_zat'] = review['fee_zat'];
      withSyntheticRoundAmounts(source);
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: sharedSpendFixtureHandle,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Vault 1',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: round.externalOutgoingZat,
                  action: ScreenCopy.youSend,
                  roundReview: round,
                  accountName: AccountDisplayName.defaultAccount0,
                  detailsContent: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );

      expect(round.members.single.review.review.payments.single.amountZat, 0);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is VaultChunkedValue && widget.value == externalAddress,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is CurrentReviewActionAmount && widget.amountZat == 0,
        ),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.privateIntent), findsOneWidget);
      expect(find.text(ScreenCopy.staysInWallet), findsNothing);
      expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
    },
  );

  testWidgets(
    'round members with owned-external recipients stay in wallet at positive and zero values',
    (tester) async {
      for (final zeroValue in [false, true]) {
        final repeated = repeatIndependentRoundMembers(
          _selfPaymentRound(external: false, zeroValue: zeroValue),
          count: 2,
        );
        final round = NativeSigningRoundReview.fromNative(
          repeated,
          expectedBinding: repeated['review_binding'] as String,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: SingleChildScrollView(
                child: VaultIdentityScope(
                  name: 'Vault 1',
                  shortId: null,
                  child: SigningIntentReview(
                    amountZat: round.externalOutgoingZat,
                    action: ScreenCopy.youSend,
                    roundReview: round,
                    accountName: AccountDisplayName.defaultAccount0,
                    detailsContent: const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(
          round.members.every(
            (member) =>
                member.review.review.payments.single.role ==
                SpendOutputRole.ownedExternalPayment,
          ),
          isTrue,
        );
        expect(
          round.members.every(
            (member) =>
                member.review.review.payments.single.amountZat ==
                (zeroValue ? 0 : 10000),
          ),
          isTrue,
        );
        expect(
          find.textContaining(
            zeroValue ? ScreenCopy.staysInWallet : ScreenCopy.crossPoolAmounts,
          ),
          findsWidgets,
        );
        if (zeroValue) {
          expect(
            find.textContaining(ScreenCopy.crossPoolAmounts),
            findsNothing,
          );
        }
        expect(find.text(ScreenCopy.privateIntent), findsNothing);
      }
    },
  );

  for (final path in [
    'sapling-self.json',
    'sapling-consolidation.json',
    'owned-external.json',
    'mixed.json',
  ]) {
    testWidgets('decision Change never repeats a shown recipient ($path)', (
      tester,
    ) async {
      final source = currentPaymentRound(path);
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Vault 1',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: round.externalOutgoingZat,
                  action: ScreenCopy.youSend,
                  roundReview: round,
                  accountName: AccountDisplayName.defaultAccount0,
                  detailsContent: SigningRoundReviewBody(review: round),
                  onOpenDetails: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      final change = find.widgetWithText(DetailRow, ScreenCopy.change);
      if (change.evaluate().isEmpty) return;
      final shown = tester
          .widgetList<DetailRow>(
            find.descendant(
              of: find.byType(SigningIntentReview),
              matching: find.byType(DetailRow),
            ),
          )
          .where((row) => row.label != ScreenCopy.change)
          .map((row) => row.value)
          .toSet();
      final changeValue = tester.widget<DetailRow>(change).value;
      final internal = round.members
          .expand((member) => member.review.review.internalOutputs)
          .fold<int>(0, (sum, output) => sum + output.amountZat);
      expect(
        internal,
        greaterThan(0),
        reason: 'A Change row needs owned internal change',
      );
      expect(shown, isNot(contains(changeValue)), reason: path);
    });
  }

  testWidgets(
    'independent review shows recipients and the native aggregate debit',
    (tester) async {
      final source = currentPaymentRound('owned-transparent.json');
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Vault 1',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: round.externalOutgoingZat,
                  action: ScreenCopy.youSend,
                  roundReview: round,
                  accountName: AccountDisplayName.defaultAccount0,
                  detailsContent: SigningRoundReviewBody(review: round),
                ),
              ),
            ),
          ),
        ),
      );
      final visible = tester
          .widgetList<VaultChunkedValue>(find.byType(VaultChunkedValue))
          .map((value) => value.value)
          .toList();
      for (final member in round.members) {
        for (final output in member.review.review.payments) {
          final intermediate = round.intermediates.any(
            (link) =>
                link.parentOrdinal == member.ordinal &&
                link.pool == output.pool &&
                link.actionIndex == output.actionIndex,
          );
          if (!intermediate) expect(visible, contains(output.address));
        }
      }
      expect(
        tester
            .widgetList<VaultAmountText>(find.byType(VaultAmountText))
            .map((amount) => amount.amount),
        contains(round.totalLeavingZat),
      );
      expect(
        find.textContaining(
          'Transparent addresses and amounts for this vault and 1 recipient',
        ),
        findsOneWidget,
      );
      expect(find.byType(VaultCautionCard), findsOneWidget);
      expect(
        tester
            .widget<VaultIcon>(
              find.descendant(
                of: find.byType(VaultCautionCard),
                matching: find.byType(VaultIcon),
              ),
            )
            .color,
        const Color(0xFF845B15),
      );
      final hero = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('review-headline-number')),
          matching: find.byType(Text),
        ),
      );
      final amountSpan = hero.textSpan! as TextSpan;
      final unitSpan = amountSpan.children!.last as TextSpan;
      expect(unitSpan.style!.color, amountSpan.style!.color);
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
  for (final brightness in Brightness.values) {
    testWidgets(
      'delegation uses the no-funds result note and shared navigation $brightness',
      (tester) async {
        final service = RecordingSharedSpendService(canonicalRound: true);
        addTearDown(service.dispose);
        final source = service.votingRoundReview('ab' * 32);
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        );
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: VaultIdentityScope(
                    name: 'Vault 1',
                    shortId: null,
                    child: SigningIntentReview(
                      amountZat: round.voting!.delegatedAmountZat,
                      action: ScreenCopy.youDelegate,
                      accountName: AccountDisplayName.defaultAccount0,
                      roundReview: round,
                      detailsContent: const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          );
          final notice = find.text(ScreenCopy.noFundsSent);
          final text = tester.widget<Text>(notice);
          final heading = Theme.of(tester.element(notice))
              .colorScheme
              .onSurface;
          expect(text.style!.color, heading);
          expect(text.style!.fontSize, 16);
          expect(text.style!.height, 22 / 16);
          expect(tester.getSemantics(notice).label, ScreenCopy.noFundsSent);
          final note = find.ancestor(of: notice, matching: find.byType(Note));
          expect(tester.widget<Note>(note).tone, NoteTone.ok);
          final icon = find.descendant(
            of: note,
            matching: find.byIcon(VaultIcons.okLine),
          );
          expect(tester.widget<Icon>(icon).size, 20);
          final row = tester.widget<VaultDetailsRow>(
            find.widgetWithText(VaultDetailsRow, ScreenCopy.delegationDetails),
          );
          final navigationText = tester.widget<Text>(
            find.text(ScreenCopy.delegationDetails),
          );
          expect(navigationText.style!.fontSize, 16);
          expect(navigationText.style!.height, 22 / 16);
          expect(navigationText.style!.fontWeight, FontWeight.w500);
          expect(row.reviewNavigation, isTrue);
          expect(row.leading, isA<VaultIcon>());
          expect((row.leading! as VaultIcon).glyph, VaultGlyph.list);
          expect(
            row.semanticsIdentifier,
            VaultSemanticIds.reviewDelegationDetails,
          );
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
  for (final scale in [1.0, 2.0]) {
    for (final passphrase in [false, true]) {
      testWidgets(
        'from context preserves testnet with long alias and badge $scale $passphrase',
        (tester) async {
          configureCaptureViewport(tester, (
            name: 'from',
            size: scale == 1 ? const Size(390, 844) : const Size(320, 740),
            textScale: scale,
            brightness: Brightness.light,
          ));
          final review = spendReviewFixture('migration-full-precision');
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: VaultIdentityScope(
                    name: passphrase
                        ? 'Vault 1'
                        : (AccountDisplayName.fromLocalInput(
                            'Daily spending vault',
                          )).customLabel!,
                    shortId: null,
                    child: SigningIntentReview(
                      amountZat: 14222500001,
                      action: ScreenCopy.youMove,
                      review: review,
                      memberAmounts: syntheticMemberAmounts(review),
                      accountName: AccountDisplayName.fromLocalInput(
                        'Daily spending vault',
                      ),
                      isPassphraseWallet: passphrase,
                      detailsContent: const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          );
          final from = find.byKey(const ValueKey('intent-from-alias'));
          final network = find.text(' · ${ScreenCopy.zcashTestnet}');
          expect(network, findsOneWidget);
          final source = find.byKey(const ValueKey('verified-value-source'));
          expect(
            find.descendant(of: source, matching: network),
            findsOneWidget,
          );
          expect(tester.widget<Text>(from).maxLines, isNull);
          if (passphrase) {
            expect(find.text('Vault'), findsNothing);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final count in [2, 3]) {
    testWidgets(
      '$count-member shielding keeps aggregate intent and public-input privacy',
      (tester) async {
        final service = RecordingSharedSpendService(canonicalRound: true);
        addTearDown(service.dispose);
        final source = shieldingRoundMembersForDisplay(
          service.defaultRoundReview('ab' * 32),
          count: count,
        );
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: SingleChildScrollView(
                child: VaultIdentityScope(
                  name: 'Vault 1',
                  shortId: null,
                  child: SigningIntentReview(
                    amountZat: round.shieldedValueIncreaseZat,
                    action: ScreenCopy.youShield,
                    roundReview: round,
                    accountName: AccountDisplayName.defaultAccount0,
                    detailsContent: const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(find.text(ScreenCopy.youShield), findsOneWidget);
        expect(find.text(ScreenCopy.transactionCount(count)), findsOneWidget);
        expect(
          find.textContaining(ScreenCopy.transparentAmounts),
          findsOneWidget,
        );
        expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
      },
    );
  }

  testWidgets(
    'multi-member transaction count keeps its longest word intact at 320/200',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        const viewport = (
          name: '320-200-light',
          size: Size(320, 740),
          textScale: 2.0,
          brightness: Brightness.light,
        );
        configureCaptureViewport(tester, viewport);
        final service = RecordingSharedSpendService(canonicalRound: true);
        addTearDown(service.dispose);
        final source = shieldingRoundMembersForDisplay(
          service.defaultRoundReview('ab' * 32),
          count: 3,
        );
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        );
        final label = ScreenCopy.transactionCount(round.members.length);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: SingleChildScrollView(
                child: VaultIdentityScope(
                  name: 'Vault 1',
                  shortId: null,
                  child: SigningIntentReview(
                    amountZat: round.shieldedValueIncreaseZat,
                    action: ScreenCopy.youShield,
                    roundReview: round,
                    accountName: AccountDisplayName.defaultAccount0,
                    detailsContent: const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        );

        final countText = find.text(label);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: countText, matching: find.byType(RichText)),
        );
        final plainText = paragraph.text.toPlainText();
        final wordStart = plainText.indexOf('transactions');
        expect(wordStart, greaterThanOrEqualTo(0));
        final wordBoxes = paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: wordStart,
            extentOffset: wordStart + 'transactions'.length,
          ),
        );

        expect(wordBoxes, hasLength(1));
        // Selection bounds include half the negative tracking at both edges.
        // Keep this subpixel allowance separate from the one-line word check.
        expect(wordBoxes.single.left, greaterThanOrEqualTo(-.5));
        expect(
          wordBoxes.single.right,
          lessThanOrEqualTo(paragraph.size.width + .5),
        );
        expect(MediaQuery.textScalerOf(tester.element(countText)).scale(1), 2);
        // The source card merges its text into one accessibility node.
        expect(
          tester.getSemantics(countText).label,
          contains(RegExp('${round.members.length}\\s+transactions')),
        );
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('zero-value external round remains an external send', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(canonicalRound: true);
    addTearDown(service.dispose);
    final source = zeroExternalPaymentRoundMembersForDisplay(
      service.defaultRoundReview('ab' * 32),
      count: 2,
    );
    final round = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: VaultIdentityScope(
              name: 'Vault 1',
              shortId: null,
              child: SigningIntentReview(
                amountZat: round.externalOutgoingZat,
                action: ScreenCopy.youSend,
                roundReview: round,
                accountName: AccountDisplayName.defaultAccount0,
                detailsContent: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    );

    expect(round.hasExternalPayment, isTrue);
    expect(find.text(ScreenCopy.youSend), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is CurrentReviewActionAmount && widget.amountZat == 0,
      ),
      findsOneWidget,
    );
    expect(find.text(ScreenCopy.privateIntent), findsOneWidget);
    expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
  });
}
