import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_spend_review.dart';
import 'package:vizor_vault/core/review/review_memo.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';

List<int> _hex(String value) => [
  for (var index = 0; index < value.length; index += 2)
    int.parse(value.substring(index, index + 2), radix: 16),
];

void main() {
  test('approved storage and custody messages omit internal terminology', () {
    const expected = <AppMessage, String>{
      AppMessage.setupUnverified: 'Vault setup could not be confirmed. Keep your secret passphrase and check this vault before continuing.',
      AppMessage.establishedWalletMissing: 'The vault on this phone is no longer available. Keep your secret passphrase before choosing a recovery option.',
      AppMessage.establishedProfileChanged: 'This phone’s wallet protection has changed. Keep your secret passphrase and check this vault before continuing.',
      AppMessage.setupIncomplete:
          'Vault setup did not finish. Check this vault before trying again.',
      AppMessage.setupInterrupted:
          'Vault setup did not finish. Start again when you’re ready.',
      AppMessage.setupCleanupUncertain: 'This setup step could not be closed safely. Close and reopen the app before trying again.',
      AppMessage.custodyCleanupUncertain: 'This step could not be closed safely. Close and reopen the app before continuing.',
      AppMessage.phraseIncompleteStorage: 'Your secret passphrase could not be shown. Check this vault before continuing.',
      AppMessage.accountRevealStorage: 'Account details could not be shown. Keep your secret passphrase and check this vault before trying again.',
      AppMessage.removalCleanupUncertain: 'This removal step could not be closed safely. Keep your secret passphrase and close and reopen the app before continuing.',
    };

    for (final entry in expected.entries) {
      expect(AppCopy.message(entry.key), entry.value);
    }
  });

  test('public facts form one sentence without repeating a pool amount', () {
    String? disclosure(int count, bool transparent, bool sapling, bool other) =>
        ScreenCopy.reviewDisclosure(
          publicCount: count,
          multipleRecipients: count > 1,
          transparentFunds: transparent,
          saplingToIronwood: sapling,
          otherPoolTransfers: other,
        );
    const cases = {
      (0, false, false, false): null,
      (0, false, false, true): 'Amounts moving between pools are public.',
      (0, false, true, false): 'The amount leaving Sapling is public.',
      (0, false, true, true): 'Amounts moving between pools, including the amount leaving Sapling, are public.',
      (0, true, false, false): 'Transparent addresses and amounts are public.',
      (0, true, false, true): 'Transparent addresses and amounts, along with amounts moving between pools, are public.',
      (1, false, false, false):
          'The recipient’s address and amount are public.',
      (2, false, false, false):
          'The addresses and amounts for 2 recipients are public.',
      (2, false, true, false): 'The addresses and amounts for 2 recipients, along with the amount leaving Sapling, are public.',
      (2, true, true, true):
          'Transparent addresses and amounts for this vault and 2 recipients, '
          'along with amounts moving between pools (including the amount leaving Sapling), are public.',
    };
    for (final entry in cases.entries) {
      final (count, transparent, sapling, other) = entry.key;
      expect(
        disclosure(count, transparent, sapling, other),
        entry.value,
        reason: entry.key.toString(),
      );
    }
    for (final count in [0, 1, 2]) {
      for (final transparent in [false, true]) {
        for (final sapling in [false, true]) {
          for (final other in [false, true]) {
            final text = disclosure(count, transparent, sapling, other);
            if (count == 0 && !transparent && !sapling && !other) {
              expect(text, isNull);
              continue;
            }
            expect(text, matches(r'^[^.]+ (is|are) public\.$'));
            final lower = text!.toLowerCase();
            expect(
              'amount leaving sapling'.allMatches(lower),
              hasLength(sapling ? 1 : 0),
            );
            expect(
              'moving between pools'.allMatches(lower),
              hasLength(other ? 1 : 0),
            );
            expect(
              'transparent'.allMatches(lower),
              hasLength(transparent ? 1 : 0),
            );
            expect('recipient'.allMatches(lower), hasLength(count > 0 ? 1 : 0));
          }
        }
      }
    }
  });

  test('approved conditional copy remains exact', () {
    expect(
      AppCopy.message(AppMessage.phraseInterrupted),
      'Your secret passphrase was hidden when viewing was interrupted. View it again in a private place.',
    );
    expect(
      AppCopy.message(AppMessage.removalUnconfirmed),
      'Vault removal could not be confirmed. Check this vault before trying again.',
    );
    expect(
      AppCopy.message(AppMessage.phraseUnavailable),
      'Your secret passphrase can’t be shown from this installation. Restore using your secret passphrase.',
    );

    expect(
      ScreenCopy.wrongNetworkCause,
      'This request uses a different network. Use the same network as this vault in Vizor Wallet, then scan again.',
    );
    expect(
      ScreenCopy.wrongAddressNetworkBody,
      'This address uses a different network. Use a receiving address for this vault’s network.',
    );
  });

  test('expiry and verified output labels use approved presentation', () {
    expect(ScreenCopy.expiryLabel(0), 'Expiry');
    expect(ScreenCopy.expiryValue(0), 'No expiry');
    expect(ScreenCopy.expiryLabel(42), 'Expires at block');
    expect(ScreenCopy.expiryValue(42), '42');
    expect(ScreenCopy.movedWithinWallet, 'Moved within your wallet');
    expect(ScreenCopy.texAddress, 'TEX address');
  });

  test('amount-bearing approval labels use the selected denomination', () {
    expect(ScreenCopy.protectAmountVerb('0.002'), 'protect 0.002 TAZ');
    expect(ScreenCopy.moveAmountVerb('0.002'), 'move 0.002 TAZ');
    expect(ScreenCopy.delegateAmountVerb('0.002'), 'delegate 0.002 TAZ');
  });

  test('Core-derived public opaque review stays typed and bounded', () {
    final source = File('../fixtures/app/vault2084_opaque_native_review.json')
        .readAsStringSync();
    final native = jsonDecode(source) as Map<String, dynamic>;
    final review = NativeSpendReview.decodeJson(
      source,
      identity: NativeSpendReviewIdentity(
        requestId: _hex(native['request_id'] as String),
        requestDigest: _hex(native['request_digest'] as String),
        accountCommitment: _hex(native['account_commitment'] as String),
        reviewHash: _hex(native['review_hash'] as String),
        effectHash: _hex(native['effect_hash'] as String),
        shieldedSighash: _hex(native['shielded_sighash'] as String),
      ),
    ).review;

    expect(review.network, SpendNetwork.testnet);
    expect(review.changeIndexUnusual, isFalse);
    expect(
      review.opaqueZeroOutputs
          .map((output) => (output.pool, output.count))
          .toList(),
      const [(SpendPool.orchard, 1), (SpendPool.ironwood, 1)],
    );
    expect(review.outputs.map((output) => output.amountZat).toList(), const [
      70000,
      10000,
    ]);
    expect(
      review.outputs.every(
        (output) => output.memo?.kind == ReviewMemoKind.empty,
      ),
      isTrue,
    );
    expect(
      (native['opaque_zero_outputs'] as List).every(
        (value) =>
            (value as Map<String, dynamic>).keys.toSet().containsAll(const {
              'pool',
              'count',
            }) &&
            value.length == 2,
      ),
      isTrue,
    );
  });
}
