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
import 'support/independent_native_review_fixtures.dart';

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
      '76a13d34e2a9115c292479296ba6aa2ef829c4a94eb2425a65bfec26f2d94f83',
      6428,
      '011cbb7f8e256f28a863bfc9e9a50e8866dabf61ddd2fa7428ddfb565423cb90',
    ),
    (
      true,
      'sapling-payment-owned-transparent-native-review.json',
      '570e84f778362e658b4c2db37fa825631c0081fe47beee60666f41c0ee47971c',
      6437,
      'c96cfe6cc1604924d9a89d53912a00e4d197ef7f2ee8e96952a60b5bb4fd8bf1',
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
          'c323ca1ec33cc0a04e7aa59a135924d6ac660676585ef5649831774e5a4d6ef2',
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
        '12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca';
    expect(hashOf(file), expected);
    expect(file.lengthSync(), 9518);
    expect(
      hashOf(provenanceFile),
      '01850019c70edc6d8d1a8ec500fa74f20e6e6f108eeec208361aae1b5749e94e',
    );
    expect(provenance['sha256'], expected);
    expect(provenance['bytes'], 9518);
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
      'fixtures/sapling-self-only/ironwood/round-request.cbor',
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
                amountZat: round.presentation.headlineZat,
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
      final round = _currentSaplingTransparentReview(owned: owned);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Public vault',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: round.presentation.headlineZat,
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
      expect(
        find.textContaining(ScreenCopy.publicRecipients(1)),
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
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultIdentityScope(
                name: 'Vault 1',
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
    final round = decode(signingRoundReviewFixture('ab' * 32, member));
    expect(round.network.name, 'mainnet');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: VaultIdentityScope(
              name: 'Vault 1',
              shortId: null,
              child: SigningIntentReview(
                amountZat: round.presentation.headlineZat,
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
