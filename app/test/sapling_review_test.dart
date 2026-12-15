import 'package:vizor_vault/core/design/widgets/vault_identity.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';

import 'support/design_capture.dart';
import 'support/independent_native_review_fixtures.dart';

import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

IndependentNativeReviewFixture fixture() =>
    independentNativeReview('sapling-self.json');
Map<String, dynamic> member(Map<String, dynamic> value) =>
    value['content']['members'][0]['review'] as Map<String, dynamic>;
NativeSigningRoundReview decode(
  Map<String, dynamic> value, {
  required String expectedBinding,
}) => NativeSigningRoundReview.fromNative(
  value,
  expectedBinding: expectedBinding,
);

// Mutations exercise the parser only; the pinned producer capture stays intact.
Map<String, dynamic> syntheticFixture(IndependentNativeReviewFixture capture) {
  decode(capture.review, expectedBinding: capture.binding);
  capture.verifyUnchanged();
  return jsonDecode(capture.source) as Map<String, dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'self-only Sapling review shows the real destination, not zero padding',
    (tester) async {
      final capture = fixture();
      addTearDown(capture.verifyUnchanged);
      final round = decode(capture.review, expectedBinding: capture.binding);
      final review = round.members.single.review.review;
      final destination = review.outputs.singleWhere((o) => o.amountZat > 0);
      final padding = review.outputs
          .where((o) => o.amountZat == 0)
          .map((o) => o.address)
          .toSet();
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
                  detailsContent: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is VaultChunkedValue && w.value == destination.address,
        ),
        findsOneWidget,
      );
      for (final address in padding.difference({destination.address})) {
        expect(
          find.byWidgetPredicate(
            (w) => w is VaultChunkedValue && w.value == address,
          ),
          findsNothing,
        );
      }
      expect(
        find.byWidgetPredicate(
          (w) => w is CurrentReviewActionAmount && w.amountZat == 1980000,
        ),
        findsOneWidget,
      );
      expect(review.outputs.where((o) => o.amountZat == 0), isNotEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  test('native projection is the unchanged Rust-produced public fixture', () {
    final capture = fixture();
    decode(capture.review, expectedBinding: capture.binding);
    addTearDown(capture.verifyUnchanged);
    const path = '../fixtures/app/sapling-self-only-native-review.json';
    final provenance = jsonDecode(
      File('../fixtures/app/sapling-self-only-native-review.provenance.json')
          .readAsStringSync(),
    );
    expect(provenance['publicSyntheticOnly'], isTrue);
    expect(provenance['factsEdited'], isFalse);
    final hash = Process.runSync('python3', [
      '-c',
      'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())',
      path,
    ]);
    expect(hash.exitCode, 0);
    expect(
      (hash.stdout as String).trim(),
      '12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca',
    );
    expect(
      provenance['sha256'],
      '12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca',
    );
    expect(File(path).lengthSync(), provenance['bytes']);
    final source = File(path).readAsStringSync();
    final historical = jsonDecode(source) as Map<String, dynamic>;
    expect(historical['schema_version'], 2);
    expect(
      () => decode(
        historical,
        expectedBinding: historical['review_binding'] as String,
      ),
      throwsFormatException,
    );
    expect(File(path).readAsStringSync(), source);
  });
  test('actual native Sapling review preserves both scopes and self migration facts', () {
    final capture = fixture();
    addTearDown(capture.verifyUnchanged);
    final value = decode(capture.review, expectedBinding: capture.binding);
    expect(value.operationId, capture.ownerId);
    expect(value.reviewBinding, capture.binding);
    expect(value.requestDigest, capture.review['request_digest']);
    expect(value.network, SpendNetwork.testnet);
    expect(value.members.single.ordinal, 0);
    expect(value.pools.map((p) => p.pool), [
      SpendPool.transparent,
      SpendPool.sapling,
      SpendPool.orchard,
      SpendPool.ironwood,
    ]);
    expect(value.feeZat, 20000);
    expect(value.totalLeavingZat, 20000);
    expect(value.allMembersInternalMove, isTrue);
    expect(value.internalOutputZat, 1980000);
    final review = value.members.single.review.review;
    expect(review.inputs.where((i) => i.pool == SpendPool.sapling).length, 2);
    expect(review.requiredSignatures.map((s) => s.pool), [
      SpendPool.sapling,
      SpendPool.sapling,
    ]);
    expect(
      review.outputs.every((o) => o.role != SpendOutputRole.externalPayment),
      isTrue,
    );
    expect(
      review.outputs
          .where((o) => o.pool == SpendPool.ironwood)
          .fold<int>(0, (sum, o) => sum + o.amountZat),
      1980000,
    );
  });

  test('Sapling member lists and pool summary stay distinct', () {
    final capture = fixture();
    addTearDown(capture.verifyUnchanged);
    for (final field in ['action_counts', 'pool_balances']) {
      final value = syntheticFixture(capture);
      (member(value)[field] as List).removeWhere((e) => e['pool'] == 'sapling');
      expect(
        () => decode(value, expectedBinding: capture.binding),
        throwsFormatException,
        reason: field,
      );
    }
    final value = syntheticFixture(capture);
    (member(value)['action_counts'] as List).singleWhere(
      (e) => e['pool'] == 'sapling',
    )['actions'] = 0;
    expect(
      () => decode(value, expectedBinding: capture.binding),
      throwsFormatException,
    );
    // Rust's producer_row_13_payment_sapling_positive_pool_set owns
    // completeness of the aggregate pool set. Dart decodes the supplied rows.
    final absent = syntheticFixture(capture);
    final pools = absent['content']['pools'] as List;
    expect(pools.where((pool) => pool['pool'] == 'sapling'), hasLength(1));
    pools.removeWhere((pool) => pool['pool'] == 'sapling');
    final projected = decode(absent, expectedBinding: capture.binding);
    expect(projected.pools.map((row) => row.pool), [
      SpendPool.transparent,
      SpendPool.orchard,
      SpendPool.ironwood,
    ]);
    expect(projected.members.single.review.review.hasSaplingSpends, isTrue);

    for (final invalid in ['orchard', 'unknown']) {
      final malformed = syntheticFixture(capture);
      (malformed['content']['pools'] as List).singleWhere(
        (pool) => pool['pool'] == 'sapling',
      )['pool'] = invalid;
      expect(
        () => decode(malformed, expectedBinding: capture.binding),
        throwsFormatException,
        reason: invalid,
      );
    }
  });

  test('foreign zero shielded padding remains refused with Sapling inputs', () {
    final capture = fixture();
    addTearDown(capture.verifyUnchanged);
    for (final pool in ['sapling', 'ironwood']) {
      final value = syntheticFixture(capture);
      (member(value)['outputs'] as List).firstWhere(
        (e) => e['pool'] == pool && e['amount_zat'] == 0,
      )['role'] = 'external_payment';
      expect(
        () => decode(value, expectedBinding: capture.binding),
        throwsFormatException,
        reason: pool,
      );
    }
  });

  test('Sapling inputs and outputs must retain exact positional coverage', () {
    final capture = fixture();
    addTearDown(capture.verifyUnchanged);
    final value = syntheticFixture(capture);
    final inputs = member(value)['inputs'] as List;
    inputs.removeWhere((i) => i['pool'] == 'sapling' && i['action_index'] == 0);
    // A missing input cannot be disguised by a remaining higher slot.
    expect(
      () => decode(value, expectedBinding: capture.binding),
      throwsFormatException,
    );
  });
}
