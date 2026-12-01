import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native catalogue values agree across platforms', () {
    final ios = jsonDecode(
      File('ios/Runner/Localizable.xcstrings').readAsStringSync(),
    ) as Map<String, dynamic>;
    final android = File('android/app/src/main/res/values/strings.xml')
        .readAsStringSync();
    const keys = [
      'native_recovery_protecting_title',
      'native_passphrase_invalid',
      'native_passphrase_mismatch',
      'native_passphrase_too_long',
      'native_recovery_quiz_check_paper',
      'native_recovery_quiz_check_paper_body',
    ];
    for (final (iosKey, androidKey, text) in [
      (
        'native_multi_wallet_pin_delete_prompt',
        'native_wallet_remove',
        'Enter this vault’s passcode',
      ),
      (
        'native_multi_wallet_pin_authorize_prompt',
        'native_wallet_reauthorize',
        'Enter your PIN',
      ),
    ]) {
      final iosText =
          ios['strings'][iosKey]['localizations']['en']['stringUnit']['value'];
      final match = RegExp('<string name="$androidKey">([^<]+)</string>')
          .firstMatch(android);
      expect(iosText, text);
      expect(match?.group(1), text);
    }
    for (final key in keys) {
      final value =
          ios['strings'][key]['localizations']['en']['stringUnit']['value'];
      final match = RegExp('<string name="$key">([^<]+)</string>')
          .firstMatch(android);
      expect(match, isNotNull, reason: key);
      expect(value, match!.group(1), reason: key);
      if (key == 'native_recovery_quiz_check_paper') {
        expect(value, 'Check your paper');
      }
    }
  });
}
