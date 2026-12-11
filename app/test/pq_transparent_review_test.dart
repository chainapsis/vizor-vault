import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_details_screen.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_review.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';

const _payee = 'tmBsTi2xWTjUdEXnuTceL7fecEQKeWaPDJd';
// The length of a real post-quantum testnet address, with invented characters.
final _change = 'tutest1${'q0z9x8w7y6' * 9}qp';
// The length of a real shielded testnet address, with invented characters.
final _shielded = 'utest1${'q0z9x8w7y6' * 10}qpzr';
const _fee = 265000;
const _sent = 500000;
const _returned = 735000;

Map<String, dynamic> _output(
  String kind,
  String address,
  int amount, {
  bool claimed = false,
}) => {
  'kind': kind,
  'address': address,
  'amount_zat': amount,
  'claimed_change': claimed,
};

/// The JSON that Rust's post-quantum projection writes. The response geometry is
/// the one Rust projects for these requests; see the reviews Rust pins in
/// fixtures/mobile/pq-transparent-reviews.json.
Map<String, dynamic> _review({
  String kind = 'pq_transparent',
  List<Map<String, dynamic>>? outputs,
  bool feeAboveStandard = false,
  bool changeIndexUnusual = false,
  int canonicalBytes = 7890,
  int fragmentCount = 14,
}) {
  final shown =
      outputs ??
      [
        _output('transparent', _payee, _sent),
        _output('pq_transparent', _change, _returned, claimed: true),
      ];
  bool ours(Map<String, dynamic> output) =>
      output['claimed_change'] == true ||
      output['kind'] == 'transparent_change' ||
      output['kind'] == 'shielded';
  int sum(bool kept) => shown
      .where((output) => ours(output) == kept)
      .fold(0, (total, output) => total + (output['amount_zat'] as int));
  final leaving = sum(false) + _fee;
  return {
    'schema_version': 2,
    'profile': 'signing_round_v1',
    'purpose': 'payment',
    'operation_id': '51' * 32,
    'manifest_digest': '52' * 32,
    'round_index': 0,
    'roundCount': 1,
    'first_ordinal': 0,
    'end_ordinal': 1,
    'expected_prefix_digest': null,
    'projected_prefix_digest': '52' * 32,
    'final_round': true,
    'review_binding': '53' * 32,
    'projected_response_geometry': {
      'canonical_bytes': canonicalBytes,
      'fragment_count': fragmentCount,
      'max_qr_side': null,
      'qr_payload_bytes': null,
    },
    'content': {
      'fee_zat': _fee,
      'fee_above_standard': feeAboveStandard,
      'change_index_unusual': changeIndexUnusual,
      'total_leaving_zat': leaving,
      'pools': [
        {
          'pool': 'transparent',
          'input_zat': leaving + sum(true),
          'owned_output_zat': sum(true),
          'external_output_zat': sum(false),
          'net_zat': '$leaving',
        },
      ],
      'verified_intermediates': <Object>[],
      'members': [
        {
          'global_ordinal': 0,
          'change_index_unusual': changeIndexUnusual,
          'review': {
            'schema_version': 3,
            'kind': kind,
            'network': 'testnet',
            'account_commitment': '54' * 32,
            'expiry_height': 5000100,
            'input_zat': leaving + sum(true),
            'fee_zat': _fee,
            'fee_above_standard': feeAboveStandard,
            'change_index_unusual': changeIndexUnusual,
            'inputs': <Object>[],
            'opaque_zero_outputs': <Object>[],
            'outputs': shown,
          },
        },
      ],
    },
  };
}

/// Ordinary coins to the account's post-quantum key, with transparent change.
Map<String, dynamic> _moveIn() => _review(
  kind: 'pq_move_in',
  canonicalBytes: 211,
  fragmentCount: 1,
  outputs: [
    _output('transparent_change', _payee, _sent),
    _output('pq_transparent', _change, _returned, claimed: true),
  ],
);

/// A post-quantum coin to the account's transparent address, with change.
Map<String, dynamic> _moveOut({bool changeIndexUnusual = false}) => _review(
  outputs: [
    _output('transparent_change', _payee, _sent),
    _output('pq_transparent', _change, _returned, claimed: true),
  ],
  changeIndexUnusual: changeIndexUnusual,
);

