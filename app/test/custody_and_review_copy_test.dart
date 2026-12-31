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
      AppMessage.accountRevealStorage: 'Account details could not be shown. Keep your secret passphrase and check this vault before trying again.',
      AppMessage.removalCleanupUncertain: 'This removal step could not be closed safely. Keep your secret passphrase and close and reopen the app before continuing.',
    };

    for (final entry in expected.entries) {
      expect(AppCopy.message(entry.key), entry.value);
    }
  });

  test('public facts form one sentence with at most one pool disclosure', () {
    const cases = {
      (0, false, false): null,
      (0, false, true): 'Amounts moving between pools are public.',
      (0, true, false): 'Transparent addresses and amounts are public.',
      (0, true, true): 'Transparent addresses and amounts, along with amounts moving between pools, are public.',
      (1, false, false): 'The recipient’s address and amount are public.',
      (1, false, true): 'The recipient’s address and amount, along with amounts moving between pools, are public.',
      (1, true, false): 'Transparent addresses and amounts for this vault and 1 recipient are public.',
      (1, true, true): 'Transparent addresses and amounts for this vault and 1 recipient, along with amounts moving between pools, are public.',
      (2, false, false):
          'The addresses and amounts for 2 recipients are public.',
      (2, false, true): 'The addresses and amounts for 2 recipients, along with amounts moving between pools, are public.',
      (2, true, false): 'Transparent addresses and amounts for this vault and 2 recipients are public.',
      (2, true, true): 'Transparent addresses and amounts for this vault and 2 recipients, along with amounts moving between pools, are public.',
    };
    for (final entry in cases.entries) {
      final (count, transparent, moves) = entry.key;
      expect(
        ScreenCopy.reviewDisclosure(
          publicCount: count,
          recipientCount: count,
          transparentFunds: transparent,
          movesBetweenPools: moves,
        ),
        entry.value,
        reason: entry.key.toString(),
      );
    }
  });

  test('transparent funding distinguishes public and private recipients', () {
    const cases = {
      (0, 1): 'Transparent addresses and amounts are public. The recipient’s address stays private.',
      (0, 3): 'Transparent addresses and amounts are public. All recipient addresses stay private.',
      (1, 3): 'Transparent addresses and amounts for this vault and 1 recipient are public. The other 2 recipients’ addresses stay private.',
      (2, 3): 'Transparent addresses and amounts for this vault and 2 recipients are public. The other recipient’s address stays private.',
    };
    for (final entry in cases.entries) {
      final (publicCount, recipientCount) = entry.key;
      expect(
        ScreenCopy.reviewDisclosure(
          publicCount: publicCount,
          recipientCount: recipientCount,
          transparentFunds: true,
          movesBetweenPools: false,
        ),
        entry.value,
      );
    }
  });

  test('approved conditional copy remains exact', () {
    expect(
      AppCopy.message(AppMessage.removalUnconfirmed),
      'Vault removal could not be confirmed. Check this vault before trying again.',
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
    expect(ScreenCopy.expiryLabel(42), 'Expires at block');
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
