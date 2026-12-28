import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/tex_payment_route.dart';

import 'support/independent_adapter_fixtures.dart';

NativeSigningRoundReview _decode(Map<String, dynamic> raw) =>
    NativeSigningRoundReview.fromNative(
      raw,
      expectedBinding: raw['review_binding'] as String,
    );

void main() {
  for (final (name, action, amount, count) in const [
    ('send', PaymentAction.send, 1450000, 2),
    ('batch_send', PaymentAction.send, 2900000, 4),
    ('send_and_shield', PaymentAction.send, 1450000, 2),
    ('batch_shielding', PaymentAction.shielding, 2880000, 0),
    ('mixed', PaymentAction.send, 3935000, 3),
    ('move_out_send', PaymentAction.send, 2990000, 1),
    ('mixed_recipients', PaymentAction.send, 2890000, 3),
    ('move_in', PaymentAction.moveIn, 2485000, 1),
    ('move_in_external', PaymentAction.send, 2990000, 1),
    ('move_out', PaymentAction.moveOut, 1450000, 0),
    ('shielding', PaymentAction.shielding, 1440000, 0),
    ('external_ironwood', PaymentAction.send, 1440000, 1),
    ('linked_tex', PaymentAction.texPayment, 490000, 2),
  ]) {
    test('reads the Rust coin payment envelope for $name', () {
      final round = _decode(coinRoundCapture(name));
      expect(round.hasCoinFunding, isTrue);
      final display = round.presentation;
      expect(
        (display.action, display.headlineZat, display.recipientCount),
        (action, amount, count),
      );
      expect(display.coinFunding, switch (name) {
        'mixed' || 'move_out_send' => CoinFunding.mixed,
        'move_in' || 'move_in_external' => CoinFunding.transparent,
        _ => CoinFunding.quantumSafe,
      });
      final member = round.members.first.review.review;
      final signature = member.requiredSignatures.first;
      if (name.startsWith('move_in')) {
        expect(member.quantumSafeInputs, isEmpty);
        expect(signature.pool, SpendSignaturePool.transparent);
      } else {
        final input = member.quantumSafeInputs.single;
        expect(input.actionIndex, signature.actionIndex);
        expect(signature.pool, SpendSignaturePool.quantumSafe);
        expect(input.commitment, hasLength(32));
        expect(input.digest, hasLength(32));
        expect(input.prevoutTxid, hasLength(32));
        if (name == 'send') {
          expect(
            (input.keyIndex, input.valueZat, input.prevoutIndex),
            (0, 1500000, 1),
          );
          expect(() => input.digest[0] = 0, throwsUnsupportedError);
        }
      }
      if (name == 'linked_tex') {
        final route = TexPaymentRoute.forRound(round)!;
        expect(route.recipientZat, amount);
        expect(route.totalLeavingZat, 1500000);
        expect(route.transferFeeZat + route.paymentFeeZat, route.networkFeeZat);
        expect(member.outputs.map((o) => round.isIntermediateOutput(0, o)), [
          true,
          false,
        ]);
      }
    });
  }

  test('a malformed TEX address cannot reach the approval screen', () {
    final raw = coinRoundCapture('linked_tex');
    final recipient = raw['content']['members'][1]['review']['outputs'][0];
    recipient['address'] = 'textest1${'q' * 32}';
    expect(() => _decode(raw), throwsFormatException);
  });

  for (final field in ['coin_funding', 'coin_warning']) {
    test('coin review requires a known Rust $field', () {
      for (final invalid in [null, 'unknown', 1]) {
        final raw = coinRoundCapture('mixed');
        raw['content']['presentation'][field] = invalid;
        expect(() => _decode(raw), throwsFormatException);
      }
      final raw = coinRoundCapture('mixed');
      raw['content']['presentation'].remove(field);
      expect(() => _decode(raw), throwsFormatException);
    });
  }

  test(
    'member funding is distinct from the root and rejects invalid labels',
    () {
      for (final name in ['move_out_send', 'mixed', 'linked_tex']) {
        final round = _decode(coinRoundCapture(name));
        expect(round.members.map((m) => m.coinFunding), [
          CoinFunding.quantumSafe,
          CoinFunding.transparent,
        ]);
      }
      for (final invalid in [null, 'unknown', 'mixed']) {
        final raw = coinRoundCapture('move_out_send');
        raw['content']['members'][0]['coin_funding'] = invalid;
        expect(() => _decode(raw), throwsFormatException);
      }
      final raw = coinRoundCapture('move_out_send');
      raw['content']['members'][0].remove('coin_funding');
      expect(() => _decode(raw), throwsFormatException);
    },
  );

  test('two coin sends disclose all four public payment rows', () {
    final round = _decode(coinRoundCapture('batch_send'));
    expect(
      round.members.map((m) => m.review.review.paymentDestinations.length),
      [2, 2],
    );
    expect(round.presentation.coinWarning, CoinWarning.batchPayment);
    expect(round.presentation.publicRecipientCount, 4);
    expect(
      _decode(coinRoundCapture('mixed_recipients'))
          .presentation
          .publicRecipientCount,
      2,
    );
    for (final invalid in [null, -1, 5, '4']) {
      final raw = coinRoundCapture('batch_send');
      raw['content']['presentation']['public_recipient_count'] = invalid;
      expect(() => _decode(raw), throwsFormatException);
    }
    final raw = coinRoundCapture('batch_send');
    raw['content']['presentation'].remove('public_recipient_count');
    expect(() => _decode(raw), throwsFormatException);
  });

  test('Rust keeps recipient counts when a batch crosses pools', () {
    for (final name in ['send_and_shield', 'mixed_recipients']) {
      final round = _decode(coinRoundCapture(name));
      expect(round.members.map((m) => m.review.review.movesBetweenPools), [
        false,
        true,
      ]);
      expect(round.presentation.coinWarning, CoinWarning.batchPaymentCrossPool);
      expect(round.presentation.publicRecipientCount, 2);
      final raw = coinRoundCapture(name);
      raw['content']['presentation'].remove('public_recipient_count');
      expect(() => _decode(raw), throwsFormatException);
    }
  });

  test('only the Rust TEX decision selects the route', () {
    final raw = coinRoundCapture('linked_tex');
    (raw['content']['presentation'] as Map)
      ..['action'] = 'send'
      // Rust emits the funding amount only with its TEX decision.
      ..remove('vault_funds_zat');
    expect(TexPaymentRoute.forRound(_decode(raw)), isNull);
  });

  test('coin input fields and signature coordinates have closed types', () {
    for (final mutate in <void Function(Map, Map)>[
      (i, m) => i.remove('key_index'),
      (i, m) => i['extra'] = 1,
      (i, m) => i['value_zat'] = '1500000',
      (i, m) => i['prevout_txid'] = 'ff' * 31,
      (i, m) => i['commitment'] = 'zz' * 32,
      (i, m) => i['digest'] = '00' * 33,
      (i, m) => i['receiver_kind'] = 'transparent',
      (i, m) => i['action_index'] = -1,
      (i, m) => i['prevout_index'] = 0x100000000,
      (i, m) => m['required_signatures'][0]['pool'] = 'unknown',
    ]) {
      final raw = coinRoundCapture('send');
      final member = raw['content']['members'][0]['review'] as Map;
      mutate(member['quantum_safe_inputs'][0] as Map, member);
      expect(() => _decode(raw), throwsFormatException);
    }
  });
}
