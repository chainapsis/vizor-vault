import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/native_spend_review.dart';
import 'package:vizor_vault/features/signing/review/owned_move_presentation.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/sapling_payment_display_fixtures.dart';

NativeSigningRoundReview decode(Map<String, dynamic> source) =>
    NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets(
    'review identity matches sibling values and Round details alignment',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(service.dispose);
      final round = decode(
        internalMoveRoundMembersForDisplay(
          service.defaultRoundReview('ab' * 32),
          count: 1,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: VaultIdentityScope(
            name: 'Selected vault',
            shortId: 'A3B6 9B12',
            child: Scaffold(
              body: SingleChildScrollView(
                child: SigningIntentReview(
                  amountZat: round.internalOutputZat,
                  action: ScreenCopy.youMove,
                  roundReview: round,
                  accountName: AccountDisplayName.defaultAccount0,
                  walletName: 'Wrong fallback',
                  detailsContent: const Text('Details'),
                  onOpenDetails: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      final name = tester.widget<Text>(find.text('Selected vault'));
      final sibling = tester.widget<Text>(find.text(ScreenCopy.zcashTestnet));
      expect(name.style, sibling.style);
      expect(find.text('A3B6 9B12'), findsOneWidget);
      final stays = tester.widget<DetailRow>(
        find.byWidgetPredicate((w) => w is DetailRow && w.label == 'Stays in'),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RoundDetailsScreen(
            round: round,
            walletName: 'Selected vault',
            onBack: () {},
          ),
        ),
      );
      final reference = tester.widget<DetailRow>(
        find.byWidgetPredicate(
          (w) => w is DetailRow && w.label == ScreenCopy.signingWith,
        ),
      );
      expect(stays.crossAxisAlignment, reference.crossAxisAlignment);
    },
  );
  testWidgets('payment hero omits account caption and ID', (tester) async {
    final service = RecordingSharedSpendService(canonicalRound: true);
    addTearDown(service.dispose);
    final round = decode(service.defaultRoundReview('ab' * 32));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: VaultIdentityScope(
          name: 'Selected vault',
          shortId: 'A3B6 9B12',
          child: Scaffold(
            body: SingleChildScrollView(
              child: SigningIntentReview(
                amountZat: round.paymentOutputZat,
                action: ScreenCopy.youSend,
                roundReview: round,
                accountName: AccountDisplayName.defaultAccount0,
                walletName: 'Selected vault',
                detailsContent: const Text('Details'),
                onOpenDetails: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    final hero = find.bySemanticsIdentifier(VaultSemanticIds.reviewSource);
    expect(hero, findsOneWidget);
    expect(find.text('Selected vault · Zcash testnet'), findsNothing);
    expect(
      find.descendant(of: hero, matching: find.byType(VaultShortId)),
      findsNothing,
    );
    expect(find.text('A3B6 9B12'), findsNothing);
  });
  for (final count in [1, 2]) {
    for (final hidden in [false, true]) {
      testWidgets(
        'owned move $count members hidden=$hidden exposes addresses in one tap',
        (tester) async {
          final service = RecordingSharedSpendService(canonicalRound: true);
          addTearDown(service.dispose);
          final source = internalMoveRoundMembersForDisplay(
            service.defaultRoundReview('ab' * 32),
            count: count,
          );
          final round = decode(source);
          final boundary = GlobalKey();
          final viewport = (
            name: '390-light',
            size: const Size(390, 844),
            textScale: 1.0,
            brightness: Brightness.light,
          );
          configureCaptureViewport(tester, viewport, safeArea: true);
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                theme: buildAppTheme(Brightness.light),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: SingleChildScrollView(
                      child: VaultIdentityScope(
                        name: 'Public vault',
                        shortId: null,
                        child: SigningIntentReview(
                          amountZat: round.internalOutputZat,
                          action: ScreenCopy.youMove,
                          roundReview: round,
                          accountName: AccountDisplayName.defaultAccount0,
                          walletName: 'Public vault',
                          isPassphraseWallet: hidden,
                          detailsContent: const Text('Complete native facts'),
                          onOpenDetails: (facts) => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (context) => count == 1
                                  ? PaymentDetailsScreen(
                                      review:
                                          round.members.single.review.review,
                                      account: 'Public vault',
                                      isPassphraseWallet: hidden,

                                      moveZat: round.internalOutputZat,
                                      kindLabel: ScreenCopy.move,
                                      onBack: () => Navigator.of(context).pop(),
                                    )
                                  : RoundDetailsScreen(
                                      round: round,
                                      walletName: 'Public vault',
                                      isPassphraseWallet: hidden,

                                      onBack: () => Navigator.of(context).pop(),
                                    ),
                            ),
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
          expect(find.byType(PayeeCard), findsNothing);
          expect(find.text('Stays in'), findsOneWidget);
          expect(find.text('Public vault'), findsOneWidget);
          expect(find.text(ScreenCopy.zcashTestnet), findsOneWidget);
          expect(find.text('Network'), findsOneWidget);
          expect(find.text('None'), findsNothing);
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.text('Type'), findsNothing);
          final amounts = [
            for (final m in round.members)
              for (final o in m.review.review.outputs)
                if (o.amountZat > 0) o,
          ];
          expect(find.byType(AddressBlock), findsNothing);
          await tester.ensureVisible(find.text(ScreenCopy.transactionDetails));
          await tester.tap(find.text(ScreenCopy.transactionDetails));
          await tester.pumpAndSettle();
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.text('Public vault'), findsOneWidget);
          expect(find.text('Type'), findsNothing);
          expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
          final addresses = tester
              .widgetList<AddressBlock>(find.byType(AddressBlock))
              .map((w) => w.address)
              .toList();
          for (final output in amounts) {
            expect(addresses, contains(output.address));
          }
          if (count > 1) {
            expect(find.text('Total leaving'), findsNothing);
            expect(find.text('Total fees'), findsNothing);
            expect(find.text(ScreenCopy.offlineChainLimit), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  for (final owned in [false, true]) {
    testWidgets('public transparent recipient owned=$owned keeps its warning', (
      tester,
    ) async {
      final round = decode(
        publicSaplingPaymentReview(owned ? 'owned-transparent' : 'transparent'),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Public vault',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: round.paymentOutputZat,
                  action: ScreenCopy.youSend,
                  roundReview: round,
                  accountName: AccountDisplayName.defaultAccount0,
                  walletName: 'Public vault',
                  detailsContent: const Text('Details'),
                  onOpenDetails: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Stays in'), owned ? findsOneWidget : findsNothing);
      expect(find.byType(PayeeCard), owned ? findsNothing : findsOneWidget);
      expect(find.text(ScreenCopy.publicRecipientCaution), findsOneWidget);
      if (owned) {
        expect(find.text(ScreenCopy.transparent), findsWidgets);
      }
      expect(tester.takeException(), isNull);
    });
  }
  test(
    'external or opaque zero outputs do not qualify for compact presentation',
    () {
      final service = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(service.dispose);
      final ordinary = decode(service.defaultRoundReview('ab' * 32));
      expect(
        reviewProvesOwnedDestinations(
          ordinary.members.map((m) => m.review.review),
        ),
        isFalse,
      );
      expect(reviewProvesOwnedDestinations(const []), isFalse);
      final raw = jsonDecode(
        File('../fixtures/app/vault2084_opaque_native_review.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      // Public display projection: every decoded output is owned, while the
      // native opaque-zero fact still prevents the compact presentation.
      for (final output in raw['outputs'] as List) {
        output['role'] = 'owned_internal';
      }
      raw['external_payment_zat'] = 0;
      raw['external_debit_zat'] = raw['fee_zat'];
      List<int> bytes(String key) {
        final hex = raw[key] as String;
        return [
          for (var i = 0; i < hex.length; i += 2)
            int.parse(hex.substring(i, i + 2), radix: 16),
        ];
      }

      final opaque = NativeSpendReview.decodeJson(
        jsonEncode(raw),
        identity: NativeSpendReviewIdentity(
          requestId: bytes('request_id'),
          requestDigest: bytes('request_digest'),
          accountCommitment: bytes('account_commitment'),
          reviewHash: bytes('review_hash'),
          effectHash: bytes('effect_hash'),
          shieldedSighash: bytes('shielded_sighash'),
        ),
      ).review;
      expect(opaque.opaqueZeroOutputs, isNotEmpty);
      expect(reviewProvesOwnedDestinations([opaque]), isFalse);
    },
  );
  testWidgets(
    'split pool move keeps public-amount warning and a non-empty message',
    (tester) async {
      final raw = jsonDecode(
        File('../fixtures/app/sapling-self-only-native-review.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final source = repeatIndependentRoundMembers(raw, count: 2);
      final output =
          (source['content']['members'][0]['review']['outputs'] as List)
              .cast<Map<String, dynamic>>()
              .firstWhere((o) => (o['amount_zat'] as int) > 0);
      output['memo_hex'] = [
        ...'Public fixture message'.codeUnits,
        ...List<int>.filled(512 - 'Public fixture message'.length, 0),
      ].map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      output['memo_kind'] = 'text';
      final round = decode(source);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Account 0',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: round.internalOutputZat,
                  action: ScreenCopy.youMove,
                  roundReview: round,
                  accountName: AccountDisplayName.defaultAccount0,
                  detailsContent: const Text('Full details'),
                  onOpenDetails: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Stays in'), findsOneWidget);
      expect(find.text(ScreenCopy.saplingToIronwoodPrivacy), findsOneWidget);
      expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
      expect(find.text('Public fixture message'), findsWidgets);
      expect(find.text('Memo'), findsWidgets);
      expect(find.text('None'), findsNothing);
      expect(find.byType(PayeeCard), findsNothing);
    },
  );
  testWidgets('owned mainnet move keeps Network in Details only', (
    tester,
  ) async {
    final source = jsonDecode(
      File('../fixtures/app/output-roles/self-mainnet.native-review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    final round = decode(source);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: VaultIdentityScope(
              name: 'Account 0',
              shortId: null,
              child: SigningIntentReview(
                amountZat: round.paymentOutputZat,
                action: ScreenCopy.youSend,
                roundReview: round,
                accountName: AccountDisplayName.defaultAccount0,
                detailsContent: const Text('Full details'),
                onOpenDetails: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Stays in'), findsOneWidget);
    expect(find.text(ScreenCopy.networkLabel), findsNothing);
    expect(find.text(ScreenCopy.zcashMainnet), findsNothing);
  });
}
