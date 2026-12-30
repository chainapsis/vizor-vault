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
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/independent_native_review_fixtures.dart';
import 'support/product_review_harness.dart';

NativeSigningRoundReview decode(Map<String, dynamic> source) =>
    NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );

NativeSigningRoundReview _currentSaplingTransparentReview({
  required bool owned,
}) {
  final path = owned
      ? 'payments/owned-transparent.json'
      : 'payments/transparent.json';
  final capture = independentNativeReview(path);
  final review = NativeSigningRoundReview.fromNative(
    capture.review,
    expectedBinding: capture.binding,
  );
  expect(review.operationId, capture.ownerId);
  expect(review.requestDigest, capture.review['request_digest']);
  expect(review.reviewBinding, capture.binding);
  expect(review.network.name, capture.network);
  expect(review.network.name, 'testnet');
  expect(review.memberCount, 1);
  expect(review.members.single.ordinal, 0);
  capture.verifyUnchanged();
  addTearDown(() {
    capture.verifyUnchanged();
    independentNativeReview(path).verifyUnchanged();
  });
  return review;
}

IndependentNativeReviewFixture _currentSaplingSelfCapture() {
  final capture = independentNativeReview('sapling-self.json');
  final review = NativeSigningRoundReview.fromNative(
    capture.review,
    expectedBinding: capture.binding,
  );
  expect(review.operationId, capture.ownerId);
  expect(review.requestDigest, capture.review['request_digest']);
  expect(review.reviewBinding, capture.binding);
  expect(review.network.name, capture.network);
  expect(review.network.name, 'testnet');
  expect(review.memberCount, 1);
  expect(review.members.single.ordinal, 0);
  capture.verifyUnchanged();
  addTearDown(() {
    capture.verifyUnchanged();
    independentNativeReview('sapling-self.json').verifyUnchanged();
  });
  return capture;
}

