import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_signing_round_review.dart';
import 'package:vault/data/native_spend_review.dart';
import 'package:vault/data/review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/independent_batch_review_body.dart';
import 'package:vault/ui/review_route.dart';
import 'package:vault/ui/signing_intent_review.dart';
import 'package:vault/ui/spend_review_body.dart';
import 'package:vault/ui/spend_review_details.dart';

import 'support/design_capture.dart';
import 'support/independent_batch_fakes.dart';
import 'support/signing_round_display_fixtures.dart';

const _root = 'test/fixtures/native_fee_reviews';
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
      expectedBinding: value['review_binding'] as String,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  // Unmodified Builder PCZTs and native owner/serializer outputs. The producer
  // verifies signatures against the original PCZTs; these adapter tests verify
  // presentation acceptance, not native cryptography or physical custody.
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
      final round = _round(_source(name, 'round-review.json'));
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

  test('payment aggregate requires the exact any-member boolean', () {
    for (final bad in [null, 0, 1, 'false', true]) {
      final source = _source('nu7-standard', 'round-review.json');
      (source['content'] as Map)['fee_above_standard'] = bad;
      expect(() => _round(source), throwsFormatException);
    }
    final missing = _source('nu7-standard', 'round-review.json');
    (missing['content'] as Map).remove('fee_above_standard');
    expect(() => _round(missing), throwsFormatException);
    final masked = _source('nu7-high', 'round-review.json');
    (masked['content'] as Map)['fee_above_standard'] = false;
    expect(() => _round(masked), throwsFormatException);
  });

  test(
    'payment aggregate uses terminal flags instead of member candidates',
    () {
      final source = _source('nu7-standard', 'round-review.json');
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

      member['change_index_unusual'] = false;
      expect(() => _round(source), throwsFormatException);

      for (final bad in [null, 0, 1, 'false', <Object>[]]) {
        final invalid = _source('nu7-standard', 'round-review.json');
        (invalid['content'] as Map)['change_index_unusual'] = bad;
        expect(() => _round(invalid), throwsFormatException);
      }
      final missing = _source('nu7-standard', 'round-review.json');
      (missing['content'] as Map).remove('change_index_unusual');
      expect(() => _round(missing), throwsFormatException);

      final missingMember = _source('nu7-standard', 'round-review.json');
      final missingEnvelope =
          ((missingMember['content'] as Map)['members'] as List).single as Map;
      missingEnvelope.remove('change_index_unusual');
      expect(() => _round(missingMember), throwsFormatException);
      for (final bad in [null, 0, 1, 'false', <Object>[]]) {
        final invalid = _source('nu7-standard', 'round-review.json');
        final envelope =
            ((invalid['content'] as Map)['members'] as List).single as Map;
        envelope['change_index_unusual'] = bad;
        expect(() => _round(invalid), throwsFormatException);
      }
    },
  );

  test('payment member requires its native boolean fee flag', () {
    for (final bad in [null, 0, 1, 'false']) {
      final source = _source('nu7-standard', 'round-review.json');
      final member = ((source['content'] as Map)['members'] as List).single;
      (member['review'] as Map)['fee_above_standard'] = bad;
      expect(() => _round(source), throwsFormatException);
    }
  });

  test('actual NU7 reviews still reject unknown and ill-typed branches', () {
    for (final branch in [
      null,
      0,
      -1,
      0xffffffff,
      0x77190ad9.toDouble(),
      true,
    ]) {
      final direct = _source('nu7-standard', 'spend-review.json');
      direct['consensus_branch_id'] = branch;
      expect(() => _spend(direct), throwsFormatException);
      final round = _source('nu7-standard', 'round-review.json');
      final member = ((round['content'] as Map)['members'] as List).single;
      (member['review'] as Map)['consensus_branch_id'] = branch;
      expect(() => _round(round), throwsFormatException);
    }
  });

  testWidgets('round details use terminal unusual-change context only', (
    tester,
  ) async {
    final source = _source('nu7-standard', 'round-review.json');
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
    expect(find.byType(ChangeIndexUnusualWarning), findsOneWidget);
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
        expect(find.byType(ChangeIndexUnusualWarning), findsOneWidget);
        await tester.ensureVisible(find.byType(ChangeIndexUnusualWarning));
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'unusual-change-address-warning',
          viewport: viewport,
          primaryControls: const [],
          evidence: const {
            'producer_case': 'nu7-standard',
            'native_review_flag': 'change_index_unusual=true',
            'rendering_dart_file': 'app/lib/ui/spend_review_details.dart',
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
          final round = _round(_source('nu7-high', 'round-review.json'));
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
                      child: SigningIntentReview(
                        amountZat: direct.externalPaymentZat,
                        action: ScreenCopy.youSend,
                        accountName: AccountDisplayName.defaultAccount0,
                        review: isRound ? null : direct,
                        roundReview: isRound ? round : null,
                        detailsContent: isRound
                            ? SigningRoundReviewBody(review: round)
                            : SpendReviewBody(review: direct),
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
                child: SigningIntentReview(
                  amountZat: review.externalPaymentZat,
                  action: ScreenCopy.youSend,
                  accountName: AccountDisplayName.defaultAccount0,
                  review: review,
                  detailsContent: SpendReviewBody(review: review),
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

  for (final surface in ['spend', 'spend-no-summary-fee', 'round', 'batch']) {
    testWidgets('$surface details show one warning per surface', (
      tester,
    ) async {
      configureCaptureViewport(tester, captureViewports[1], safeArea: true);
      final spend = _spend(_source('nu7-high', 'spend-review.json')).review;
      final round = _round(
        repeatIndependentRoundMembers(
          _source('nu7-high', 'round-review.json'),
          count: 2,
        ),
      );
      final batchSource = independentBatchReview(count: 2);
      final content = batchSource['review'] as Map;
      content['fee_above_standard'] = true;
      ((content['items'] as List).first['review']
              as Map)['fee_above_standard'] =
          true;
      final batch = IndependentBatchReview.fromNative(batchSource);
      // The repeated round and batch are presentation controls, not evidence
      // that native policy admits the illustrated independent operation.
      final Widget body = switch (surface) {
        'spend' => SpendReviewBody(review: spend),
        'spend-no-summary-fee' => SpendReviewBody(
          review: spend,
          showFee: false,
        ),
        'round' => SigningRoundReviewBody(review: round),
        _ => IndependentBatchReviewBody(review: batch),
      };
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(body: SingleChildScrollView(child: body)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NetworkFeeWarning), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