/// A post-quantum coin to the account's shielded address, with change.
Map<String, dynamic> _shielding() => _review(
  outputs: [
    _output('pq_transparent', _change, _returned, claimed: true),
    _output('shielded', _shielded, _sent),
  ],
);

/// Post-quantum coins to two of the account's own post-quantum keys.
Map<String, dynamic> _moveWithin() => _review(
  outputs: [
    _output('pq_transparent', _change, _sent, claimed: true),
    _output('pq_transparent', _change, _returned, claimed: true),
  ],
);

NativeSigningRoundReview _parse(Map<String, dynamic> source) =>
    NativeSigningRoundReview.fromNative(source, expectedBinding: '53' * 32);

Map<String, dynamic> _member(Map<String, dynamic> source) =>
    source['content']['members'][0]['review'] as Map<String, dynamic>;

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every review Rust shows parses as its own kind of request', () {
    // fixtures/mobile/pq-transparent-reviews.json is written and pinned by
    // vault-mobile's round_api::pq_tests::the_review_fixture_is_what_rust_shows.
    final fixture = jsonDecode(
      File('../fixtures/mobile/pq-transparent-reviews.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(fixture['schema'], 'vizor.pq-transparent-reviews.v1');
    final cases = fixture['cases'] as Map<String, dynamic>;
    expect(
      cases.keys,
      unorderedEquals(['payment', 'move_in', 'move_out', 'shielding']),
    );
    for (final MapEntry(:key, :value) in cases.entries) {
      final review = NativeSigningRoundReview.fromNative(
        value as Map<String, dynamic>,
        expectedBinding: value['review_binding'] as String,
      );
      final request = review.pqTransparent!;
      expect(
        review.purpose,
        NativeSigningRoundPurpose.pqTransparent,
        reason: key,
      );
      expect(request.isMoveIn, key == 'move_in', reason: key);
      expect(
        request.isMoveOut,
        key == 'move_out' || key == 'shielding',
        reason: key,
      );
      expect(request.isShielding, key == 'shielding', reason: key);
      expect(request.isMove, key != 'payment', reason: key);
    }
  });

  test('a post-quantum member is its own kind of review', () {
    final review = _parse(_review());
    final payment = review.pqTransparent!;
    expect(review.purpose, NativeSigningRoundPurpose.pqTransparent);
    expect(review.isPayment, isFalse);
    expect(review.isVoting, isFalse);
    expect(review.finalRound, isTrue);
    expect(review.network, SpendNetwork.testnet);
    expect(review.totalLeavingZat, _sent + _fee);
    expect(payment.amountZat, _sent);
    expect(payment.isMove, isFalse);
    expect(payment.expiryHeight, 5000100);
    expect(
      payment.outputs.map((output) => (output.address, output.claimedChange)),
      [(_payee, false), (_change, true)],
    );
  });

  test('paying only claimed outputs is a move of their total', () {
    final payment = _parse(
      _review(
        outputs: [
          _output('pq_transparent', _change, _returned, claimed: true),
          _output('pq_transparent', _change, _sent, claimed: true),
        ],
      ),
    ).pqTransparent!;
    expect(payment.isMove, isTrue);
    expect(payment.amountZat, _returned + _sent);
    expect(payment.totalLeavingZat, _fee);
  });

  test('a move-in moves what reaches the post-quantum key', () {
    final review = _parse(_moveIn());
    final move = review.pqTransparent!;
    expect(review.purpose, NativeSigningRoundPurpose.pqTransparent);
    expect(review.isPayment, isFalse);
    expect(move.isMoveIn, isTrue);
    expect(move.isMove, isTrue);
    expect(move.payments, isEmpty);
    // Change is not moved, and only the fee leaves.
    expect(move.amountZat, _returned);
    expect(move.totalLeavingZat, _fee);
    expect(review.totalLeavingZat, _fee);
    expect(
      move.outputs.map(
        (output) => (output.kind, output.claimedChange, output.isOurs),
      ),
      [
        (NativePqTransparentOutputKind.transparentChange, false, true),
        (NativePqTransparentOutputKind.quantumSafe, true, true),
      ],
    );
    expect(_parse(_review()).pqTransparent!.isMoveIn, isFalse);
  });

  test('a move-in with any output that is not ours is refused', () {
    final ours = _output('pq_transparent', _change, _returned, claimed: true);
    final returned = _output('transparent_change', _payee, _sent);
    final cases = <String, (String, List<Map<String, dynamic>>)>{
      'a recipient': (
        'pq_move_in',
        [_output('transparent', _payee, _sent), ours],
      ),
      'an unclaimed post-quantum output': (
        'pq_move_in',
        [ours, _output('pq_transparent', _change, _sent)],
      ),
      'a claim on proven change': (
        'pq_move_in',
        [_output('transparent_change', _payee, _sent, claimed: true), ours],
      ),
      'no post-quantum output': ('pq_move_in', [returned]),
      'an unknown output': ('pq_move_in', [_output('other', _payee, 1), ours]),
    };
    for (final MapEntry(:key, value: (kind, outputs)) in cases.entries) {
      expect(
        () => _parse(_review(kind: kind, outputs: outputs)),
        throwsFormatException,
        reason: key,
      );
    }
    // The totals count change as ours, and nothing as leaving but the fee.
    for (final change in <void Function(Map<String, dynamic>)>[
      (v) => v['content']['total_leaving_zat'] = _sent + _fee,
      (v) => v['content']['pools'][0]['external_output_zat'] = _sent,
      (v) => v['content']['pools'][0]['owned_output_zat'] = _returned,
      (v) => _member(v)['network'] = 'mainnet',
    ]) {
      final source = _moveIn();
      change(source);
      expect(() => _parse(source), throwsFormatException);
    }
  });

  test('a move-out moves what leaves post-quantum keys', () {
    final move = _parse(_moveOut()).pqTransparent!;
    expect(move.isMoveIn, isFalse);
    expect(move.isMoveOut, isTrue);
    expect(move.isMove, isTrue);
    // Change is not moved, and only the fee leaves.
    expect(move.amountZat, _sent);
    expect(move.totalLeavingZat, _fee);

    // Beside a payment, what is ours is neither paid nor leaving.
    final payment = _parse(
      _review(
        outputs: [
          _output('transparent', _payee, _sent),
          _output('transparent_change', _payee, _returned),
        ],
      ),
    ).pqTransparent!;
    expect(payment.isMove, isFalse);
    expect(payment.isMoveOut, isTrue);
    expect(payment.amountZat, _sent);
    expect(payment.totalLeavingZat, _sent + _fee);

    for (final source in [_review(), _moveIn()]) {
      expect(_parse(source).pqTransparent!.isMoveOut, isFalse);
    }
  });

  test('shielding moves what becomes shielded', () {
    final shielding = _parse(_shielding()).pqTransparent!;
    expect(shielding.isMove, isTrue);
    expect(shielding.isMoveOut, isTrue);
    expect(shielding.isShielding, isTrue);
    expect(shielding.amountZat, _sent);
    expect(shielding.totalLeavingZat, _fee);

    // Not if some of it becomes transparent, or is paid to someone else.
    final shielded = _output('shielded', _shielded, _sent);
    for (final (kind, isMove, amount) in [
      ('transparent_change', true, _sent + _returned),
      ('transparent', false, _returned),
    ]) {
      final other = _parse(
        _review(outputs: [_output(kind, _payee, _returned), shielded]),
      ).pqTransparent!;
      expect(other.isMove, isMove);
      expect(other.isMoveOut, isTrue);
      expect(other.isShielding, isFalse);
      expect(other.amountZat, amount);
    }
    for (final source in [_review(), _moveIn(), _moveOut()]) {
      expect(_parse(source).pqTransparent!.isShielding, isFalse);
    }
  });

  test('a claim on a proven address and a wrong total are refused', () {
    for (final (source, index) in [(_moveOut, 0), (_shielding, 1)]) {
      for (final change in <void Function(Map<String, dynamic>)>[
        (v) => _member(v)['outputs'][index]['claimed_change'] = true,
        (v) => _member(v)['outputs'][index]['kind'] = 'transparent',
        (v) => v['content']['total_leaving_zat'] = _sent + _fee,
        (v) => v['content']['pools'][0]['external_output_zat'] = _sent,
        (v) => v['content']['pools'][0]['owned_output_zat'] = _returned,
      ]) {
        final changed = source();
        change(changed);
        expect(() => _parse(changed), throwsFormatException);
      }
    }
    // A move-in shields nothing.
    final moveIn = _shielding();
    _member(moveIn)['kind'] = 'pq_move_in';
    expect(() => _parse(moveIn), throwsFormatException);
  });

  test('a distant address is said once and never of a move-in', () {
    bool unusual(Map<String, dynamic> source) =>
        _parse(source).pqTransparent!.changeIndexUnusual;
    expect(unusual(_moveOut()), isFalse);
    expect(unusual(_moveOut(changeIndexUnusual: true)), isTrue);
    for (final change in <void Function(Map<String, dynamic>)>[
      (v) => v['content']['change_index_unusual'] = false,
      (v) => v['content']['members'][0]['change_index_unusual'] = false,
      (v) => _member(v)['change_index_unusual'] = false,
      (v) => _member(v)['change_index_unusual'] = 0,
      (v) => _member(v)['kind'] = 'pq_move_in',
    ]) {
      final source = _moveOut(changeIndexUnusual: true);
      change(source);
      expect(() => _parse(source), throwsFormatException);
    }
  });

  test('anything the native projection would not write is refused', () {
    final changes = <String, void Function(Map<String, dynamic>)>{
      'mainnet': (v) => _member(v)['network'] = 'mainnet',
      'another kind': (v) => _member(v)['kind'] = 'other',
      'an unknown field': (v) => _member(v)['extra'] = 1,
      'a missing field': (v) => _member(v).remove('expiry_height'),
      'no expiry': (v) => _member(v)['expiry_height'] = 0,
      'another schema': (v) => _member(v)['schema_version'] = 2,
      'a shielded input': (v) => _member(v)['inputs'] = [<String, Object>{}],
      'no outputs': (v) => _member(v)['outputs'] = <Object>[],
      'a zero output': (v) => _member(v)['outputs'][0]['amount_zat'] = 0,
      'a wrong fee': (v) => _member(v)['fee_zat'] = _fee - 1,
      'a wrong input': (v) => _member(v)['input_zat'] = 1,
      'a wrong total': (v) => v['content']['total_leaving_zat'] = _sent,
      'a wrong pool': (v) => v['content']['pools'][0]['pool'] = 'ironwood',
      'a fee flag that differs': (v) =>
          v['content']['fee_above_standard'] = true,
      'a claim moved into the total': (v) =>
          _member(v)['outputs'][1]['claimed_change'] = false,
      'a transparent claim': (v) {
        _member(v)['outputs'][1]['kind'] = 'transparent';
      },
      'an unprintable address': (v) =>
          _member(v)['outputs'][0]['address'] = 'tm bad',
      'a second round': (v) {
        v['roundCount'] = 2;
        v['final_round'] = false;
      },
      'another binding': (v) => v['review_binding'] = '00' * 32,
    };
    for (final MapEntry(:key, :value) in changes.entries) {
      final source = _review();
      value(source);
      expect(() => _parse(source), throwsFormatException, reason: key);
    }
  });

  Future<void> pumpReview(
    WidgetTester tester,
    Map<String, dynamic> source, {
    double scale = 1.0,
    VoidCallback? onOpenDetails,
  }) async {
    configureCaptureViewport(tester, (
      name: 'narrow',
      size: const Size(320, 740),
      textScale: scale,
      brightness: Brightness.light,
    ), safeArea: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PqTransparentReview(
              review: _parse(source).pqTransparent!,
              onOpenDetails: onOpenDetails,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  }

  List<(String, String, String?, bool)> cards(WidgetTester tester) => [
    for (final card in tester.widgetList<PayeeCard>(find.byType(PayeeCard)))
      (card.address, card.kind, card.amount?.label, card.quantumSafe),
  ];

  DetailRow row(WidgetTester tester, String label) => tester
      .widgetList<DetailRow>(find.byType(DetailRow))
      .singleWhere((row) => row.label == label);

  ReviewActionAmount headline(WidgetTester tester) =>
      tester.widget<ReviewActionAmount>(find.byType(ReviewActionAmount));

  testWidgets('Transaction details names the vault and the network', (
    tester,
  ) async {
    var opened = 0;
    await pumpReview(tester, _review(), onOpenDetails: () => opened++);
    final link = find.text(ScreenCopy.transactionDetails);
    await tester.ensureVisible(link);
    await tester.tap(link);
    expect(opened, 1);

    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PqTransparentDetailsScreen(
          review: _parse(_review()).pqTransparent!,
          walletName: 'Public vault',
          onBack: () => backs++,
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text(ScreenCopy.signingWith), findsOne);
    expect(find.text('Public vault'), findsOne);
    expect(row(tester, ScreenCopy.networkLabel).value, ScreenCopy.zcashTestnet);
    expect(
      row(tester, 'Inputs · ${ScreenCopy.quantumStorage}').value,
      startsWith('0.015 '),
    );
    expect(row(tester, ScreenCopy.toRecipient).value, startsWith('0.005 '));
    expect(
      row(tester, ScreenCopy.backToQuantumStorage).value,
      startsWith('0.00735 '),
    );
    expect(row(tester, 'Fee').value, startsWith('0.00265 '));
    expect(row(tester, 'Expires at block').value, '5,000,100');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PqTransparentDetailsScreen(
          review: _parse(_moveIn()).pqTransparent!,
          walletName: 'Public vault',
          onBack: () => backs++,
        ),
      ),
    );
    // A move-in puts coins into Quantum storage; nothing comes back to it.
    expect(find.text('Inputs · ${ScreenCopy.transparent}'), findsOne);
    expect(find.text('To ${ScreenCopy.quantumStorage}'), findsOne);
    expect(find.text(ScreenCopy.backToQuantumStorage), findsNothing);
    final back = find.text('Back to review');
    await tester.ensureVisible(back);
    await tester.tap(back);
    expect(backs, 1);
  });

  testWidgets('a payment leads with its recipient and amount', (tester) async {
    await pumpReview(tester, _review(feeAboveStandard: true));
    expect(headline(tester).action, ScreenCopy.youSend);
    expect(headline(tester).amountZat, _sent);
    // The vault and network are in Transaction details, not on the review.
    expect(find.textContaining(ScreenCopy.zcashTestnet), findsNothing);
    expect(
      find.widgetWithText(Note, ScreenCopy.quantumStoragePaymentNote),
      findsOne,
    );
    // The single recipient's amount is the headline, so its card repeats none.
    expect(cards(tester), [
      (_payee, ScreenCopy.transparentAddress, null, false),
      (
        _change,
        ScreenCopy.quantumStorage,
        ScreenCopy.backToQuantumStorage,
        true,
      ),
    ]);
    expect(
      row(tester, ScreenCopy.backToQuantumStorage).value,
      startsWith('0.00735 '),
    );
    expect(row(tester, 'Tx fee').value, startsWith('0.00265 '));
    expect(find.byType(NetworkFeeWarning), findsOne);
    expect(row(tester, 'Total leaving').value, startsWith('0.00765 '));
    expect(row(tester, 'Expires at block').value, '5,000,100');
    expect(find.textContaining('Experimental'), findsNothing);
    expect(
      find.text(ScreenCopy.quantumStorageChangeCheckedAtSigning),
      findsOne,
    );
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('a move-in leads with Quantum storage at $scale', (
      tester,
    ) async {
      await pumpReview(tester, _moveIn(), scale: scale);
      expect(headline(tester).action, ScreenCopy.youMove);
      expect(headline(tester).amountZat, _returned);
      expect(find.text(ScreenCopy.quantumStorageMoveInNote), findsOne);
      expect(cards(tester), [
        (_change, ScreenCopy.quantumStorage, null, true),
        (_payee, ScreenCopy.transparentYours, ScreenCopy.backToYou, false),
      ]);
      expect(row(tester, 'Total leaving').value, startsWith('0.00265 '));
      expect(find.text(ScreenCopy.quantumStorageCheckedAtSigning), findsOne);
    });

    testWidgets('a move-out leads with where the coins go at $scale', (
      tester,
    ) async {
      await pumpReview(
        tester,
        _moveOut(changeIndexUnusual: true),
        scale: scale,
      );
      expect(headline(tester).action, ScreenCopy.youMove);
      expect(headline(tester).amountZat, _sent);
      expect(find.text(ScreenCopy.quantumStorageMoveOutNote), findsOne);
      expect(cards(tester), [
        (_payee, ScreenCopy.transparentYours, null, false),
        (
          _change,
          ScreenCopy.quantumStorage,
          ScreenCopy.backToQuantumStorage,
          true,
        ),
      ]);
      expect(find.text(ScreenCopy.changeIndexUnusualWarning), findsOne);
      expect(row(tester, 'Total leaving').value, startsWith('0.00265 '));
    });

    testWidgets('shielding leads with the shielded address at $scale', (
      tester,
    ) async {
      await pumpReview(tester, _shielding(), scale: scale);
      expect(headline(tester).action, ScreenCopy.youShield);
      expect(headline(tester).amountZat, _sent);
      expect(find.text(ScreenCopy.quantumStorageShieldNote), findsOne);
      expect(cards(tester), [
        (_shielded, ScreenCopy.shieldedYours, null, false),
        (
          _change,
          ScreenCopy.quantumStorage,
          ScreenCopy.backToQuantumStorage,
          true,
        ),
      ]);
      expect(find.text(ScreenCopy.changeIndexUnusualWarning), findsNothing);
      expect(row(tester, 'Total leaving').value, startsWith('0.00265 '));
    });
  }

  testWidgets('a payment of two recipients gives each its amount', (
    tester,
  ) async {
    await pumpReview(
      tester,
      _review(
        outputs: [
          _output('transparent', _payee, _sent),
          _output('pq_transparent', _change, _sent),
          _output('pq_transparent', _change, _returned, claimed: true),
        ],
      ),
    );
    expect(headline(tester).amountZat, _sent * 2);
    expect(cards(tester), [
      (_payee, ScreenCopy.transparentAddress, ScreenCopy.toRecipient, false),
      (_change, ScreenCopy.quantumStorage, ScreenCopy.toRecipient, true),
      (
        _change,
        ScreenCopy.quantumStorage,
        ScreenCopy.backToQuantumStorage,
        true,
      ),
    ]);
  });

  testWidgets('a move inside Quantum storage names no recipient', (
    tester,
  ) async {
    await pumpReview(tester, _moveWithin());
    expect(headline(tester).action, ScreenCopy.youMove);
    expect(find.text(ScreenCopy.quantumStorageMoveInNote), findsOne);
    expect(cards(tester), [
      (
        _change,
        ScreenCopy.quantumStorage,
        ScreenCopy.backToQuantumStorage,
        true,
      ),
      (
        _change,
        ScreenCopy.quantumStorage,
        ScreenCopy.backToQuantumStorage,
        true,
      ),
    ]);
    expect(find.text(ScreenCopy.toRecipient), findsNothing);
  });

  testWidgets('an external Quantum storage recipient gets no ownership note', (
    tester,
  ) async {
    await pumpReview(
      tester,
      _review(
        outputs: [
          _output('pq_transparent', _change, _sent),
          _output('transparent_change', _payee, _returned),
        ],
      ),
    );
    expect(
      find.text(ScreenCopy.quantumStorageChangeCheckedAtSigning),
      findsNothing,
    );
    expect(find.text(ScreenCopy.quantumStorageCheckedAtSigning), findsNothing);
    await pumpReview(
      tester,
      _review(
        outputs: [
          _output('pq_transparent', _change, _sent),
          _output('pq_transparent', _change, _returned, claimed: true),
        ],
      ),
    );
    expect(
      find.text(ScreenCopy.quantumStorageChangeCheckedAtSigning),
      findsOne,
    );
  });

  testWidgets('without a Quantum storage output there is no signing note', (
    tester,
  ) async {
    await pumpReview(
      tester,
      _review(
        outputs: [
          _output('transparent', _payee, _sent),
          _output('transparent_change', _payee, _returned),
        ],
      ),
    );
    expect(find.text(ScreenCopy.quantumStorageCheckedAtSigning), findsNothing);
  });

  testWidgets('signing names how many recipients it pays', (tester) async {
    final signing = Completer<void>();
    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ..._review(
          outputs: [
            _output('transparent', _payee, _sent),
            _output('pq_transparent', _change, _sent),
            _output('pq_transparent', _change, _returned, claimed: true),
          ],
        ),
        'operation_id': id,
        'review_binding': sharedSpendFixtureHandle,
      },
    );
    service.onFinish = (id, binding) async {
      await signing.future;
      return service.response(id, binding);
    };
    service.installChannel();
    final controller = SharedRequestController(
      service,
      expectedNetwork: SpendNetwork.testnet,
      camera: _AllowedCamera(),
      waitForHiddenFrame: () async {},
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    Future<void> frames() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await controller.start();
    service.emitScanReady(controller.operationId!);
    await frames();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(controller: controller, onExit: () async {}),
      ),
    );
    await frames();
    final approving = controller.approve();
    await frames();
    expect(find.text(ScreenCopy.approvingPayment('0.01', 2)), findsOneWidget);
    signing.complete();
    await frames();
    await approving;
    await tester.pumpWidget(const SizedBox.shrink());
  });

  final requests = <String, (Map<String, dynamic> Function(), String)>{
    'a payment': (_review, ScreenCopy.sendFromQuantumStorage),
    // Its change leaves Quantum storage, but it still pays someone else.
    'a payment with transparent change': (
      () => _review(
        outputs: [
          _output('transparent', _payee, _sent),
          _output('transparent_change', _payee, _returned),
        ],
      ),
      ScreenCopy.sendFromQuantumStorage,
    ),
    'a move-in': (_moveIn, ScreenCopy.moveToQuantumStorage),
    'a move inside Quantum storage': (
      _moveWithin,
      ScreenCopy.moveToQuantumStorage,
    ),
    'a move-out': (_moveOut, ScreenCopy.withdrawFromQuantumStorage),
    'shielding': (_shielding, ScreenCopy.withdrawFromQuantumStorage),
  };
  for (final (name, scale) in [
    for (final name in requests.keys)
      for (final scale in [1.0, 2.0]) (name, scale),
  ]) {
    final (source, title) = requests[name]!;
    testWidgets('the request screen reviews and approves $name at $scale', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'narrow',
        size: const Size(320, 740),
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      final service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => {
          ...source(),
          'operation_id': id,
          'review_binding': sharedSpendFixtureHandle,
        },
      )..installChannel();
      final controller = SharedRequestController(
        service,
        expectedNetwork: SpendNetwork.testnet,
        camera: _AllowedCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      Future<void> frames() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      await controller.start();
      service.emitScanReady(controller.operationId!);
      await frames();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: () async {},
          ),
        ),
      );
      await frames();
      expect(controller.phase, RequestPhase.reviewing);
      expect(find.text(title), findsOneWidget);
      expect(find.byType(PqTransparentReview), findsOneWidget);
      expect(find.byType(PayeeCard), findsNWidgets(2));
      await tester.scrollUntilVisible(
        find.text('Total leaving'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.reviewTotalDebit),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await controller.approve();
      await frames();
      expect(service.approvals, hasLength(1));
      expect(controller.response, isNotNull);
      expect(find.text(ScreenCopy.responseInstruction), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('an Android finish refused for an unowned key shows its cause', (
    tester,
  ) async {
    // After admission Android's credential reply is closed to
    // vault_unavailable, and the round then closes. Only the coded error
    // event, sent before the round closes, names the cause.
    final service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ..._review(),
        'operation_id': id,
        'review_binding': sharedSpendFixtureHandle,
      },
    );
    service.onFinish = (id, _) async {
      service.emitError(id, 'pq_transparent_not_owned');
      service.emitRevoked(id);
      await Future<void>.value();
      throw const NativeFailure('vault_unavailable');
    };
    service.installChannel();
    final controller = SharedRequestController(
      service,
      expectedNetwork: SpendNetwork.testnet,
      camera: _AllowedCamera(),
      waitForHiddenFrame: () async {},
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    Future<void> frames() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await controller.start();
    service.emitScanReady(controller.operationId!);
    await frames();
    unawaited(controller.approve());
    await frames();
    expect(controller.response, isNull);
    expect(
      controller.message,
      SharedRequestController.quantumStorageNotOwnedMessage,
    );
  });

  testWidgets(
    'a Quantum storage address the seed does not own ends the request',
    (tester) async {
      final service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => {
          ..._review(),
          'operation_id': id,
          'review_binding': sharedSpendFixtureHandle,
        },
      );
      service.onFinish = (_, _) async =>
          throw const NativeFailure('pq_transparent_not_owned');
      service.installChannel();
      final controller = SharedRequestController(
        service,
        expectedNetwork: SpendNetwork.testnet,
        camera: _AllowedCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      Future<void> frames() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      await controller.start();
      service.emitScanReady(controller.operationId!);
      await frames();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: () async {},
          ),
        ),
      );
      await frames();
      unawaited(controller.approve());
      await frames();
      expect(
        controller.message,
        SharedRequestController.quantumStorageNotOwnedMessage,
      );
      expect(controller.response, isNull);
      expect(find.text(ScreenCopy.quantumStorageNotOwnedTitle), findsOne);
      expect(
        find.text('Nothing was signed. Create a new request in Vizor Wallet.'),
        findsOne,
      );
      // Signing again cannot help: the wallet has to prepare a new request.
      expect(find.text(ScreenCopy.tryAgain), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
