import 'package:vizor_vault/core/design/widgets/vault_identity.dart';

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/native_spend_review.dart';
import 'package:vizor_vault/core/review/review_format.dart' show formatZat;
import 'package:vizor_vault/core/review/spend_review.dart' show SpendNetwork;

import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';

import 'support/spend_review_fixtures.dart';
import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';

const _root = '../fixtures/app/native_fee_reviews';
const _canvasFinalCapture = bool.fromEnvironment('VAULT_CANVAS_FINAL_CAPTURE');
final _feeCaptureViewports = _canvasFinalCapture
    ? captureViewports
          .where((candidate) => candidate.size == const Size(390, 844))
          .toList(growable: false)
    : captureViewports;

Map<String, dynamic> _source(String name, String file) =>
    jsonDecode(File('$_root/$name/$file').readAsStringSync())
        as Map<String, dynamic>;

List<int> _hex(String value) => [
  for (var index = 0; index < value.length; index += 2)
    int.parse(value.substring(index, index + 2), radix: 16),
];

NativeSpendReview _spend(Map<String, dynamic> value) =>
    NativeSpendReview.decodeJson(
      jsonEncode(value),
      identity: NativeSpendReviewIdentity(
        requestId: _hex(value['request_id'] as String),
        requestDigest: _hex(value['request_digest'] as String),
        accountCommitment: _hex(value['account_commitment'] as String),
        reviewHash: _hex(value['review_hash'] as String),
        effectHash: _hex(value['effect_hash'] as String),
        shieldedSighash: _hex(value['shielded_sighash'] as String),
      ),
    );

NativeSigningRoundReview _round(Map<String, dynamic> value) =>
    NativeSigningRoundReview.fromNative(
      value,
      expectedBinding: sharedSpendFixtureHandle,
    );

