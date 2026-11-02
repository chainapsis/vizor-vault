import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_spend_review.dart';
import 'package:vault/data/review_memo.dart';
import 'package:vault/data/spend_review.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/screen_copy.dart';

List<int> _hex(String value) => [
  for (var index = 0; index < value.length; index += 2)
    int.parse(value.substring(index, index + 2), radix: 16),
];

void main() {
  test('approved storage and custody messages omit internal terminology', () {
    const expected = <AppMessage, String>{
      AppMessage.setupUnverified: 'Wallet setup could not be confirmed. Keep your recovery words and check this wallet before continuing.',
      AppMessage.establishedWalletMissing: 'The wallet on this phone is no longer available. Keep your recovery words before choosing a recovery option.',
      AppMessage.establishedProfileChanged: 'This phone’s wallet protection has changed. Keep your recovery words and check this wallet before continuing.',
      AppMessage.setupIncomplete:
          'Wallet setup did not finish. Check this wallet before trying again.',
      AppMessage.setupInterrupted:
          'Wallet setup did not finish. Start again when you’re ready.',
      AppMessage.setupCleanupUncertain: 'This setup step could not be closed safely. Close and reopen the app before trying again.',
      AppMessage.custodyCleanupUncertain: 'This step could not be closed safely. Close and reopen the app before continuing.',
      AppMessage.phraseIncompleteStorage: 'Recovery words could not be shown. Check this wallet before continuing.',
      AppMessage.accountRevealStorage: 'Account details could not be shown. Keep your recovery words and check this wallet before trying again.',
      AppMessage.removalCleanupUncertain: 'This removal step could not be closed safely. Keep your recovery words and close and reopen the app before continuing.',
    };

    for (final entry in expected.entries) {
      expect(AppCopy.message(entry.key), entry.value);
    }
  });

  test('approved conditional copy remains exact', () {
    expect(ScreenCopy.androidScreenLockOff, 'Screen lock is off');
    expect(ScreenCopy.iosPasscodeOff, 'Screen lock is off');
    expect(
      ScreenCopy.screenLockRecoveryWarning,
      'Set a screen lock in this phone’s Settings, then try again.',
    );
    expect(
      AppCopy.message(AppMessage.removalUnconfirmed),
      'Wallet removal could not be confirmed. Check this wallet before trying again.',
    );
    expect(
      AppCopy.message(AppMessage.phraseUnavailable),
      'Recovery words can’t be shown from this installation. Restore using your recovery words.',
    );
    expect(
      ScreenCopy.signedResponseExpiredBody,
      'This response is no longer available on this phone. Start a new request in your wallet app.',
    );
    expect(
      ScreenCopy.wrongNetworkCause,
      'This request uses a different network. Match the network in Vault Settings and your wallet app.',
    );
    expect(
      ScreenCopy.wrongAddressNetworkBody('Mainnet'),
      'This address uses a different network. Match the network in Vault Settings and your wallet app.',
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

  test('actual native review keeps opaque zero facts typed and bounded', () {
    final source = File('test/fixtures/vault2084_opaque_native_review.json')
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
