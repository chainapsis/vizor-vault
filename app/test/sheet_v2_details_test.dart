import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

Finder amount(int value) =>
    find.byWidgetPredicate((w) => w is VaultAmountText && w.amount == value);
Finder address(String value) =>
    find.byWidgetPredicate((w) => w is VaultChunkedValue && w.value == value);
Future<void> mount(
  WidgetTester t,
  Widget child,
  CaptureViewport viewport,
) async {
  configureCaptureViewport(t, viewport);
  await t.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(viewport.brightness),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(36, 32, 36, 24),
          child: child,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void noDrawing() {
  for (final type in [
    ReviewActionAmount,
    ReviewRoute,
    ReviewValueBar,
    ReviewStepChips,
    VerifiedValueFlow,
    VaultDetailsRow,
  ]) {
    expect(find.byType(type), findsNothing);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final v in captureViewports) {
    for (final hidden in [false, true]) {
      testWidgets('sheet v2 account alignment ${v.name} hidden=$hidden', (
        t,
      ) async {
        final r = spendReviewFixture('ordinary');
        await mount(
          t,
          SpendReviewDetails(
            review: r,
            outputs: verifiedSpendOutputs(
              r,
              AccountDisplayName.defaultAccount0,
            ),
            singleSendAccountLabel: 'My offline account',
            isPassphraseWallet: hidden,
          ),
          v,
        );
        final row = find.byWidgetPredicate(
          (w) =>
              w is ReviewSheetSummaryRow && w.label == ScreenCopy.signingWith,
        );
        final value = find.byType(ReviewSigningAccountValue);
        expect(
          find.text(hidden ? ModelCopy.account0 : 'My offline account'),
          findsOneWidget,
        );
        if (hidden) expect(find.text('My offline account'), findsNothing);
        if (v.textScale == 1) {
          expect(t.getRect(value).right, closeTo(t.getRect(row).right, .01));
        } else {
          expect(t.getRect(value).left, closeTo(t.getRect(row).left, .01));
          expect(
            t.getTopLeft(value).dy,
            greaterThan(t.getBottomLeft(find.text(ScreenCopy.signingWith)).dy),
          );
        }
        expect(t.takeException(), isNull);
      });
    }
  }
  for (final v in [captureViewports[1], captureViewports[3]]) {
    for (final name in [
      'ordinary',
      'many-recipients',
      'migration-full-precision',
      'migration-ironwood-input',
      'migration-multiple-outputs',
      'dependent',
      'transparent-output',
      'binary-memo',
      'max-no-change',
      'self',
    ]) {
      testWidgets('sheet v2 spend $name ${v.name}', (t) async {
        final r = spendReviewFixture(name);
        await mount(t, SpendReviewBody(review: r), v);
        noDrawing();
        expect(find.text(ScreenCopy.signingWith), findsOneWidget);
        expect(find.text(ModelCopy.account0), findsOneWidget);
        expect(
          find.descendant(
            of: vaultControl(VaultSemanticIds.reviewTotalDebit),
            matching: amount(r.externalDebitZat),
          ),
          findsOneWidget,
        );
        expect(amount(r.feeZat), findsWidgets);
        for (final o in [...r.payments, ...r.internalOutputs]) {
          expect(amount(o.amountZat), findsWidgets);
          expect(address(o.address), findsWidgets);
        }
        expect(
          vaultControl(VaultSemanticIds.reviewFundingDetails),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('review-inputs')), findsOneWidget);
        if (r.internalOutputs.isEmpty) {
          expect(find.text(ScreenCopy.backToYou), findsNothing);
        }
        if (r.payments.isEmpty) {
          expect(find.text(ScreenCopy.toRecipient), findsNothing);
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is ReviewSheetSummaryRow && w.label == ScreenCopy.backToYou,
            ),
            findsOneWidget,
          );
        }
        expect(find.text(ScreenCopy.requestDigest), findsNothing);
        final tech = find.byKey(const ValueKey('review-technical-details'));
        await t.ensureVisible(tech);
        await t.tap(tech);
        await t.pumpAndSettle();
        expect(find.text(ScreenCopy.requestDigest), findsOneWidget);
        expect(find.text(ScreenCopy.effectHash), findsOneWidget);
        for (final o in r.payments) {
          if (o.memo case final m?) {
            expect(
              find.byWidgetPredicate(
                (w) => w is ReviewMemoBytes && w.rawHex == m.hex,
              ),
              findsWidgets,
            );
          }
        }
        if (r.scope case final DependentSpendScope scope) {
          expect(find.text('${scope.scheduledHeight}'), findsWidgets);
          expect(find.text('${scope.targetHeight}'), findsWidgets);
          for (final (i, _) in scope.parentEffectHashes.indexed) {
            expect(
              find.text(ScreenCopy.parentEffectHash(i + 1)),
              findsOneWidget,
            );
          }
        }
        expect(t.takeException(), isNull);
      });
    }
    for (final file in [
      'signing_round_schema2_review',
      'signing_round_owned_transparent_review',
      'signing_round_one_time_mixed_review',
    ]) {
      testWidgets('sheet v2 round $file ${v.name}', (t) async {
        var raw = jsonDecode(
          File('../fixtures/app/$file.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        if (file == 'signing_round_schema2_review') {
          raw = repeatIndependentRoundMembers(raw, count: 2);
        }
        final r = NativeSigningRoundReview.fromNative(
          raw,
          expectedBinding: raw['review_binding'] as String,
        );
        await mount(t, SigningRoundReviewBody(review: r), v);
        noDrawing();
        expect(find.text(ScreenCopy.signingWith), findsOneWidget);
        expect(find.text(ModelCopy.account0), findsOneWidget);
        expect(
          find.descendant(
            of: vaultControl(VaultSemanticIds.reviewTotalDebit),
            matching: amount(r.totalLeavingZat),
          ),
          findsOneWidget,
        );
        for (final m in r.members) {
          for (final o in m.review.review.payments) {
            expect(address(o.address), findsWidgets);
          }
        }
        if (r.members.length > 1) {
          expect(find.text(ScreenCopy.transactionOf(1, 2)), findsOneWidget);
          expect(find.text(ScreenCopy.transactionOf(2, 2)), findsOneWidget);
          expect(
            find.byKey(const ValueKey('round-recipient-1-0')),
            findsOneWidget,
          );
          final n =
              r.members.first.review.review.payments.length +
              r.members.first.review.review.internalOutputs.length;
          expect(
            vaultControl(VaultSemanticIds.reviewOutputAddress(n)),
            findsOneWidget,
          );
        }
        if (r.intermediates.isNotEmpty) {
          final linked = vaultControl(
            VaultSemanticIds.reviewLinkedTransactionDetails,
          );
          await t.ensureVisible(linked);
          await t.tap(linked);
          await t.pumpAndSettle();
          for (final i in r.intermediates) {
            expect(
              find.text(ScreenCopy.fromTransaction(i.parentOrdinal + 1)),
              findsWidgets,
            );
            expect(amount(i.valueZat), findsWidgets);
          }
        }
        expect(t.takeException(), isNull);
      });
    }
    for (final count in [1, 2]) {
      testWidgets('sheet v2 voting $count ${v.name}', (t) async {
        final service = RecordingSharedSpendService(canonicalRound: true);
        final r = NativeSigningRoundReview.fromNative(
          service.votingRoundReview('ab' * 32, memberCount: count),
          expectedBinding: sharedSpendFixtureHandle,
        );
        final voting = r.voting!;
        await mount(
          t,
          SigningRoundReviewBody(review: r, isPassphraseWallet: true),
          v,
        );
        noDrawing();
        expect(find.text(ScreenCopy.signingWith), findsOneWidget);
        expect(find.text(ScreenCopy.votingPower), findsOneWidget);
        expect(amount(voting.delegatedAmountZat), findsWidgets);
        expect(amount(voting.rawAmountZat), findsOneWidget);
        expect(find.text(voting.roundName), findsOneWidget);
        expect(find.text('${voting.snapshotHeight}'), findsOneWidget);
        expect(find.text(ScreenCopy.snapshotFromWallet), findsOneWidget);
        expect(find.text(ScreenCopy.fromWalletApp), findsNothing);
        expect(find.text(ScreenCopy.delegationDetails), findsNothing);
        expect(address(voting.hotkeyAddress), findsOneWidget);
        if (count > 1) {
          for (final (i, m) in voting.members.indexed) {
            expect(find.text(ScreenCopy.qrPart(i + 1, count)), findsOneWidget);
            expect(amount(m.delegatedAmountZat), findsWidgets);
          }
        }
        expect(t.takeException(), isNull);
      });
    }
  }
  for (final v in [captureViewports[1], captureViewports[3]]) {
    testWidgets('sheet v2 shielding existing display projection ${v.name}', (
      t,
    ) async {
      // Same pre-existing public projection as Root's capture. Not native admission.
      final seed = jsonDecode(
        File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final service = RecordingSharedSpendService(
        review: seed,
        canonicalRound: true,
      );
      final source = shieldingRoundForDisplay(
        service.defaultRoundReview('ab' * 32),
      );
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: sharedSpendFixtureHandle,
      );
      final review = round.members.single.review.review;
      expect(review.transparentInputs, isNotEmpty);
      expect(review.payments, isEmpty);
      await mount(t, SigningRoundReviewBody(review: round), v);
      noDrawing();
      expect(find.text(ScreenCopy.toRecipient), findsNothing);
      expect(find.text(ScreenCopy.backToYou), findsOneWidget);
      expect(amount(990000), findsWidgets);
      expect(
        find.descendant(
          of: vaultControl(VaultSemanticIds.reviewTotalDebit),
          matching: amount(round.totalLeavingZat),
        ),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.transparentAmountsDetail), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('sheet v2 removed drawing keys bind visible monetary facts', (
    t,
  ) async {
    final r = spendReviewFixture('ordinary');
    await mount(t, SpendReviewBody(review: r), captureViewports[1]);
    final selected = r.inputs
        .where((i) => i.authorization == SpendInputAuthorization.required)
        .fold<int>(0, (n, i) => n + i.valueZat);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('review-action-amount')),
        matching: amount(r.externalPaymentZat),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('review-headline-number')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey('review-value-bar-$selected')),
        matching: find.text(ScreenCopy.funding),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('review-route-path')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('review-route-source-icon')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('review-route-destination-icon-0')),
      findsOneWidget,
    );
    noDrawing();
  });

  for (final v in captureViewports) {
    testWidgets('sheet v2 independent account value alignment ${v.name}', (
      t,
    ) async {
      for (final hidden in [false, true]) {
        final name = hidden ? 'Vault' : 'My offline account';
        final id = hidden ? '6A6D D350' : 'A3B6 9B12';
        await mount(
          t,
          VaultIdentityScope(
            name: name,
            shortId: id,
            child: ReviewSigningAccountFacts(
              accountLabel: 'My offline account',
              networkLabel: ScreenCopy.zcashTestnet,
              isPassphraseWallet: hidden,
            ),
          ),
          v,
        );
        final value = find.byType(ReviewSigningAccountValue);
        final row = find.byWidgetPredicate(
          (w) => w is VaultFactRow && w.label == ScreenCopy.signingWith,
        );
        if (v.textScale == 1) {
          expect(t.getRect(value).right, closeTo(t.getRect(row).right, .01));
          expect(
            t.getRect(find.text(name)).right,
            closeTo(t.getRect(find.text(id)).right, .01),
          );
        } else {
          expect(t.getRect(value).left, closeTo(t.getRect(row).left, .01));
          expect(
            t.getRect(find.text(name)).left,
            closeTo(t.getRect(find.text(id)).left, .01),
          );
        }
        expect(find.text(name), findsOneWidget);
        expect(find.text(id), findsOneWidget);
        if (hidden) expect(find.text('My offline account'), findsNothing);
        expect(find.text('Hidden vault'), findsNothing);
        expect(t.takeException(), isNull);
      }
    });
  }
  testWidgets('sheet v2 retained legend keys bind output amounts', (t) async {
    final r = spendReviewFixture('multiple-change');
    await mount(t, SpendReviewBody(review: r), captureViewports[1]);
    for (final (i, o) in r.internalOutputs.indexed) {
      expect(
        find.byKey(
          ValueKey(
            'review-legend-swatch-${ScreenCopy.backToYouOf(i + 1, r.internalOutputs.length)}',
          ),
        ),
        findsOneWidget,
      );
      final keyed = t.widget<VaultAmountText>(
        find.byKey(
          ValueKey(
            'review-legend-swatch-${ScreenCopy.backToYouOf(i + 1, r.internalOutputs.length)}',
          ),
        ),
      );
      expect(keyed.amount, o.amountZat);
    }
  });

  testWidgets('sheet v2 complete padded memo', (t) async {
    final r = spendReviewFixture('empty-memo');
    await mount(t, SpendReviewBody(review: r), captureViewports[1]);
    final tech = find.byKey(const ValueKey('review-technical-details'));
    await t.ensureVisible(tech);
    await t.tap(tech);
    await t.pumpAndSettle();
    final all = vaultControl(VaultSemanticIds.reviewOutputMemoExpand(0));
    await t.ensureVisible(all);
    await t.tap(all);
    await t.pumpAndSettle();
    expect(address(r.payments.single.memo!.hex), findsOneWidget);
  });
  testWidgets('sheet v2 independent round shows each recipient amount', (
    t,
  ) async {
    final source = repeatIndependentRoundMembers(
      jsonDecode(
        File('../fixtures/app/signing_round_schema2_review.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>,
      count: 2,
    );
    final round = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );
    await mount(t, SigningRoundReviewBody(review: round), captureViewports[1]);
    expect(find.text(ScreenCopy.signingWith), findsOneWidget);
    for (final member in round.members) {
      final section = find.byKey(
        ValueKey('round-member-${member.globalOrdinal}'),
      );
      for (final payment in member.review.review.payments) {
        expect(
          find.descendant(of: section, matching: amount(payment.amountZat)),
          findsWidgets,
        );
      }
    }
    expect(t.takeException(), isNull);
  });
}