void main() {
  setUpAll(loadCaptureFonts);
  test('current owned payment retains opaque outputs and full review', () {
    final capture = independentNativeReview('owned-external.json');
    final round = decode(capture.review);
    expect(round.operationId, capture.ownerId);
    expect(round.reviewBinding, capture.binding);
    final review = round.members.single.review.review;
    expect(review.payments.single.role.name, 'ownedExternalPayment');
    expect(review.opaqueZeroOutputs, isNotEmpty);
    expect(reviewProvesOwnedDestinations([review]), isFalse);
    capture.verifyUnchanged();
  });
  for (final (owned, filename, expected, bytes, request) in [
    (
      false,
      'sapling-payment-transparent-native-review.json',
      '7422c1d26748cb1d360d744f9e73a483fc7cfaf0175f9550e322a1e75a31b691',
      6432,
      'ab684d3c406aec043f39b97cd3059fd6942f8120c88a6f41445dc2348417d6c1',
    ),
    (
      true,
      'sapling-payment-owned-transparent-native-review.json',
      'e222915879d3830fc2e0802e6fda69cea934ba81a2a2c9a4f88d076fdd2f264c',
      6441,
      '67434546d1e6a92adb2e71510a86343b07fe540491c01ec06f7477f917f6a9db',
    ),
  ]) {
    test(
      'historical Sapling transparent owned=$owned fixture keeps provenance and is refused',
      () {
        _currentSaplingTransparentReview(owned: owned);
        final file = File('../fixtures/app/$filename');
        final source = file.readAsStringSync();
        final provenanceFile = File(
          '../fixtures/app/sapling-payment-native-review.provenance.json',
        );
        final provenanceSource = provenanceFile.readAsStringSync();
        final provenance = jsonDecode(provenanceSource) as Map<String, dynamic>;
        final entry = (provenance['fixtures'] as List).cast<Map>().singleWhere(
          (entry) => entry['name'] == filename,
        );
        String hashOf(File value) {
          final result = Process.runSync('python3', [
            '-c',
            'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
            value.path,
          ]);
          expect(result.exitCode, 0);
          return (result.stdout as String).trim();
        }

        expect(hashOf(file), expected);
        expect(file.lengthSync(), bytes);
        expect(
          hashOf(provenanceFile),
          'd3bf64f655ea4191518579b2c8d67f1fa960102a8aecd18f8e573113e1e92dbe',
        );
        expect(provenance['syntheticOnly'], isTrue);
        expect(provenance['source'], 'core-only e1e686ff');
        expect(
          provenance['producer'],
          'vault-mobile sapling_payments_project_native_destination_and_debit',
        );
        expect(entry['reviewSha256'], expected);
        expect(entry['requestSha256'], request);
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
        expect(provenanceFile.readAsStringSync(), provenanceSource);
      },
    );
  }

  test('historical split-pool Sapling self fixture keeps provenance and is refused', () {
    _currentSaplingSelfCapture();
    const filename = 'sapling-self-only-native-review.json';
    final file = File('../fixtures/app/$filename');
    final source = file.readAsStringSync();
    final provenanceFile = File(
      '../fixtures/app/sapling-self-only-native-review.provenance.json',
    );
    final provenanceSource = provenanceFile.readAsStringSync();
    final provenance = jsonDecode(provenanceSource) as Map<String, dynamic>;
    String hashOf(File value) {
      final result = Process.runSync('python3', [
        '-c',
        'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
        value.path,
      ]);
      expect(result.exitCode, 0);
      return (result.stdout as String).trim();
    }

    const expected =
        'f97c0166da32cc16b569185ceefdfd46403b53c518b9cc99f2411948da6fe3ab';
    expect(hashOf(file), expected);
    expect(file.lengthSync(), 9522);
    expect(
      hashOf(provenanceFile),
      'dc421ec7ae8eef7883fd2c03f57de3885ae5867de352a4e26dfb3cbda21925c0',
    );
    expect(provenance['sha256'], expected);
    expect(provenance['bytes'], 9522);
    expect(provenance['publicSyntheticOnly'], isTrue);
    expect(provenance['factsEdited'], isFalse);
    expect(
      provenance['producer'],
      'vault-mobile::round_api::tests::self_only_sapling_round_projects_strict_native_review_before_approval',
    );
    expect(
      provenance['original'],
      'fixtures/sapling-self-only/ironwood/original.pczt',
    );
    expect(
      provenance['request'],
      'fixtures/sapling-self-only/ironwood/round-request.pb',
    );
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
    expect(provenanceFile.readAsStringSync(), provenanceSource);
  });

  testWidgets(
    'review identity matches sibling values and Round details alignment',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(service.dispose);
      final source = internalMoveRoundMembersForDisplay(
        service.defaultRoundReview('ab' * 32),
        count: 1,
      );
      final round = decode(source);
      await pumpProductReview(
        tester,
        source,
        vaultName: 'Selected vault',
        shortId: 'A3B6 9B12',
        walletName: 'Wrong fallback',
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
    await pumpProductReview(
      tester,
      service.defaultRoundReview('ab' * 32),
      vaultName: 'Selected vault',
      shortId: 'A3B6 9B12',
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
          await pumpProductReview(
            tester,
            source,
            vaultName: 'Public vault',
            isPassphraseWallet: hidden,
            boundary: boundary,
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
      _currentSaplingTransparentReview(owned: owned);
      final source = independentNativeReview(
        owned ? 'payments/owned-transparent.json' : 'payments/transparent.json',
      ).review;
      await pumpProductReview(tester, source, vaultName: 'Public vault');
      expect(find.text('Stays in'), owned ? findsOneWidget : findsNothing);
      expect(find.byType(PayeeCard), owned ? findsNothing : findsOneWidget);
      expect(
        find.textContaining('The recipient’s address and amount'),
        findsOneWidget,
      );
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
      final capture = _currentSaplingSelfCapture();
      // Synthetic display-only pair and memo, not native signing evidence.
      final raw = jsonDecode(capture.source) as Map<String, dynamic>;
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
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: capture.binding,
      );
      expect(round.operationId, capture.ownerId);
      expect(round.requestDigest, capture.review['request_digest']);
      expect(round.reviewBinding, capture.binding);
      expect(round.network.name, capture.network);
      expect(round.memberCount, 2);
      expect(round.members.map((member) => member.ordinal), [0, 1]);
      capture.verifyUnchanged();
      await pumpProductReview(tester, source);
      expect(find.text('Stays in'), findsOneWidget);
      expect(
        find.text('Amounts moving between pools are public.'),
        findsOneWidget,
      );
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
    final member =
        source['content']['members'][0]['review'] as Map<String, dynamic>;
    final originalSource = jsonEncode(source);
    expect(source['schema_version'], 2);
    expect(member['schema_version'], 3);
    expect(member['opaque_zero_outputs'], isEmpty);
    addTearDown(() => expect(jsonEncode(source), originalSource));
    // Synthetic presentation only; the historical envelope remains refused.
    final synthetic = signingRoundReviewFixture('ab' * 32, member);
    final round = decode(synthetic);
    expect(round.network.name, 'mainnet');
    await pumpProductReview(tester, synthetic);
    expect(find.text('Stays in'), findsOneWidget);
    expect(find.text(ScreenCopy.networkLabel), findsNothing);
    expect(find.text(ScreenCopy.zcashMainnet), findsNothing);
  });
}