// Keep the original fee and terminal change facts. Only the standalone
// spend is a live decoder input. The round is a synthetic display projection.
Map<String, dynamic> _feeRound(String name) {
  final retained = _source(name, 'round-review.json');
  final content = retained['content'] as Map<String, dynamic>;
  final original = (content['members'] as List).single as Map;
  final member = original['review'] as Map<String, dynamic>;
  final round = signingRoundReviewFixture(
    member['request_id'] as String,
    member,
  );
  final projected = round['content'] as Map<String, dynamic>;
  final envelope = (projected['members'] as List).single as Map;
  expect(envelope['ordinal'], original['global_ordinal']);
  envelope['change_index_unusual'] = original['change_index_unusual'];
  round['content'] = {
    ...content,
    'presentation': projected['presentation'],
    'members': [envelope],
  };
  // Start each mutation from a successfully decoded, single-member review.
  expect(_round(round).members, hasLength(1));
  return round;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  // Verify the retained Builder PCZTs and standalone reviews separately
  // from the current presentation envelope.
  final provenance =
      jsonDecode(File('$_root/provenance.json').readAsStringSync()) as List;
  for (final record in provenance.cast<Map<String, dynamic>>()) {
    final name = record['case'] as String;
    test('actual native $name accepts single spend and payment member', () {
      expect(record['fixture_bytes_mutated'], isFalse);
      expect(record['original_pczt_signatures_verified'], isTrue);
      final pczt = File('$_root/$name/signer.pczt').readAsBytesSync();
      expect(pczt.take(4), ascii.encode('PCZT'));

      final direct = _spend(_source(name, 'spend-review.json')).review;
      final retired = _source(name, 'round-review.json');
      expect(
        () => NativeSigningRoundReview.fromNative(
          retired,
          expectedBinding: retired['review_binding'] as String,
        ),
        throwsFormatException,
      );
      final source = _feeRound(name);
      final round = _round(source);
      expect(
        () => _round({...source, 'review_binding': '00' * 32}),
        throwsFormatException,
      );
      final member = round.members.single.review.review;
      for (final review in [direct, member]) {
        expect(review.consensusBranchId, record['branch']);
        expect(review.feeZat, record['fee_zat']);
        expect(review.conventionalFeeZat, record['conventional_fee_zat']);
        expect(review.feeAboveStandard, record['fee_above_standard']);
      }
      expect(round.feeZat, direct.feeZat);
      expect(round.feeAboveStandard, direct.feeAboveStandard);
      if (name.endsWith('-low')) {
        expect(direct.feeZat, lessThan(direct.conventionalFeeZat));
        expect(direct.feeOverpayZat, 0);
        expect(direct.feeAboveStandard, isFalse);
      }
    });
  }

  test('native spend requires a boolean fee flag without a default', () {
    for (final bad in [null, 0, 1, 'false', <Object>[]]) {
      final source = _source('nu7-standard', 'spend-review.json');
      source['fee_above_standard'] = bad;
      expect(() => _spend(source), throwsFormatException);
    }
    final missing = _source('nu7-standard', 'spend-review.json')
      ..remove('fee_above_standard');
    expect(() => _spend(missing), throwsFormatException);
  });

  test(
    'native spend requires a boolean unusual-change flag without a default',
    () {
      for (final bad in [null, 0, 1, 'false', <Object>[]]) {
        final source = _source('nu7-standard', 'spend-review.json');
        source['change_index_unusual'] = bad;
        expect(() => _spend(source), throwsFormatException);
      }
      final missing = _source('nu7-standard', 'spend-review.json')
        ..remove('change_index_unusual');
      expect(() => _spend(missing), throwsFormatException);
    },
  );

  test('native spend requires strict opaque zero-output facts', () {
    final missing = _source('nu7-standard', 'spend-review.json')
      ..remove('opaque_zero_outputs');
    expect(() => _spend(missing), throwsFormatException);
    for (final bad in [null, false, <String, Object>{}, 'orchard']) {
      final source = _source('nu7-standard', 'spend-review.json');
      source['opaque_zero_outputs'] = bad;
      expect(() => _spend(source), throwsFormatException);
    }
  });

  test('payment aggregate requires a boolean fee flag', () {
    for (final bad in [null, 0, 1, 'false']) {
      final source = _feeRound('nu7-standard');
      (source['content'] as Map)['fee_above_standard'] = bad;
      expect(() => _round(source), throwsFormatException);
    }
    final missing = _feeRound('nu7-standard');
    (missing['content'] as Map).remove('fee_above_standard');
    expect(() => _round(missing), throwsFormatException);
  });

  test(
    'payment aggregate uses terminal flags instead of member candidates',
    () {
      final source = _feeRound('nu7-standard');
      final content = source['content'] as Map;
      final member = (content['members'] as List).single as Map;
      final memberReview = member['review'] as Map;
      memberReview['change_index_unusual'] = true;
      member['change_index_unusual'] = false;
      content['change_index_unusual'] = false;
      var parsed = _round(source);
      expect(parsed.members.single.review.review.changeIndexUnusual, isTrue);
      expect(parsed.members.single.changeIndexUnusual, isFalse);
      expect(parsed.changeIndexUnusual, isFalse);

      member['change_index_unusual'] = true;
      content['change_index_unusual'] = true;
      parsed = _round(source);
      expect(parsed.members.single.changeIndexUnusual, isTrue);
      expect(parsed.changeIndexUnusual, isTrue);

      for (final bad in [null, 0, 1, 'false', <Object>[]]) {
        final invalid = _feeRound('nu7-standard');
        (invalid['content'] as Map)['change_index_unusual'] = bad;
        expect(() => _round(invalid), throwsFormatException);
      }
      final missing = _feeRound('nu7-standard');
      (missing['content'] as Map).remove('change_index_unusual');
      expect(() => _round(missing), throwsFormatException);

      final missingMember = _feeRound('nu7-standard');
      final missingEnvelope =
          ((missingMember['content'] as Map)['members'] as List).single as Map;
      missingEnvelope.remove('change_index_unusual');
      expect(() => _round(missingMember), throwsFormatException);
      for (final bad in [null, 0, 1, 'false', <Object>[]]) {
        final invalid = _feeRound('nu7-standard');
        final envelope =
            ((invalid['content'] as Map)['members'] as List).single as Map;
        envelope['change_index_unusual'] = bad;
        expect(() => _round(invalid), throwsFormatException);
      }
    },
  );

  test('payment member requires its native boolean fee flag', () {
    for (final bad in [null, 0, 1, 'false']) {
      final source = _feeRound('nu7-standard');
      final member = ((source['content'] as Map)['members'] as List).single;
      (member['review'] as Map)['fee_above_standard'] = bad;
      expect(() => _round(source), throwsFormatException);
    }
  });

  test('actual NU7 reviews still reject ill-typed branches', () {
    for (final branch in [null, -1, 0x77190ad9.toDouble(), true]) {
      final direct = _source('nu7-standard', 'spend-review.json');
      direct['consensus_branch_id'] = branch;
      expect(() => _spend(direct), throwsFormatException);
      final round = _feeRound('nu7-standard');
      final member = ((round['content'] as Map)['members'] as List).single;
      (member['review'] as Map)['consensus_branch_id'] = branch;
      expect(() => _round(round), throwsFormatException);
    }
  });

  testWidgets('round details omit terminal unusual-change warnings', (
    tester,
  ) async {
    final source = _feeRound('nu7-standard');
    final content = source['content'] as Map;
    final envelope = (content['members'] as List).single as Map;
    final member = envelope['review'] as Map;
    member['change_index_unusual'] = true;
    envelope['change_index_unusual'] = false;
    content['change_index_unusual'] = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SigningRoundReviewBody(review: _round(source)),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ChangeIndexUnusualWarning), findsNothing);

    envelope['change_index_unusual'] = true;
    content['change_index_unusual'] = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SigningRoundReviewBody(review: _round(source)),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ChangeIndexUnusualWarning), findsNothing);
  });

  if (_canvasFinalCapture) {
    for (final viewport in _feeCaptureViewports) {
      testWidgets('captures native unusual-change warning ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final source = _source('nu7-standard', 'spend-review.json');
        source['change_index_unusual'] = true;
        final review = _spend(source).review;
        expect(review.changeIndexUnusual, isTrue);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: RepaintBoundary(
              key: boundary,
              child: Scaffold(
                body: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: SpendReviewDetails(
                      review: review,
                      retainedZat: syntheticRetainedZat(review),
                      outputs: verifiedSpendOutputs(
                        review,
                        AccountDisplayName.defaultAccount0,
                      ),
                      singleSendAccountLabel:
                          AccountDisplayName.defaultAccount0.signingLabel,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ChangeIndexUnusualWarning), findsNothing);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'unusual-change-address-warning',
          viewport: viewport,
          primaryControls: const [],
          evidence: const {
            'producer_case': 'nu7-standard',
            'native_review_flag': 'change_index_unusual=true',
            'rendering_dart_file':
                'app/lib/features/signing/review/spend_review_details.dart',
            'native_request_admission': 'not_run',
            'native_signing': 'not_run',
          },
        );
      });
    }
  }

  for (final viewport in _feeCaptureViewports) {
    for (final isRound in [false, true]) {
      testWidgets(
        'native high-fee warning once below fee ${viewport.name} round=$isRound',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final direct = _spend(_source('nu7-high', 'spend-review.json'))
              .review;
          final round = _round(_feeRound('nu7-high'));
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              home: RepaintBoundary(
                key: boundary,
                child: Scaffold(
                  body: SafeArea(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: VaultIdentityScope(
                        name: 'Vault 1',
                        shortId: null,
                        child: SigningIntentReview(
                          amountZat: direct.externalPaymentZat,
                          action: ScreenCopy.youSend,
                          accountName: AccountDisplayName.defaultAccount0,
                          review: isRound ? null : direct,
                          memberAmounts: syntheticMemberAmounts(
                            isRound ? null : direct,
                          ),
                          roundReview: isRound ? round : null,
                          detailsContent: isRound
                              ? SigningRoundReviewBody(review: round)
                              : SpendReviewBody(
                                  review: direct,
                                  retainedZat: syntheticRetainedZat(direct),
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
          expect(find.byType(NetworkFeeWarning), findsOneWidget);
          expect(find.text(ScreenCopy.feeAboveStandardWarning), findsOneWidget);
          expect(
            tester.getTopLeft(find.byType(NetworkFeeWarning)).dy,
            greaterThanOrEqualTo(
              tester.getBottomLeft(find.text(ScreenCopy.networkFee)).dy,
            ),
          );
          expect(tester.takeException(), isNull);
          if (viewport.textScale > 1) {
            await tester.ensureVisible(find.byType(NetworkFeeWarning));
            await tester.pumpAndSettle();
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: isRound ? 'fee-warning-round' : 'fee-warning-single',
            viewport: viewport,
            primaryControls: const [],
            evidence: const {
              'producer_case': 'nu7-high',
              'capture': 'fee warning visible; large text scrolled to fee',
            },
          );
        },
      );
    }
  }
  for (final name in ['nu7-low', 'nu7-standard']) {
    testWidgets('native $name does not show the fee warning', (tester) async {
      configureCaptureViewport(tester, captureViewports[1], safeArea: true);
      final review = _spend(_source(name, 'spend-review.json')).review;
      await tester.pumpWidget(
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
      await tester.pumpAndSettle();
      expect(find.byType(NetworkFeeWarning), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final surface in ['spend', 'spend-no-summary-fee', 'round']) {
    testWidgets('$surface details omit fee warnings on every surface', (
      tester,
    ) async {
      configureCaptureViewport(tester, captureViewports[1], safeArea: true);
      final spend = _spend(_source('nu7-high', 'spend-review.json')).review;
      final round = _round(
        repeatIndependentRoundMembers(_feeRound('nu7-high'), count: 2),
      );
      final Widget body = switch (surface) {
        'spend' => SpendReviewBody(
          review: spend,
          retainedZat: syntheticRetainedZat(spend),
        ),
        'spend-no-summary-fee' => SpendReviewBody(
          review: spend,
          retainedZat: syntheticRetainedZat(spend),
          showFee: false,
        ),
        _ => SigningRoundReviewBody(review: round),
      };
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(body: SingleChildScrollView(child: body)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NetworkFeeWarning), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  for (final (size, textScale, brightness) in [
    (const Size(390, 844), 1.0, Brightness.light),
    (const Size(390, 844), 1.0, Brightness.dark),
    (const Size(320, 740), 2.0, Brightness.light),
  ]) {
    testWidgets(
      'round discloses batch totals, addresses and memo bytes at $size/$brightness',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final source = repeatIndependentRoundMembers(
          _feeRound('nu7-standard'),
          count: 3,
        );
        final content = source['content'] as Map;
        final members = content['members'] as List;
        final first = jsonDecode(jsonEncode(members.first)) as Map;
        members[0] = first;
        final reviewFields = first['review'] as Map;
        final external = (reviewFields['outputs'] as List)
            .cast<Map>()
            .firstWhere((output) => output['role'] == 'external_payment');
        external['memo_kind'] = 'arbitrary';
        external['memo_hex'] = 'f5${'00' * 511}';
        // The native fixture stays on mainnet even under a testnet signer.
        expect(reviewFields['network'], 'mainnet');
        final round = _round(source);
        expect(round.network, SpendNetwork.mainnet);
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: VaultIdentityScope(
                    name: 'Vault 1',
                    shortId: null,
                    child: SigningIntentReview(
                      amountZat: round.presentation.headlineZat,
                      action: ScreenCopy.youSend,
                      accountName: AccountDisplayName.defaultAccount0,
                      roundReview: round,
                      detailsContent: SigningRoundReviewBody(review: round),
                    ),
                  ),
                ),
              ),
            ),
          );
          expect(find.text(ScreenCopy.transactionCount(3)), findsOneWidget);
          expect(find.text(ScreenCopy.networkFee), findsOneWidget);
          expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
          final headline = find.byType(CurrentReviewActionAmount);
          expect(headline, findsOneWidget);
          expect(
            tester.widget<CurrentReviewActionAmount>(headline).amountZat,
            round.presentation.headlineZat,
          );
          final cards = tester
              .widgetList<VerifiedRecipient>(find.byType(VerifiedRecipient))
              .toList();
          final outputs = round.members
              .expand((member) => member.review.review.payments)
              .toList();
          expect(
            cards.map((card) => card.output.address),
            outputs.map((out) => out.address),
          );
          expect(
            cards.map((card) => card.output.poolLabel),
            everyElement(isNotNull),
          );
          final amounts = tester
              .widgetList<VaultAmountText>(find.byType(VaultAmountText))
              .map((text) => text.amount);
          expect(amounts.where((value) => value == round.feeZat), hasLength(1));
          expect(
            amounts.where((value) => value == round.totalLeavingZat),
            hasLength(1),
          );
          for (final (index, output) in outputs.indexed) {
            final card = find.byType(VerifiedRecipient).at(index);
            expect(card, findsOneWidget);
            expect(
              find.descendant(
                of: card,
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is VaultChunkedValue &&
                      widget.value == output.address,
                ),
              ),
              findsOneWidget,
            );
          }
          final semanticHeadline = tester.getSemantics(
            find.byKey(const ValueKey('review-action-amount')),
          );
          expect(
            semanticHeadline.label,
            contains(
              formatZat(round.presentation.headlineZat, denomination: 'ZEC'),
            ),
          );
          expect(find.text(ScreenCopy.memoDataDetails), findsOneWidget);
          final details = find.text(ScreenCopy.transactionDetails);
          await tester.ensureVisible(details);
          await tester.tap(details);
          await tester.pumpAndSettle();
          final sheet = find.byType(BottomSheet);
          expect(sheet, findsOneWidget);
          expect(
            find.descendant(
              of: sheet,
              matching: find.text(ScreenCopy.transactionOf(1, 3)),
            ),
            findsOneWidget,
          );
          final technical = find
              .descendant(
                of: sheet,
                matching: find.byKey(
                  const ValueKey('review-technical-details'),
                ),
              )
              .first;
          await tester.ensureVisible(technical);
          await tester.tap(technical);
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: sheet,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is ReviewMemoBytes &&
                    widget.rawHex == outputs.first.memo!.hex,
                skipOffstage: false,
              ),
              skipOffstage: false,
            ),
            findsWidgets,
          );
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
