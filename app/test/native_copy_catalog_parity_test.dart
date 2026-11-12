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
      'native_recovery_backup_not_confirmed',
      'native_recovery_confirmation_exhausted',
    ];
    final pinTitle =
        ios['strings']['native_multi_wallet_pin_delete_prompt']['localizations']['en']['stringUnit']['value'];
    final androidPinTitle = RegExp(
      '<string name="native_wallet_reauthorize">([^<]+)</string>',
    ).firstMatch(android);
    expect(pinTitle, 'Enter this wallet’s passcode');
    expect(androidPinTitle?.group(1), pinTitle);
    for (final key in keys) {
      final value =
          ios['strings'][key]['localizations']['en']['stringUnit']['value'];
      final match = RegExp('<string name="$key">([^<]+)</string>')
          .firstMatch(android);
      expect(match, isNotNull, reason: key);
      expect(value, match!.group(1), reason: key);
      if (key == 'native_recovery_backup_not_confirmed') {
        expect(value, 'Backup not confirmed');
      }
    }
  });
}
