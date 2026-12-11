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

import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

Map<String, dynamic> fixture() => jsonDecode(
  File('../fixtures/app/sapling-self-only-native-review.json')
      .readAsStringSync(),
) as Map<String, dynamic>;
Map<String, dynamic> member(Map<String, dynamic> value) =>
    value['content']['members'][0]['review'] as Map<String, dynamic>;
NativeSigningRoundReview decode(Map<String, dynamic> value) =>
    NativeSigningRoundReview.fromNative(
      value,
      expectedBinding:
          '9db9ad8a84b7d6d8237e5707ad030ea9ca74e60a79f96992b7c9bf4f825f08d9',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'self-only Sapling review shows the real destination, not zero padding',
    (tester) async {
      final round = decode(fixture());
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
                name: 'Account 0',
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
  });
  test('actual native Sapling review preserves both scopes and self migration facts', () {
    final value = decode(fixture());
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

  test('Sapling pool lists remain closed and complete', () {
    for (final field in ['action_counts', 'pool_balances']) {
      final value = fixture();
      (member(value)[field] as List).removeWhere((e) => e['pool'] == 'sapling');
      expect(() => decode(value), throwsFormatException, reason: field);
    }
    final value = fixture();
    (member(value)['action_counts'] as List).singleWhere(
      (e) => e['pool'] == 'sapling',
    )['actions'] = 0;
    expect(() => decode(value), throwsFormatException);
    final absent = fixture();
    (absent['content']['pools'] as List).removeWhere(
      (pool) => pool['pool'] == 'sapling',
    );
    expect(() => decode(absent), throwsFormatException);
  });

  test('foreign zero shielded padding remains refused with Sapling inputs', () {
    for (final pool in ['sapling', 'ironwood']) {
      final value = fixture();
      (member(value)['outputs'] as List).firstWhere(
        (e) => e['pool'] == pool && e['amount_zat'] == 0,
      )['role'] = 'external_payment';
      expect(() => decode(value), throwsFormatException, reason: pool);
    }
  });

  test('Sapling inputs and outputs must retain exact positional coverage', () {
    final value = fixture();
    final inputs = member(value)['inputs'] as List;
    inputs.removeWhere((i) => i['pool'] == 'sapling' && i['action_index'] == 0);
    // A missing input cannot be disguised by a remaining higher slot.
    expect(() => decode(value), throwsFormatException);
  });
}
