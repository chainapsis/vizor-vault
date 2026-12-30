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
    const keys = ['native_recovery_protecting_title'];
    for (final key in keys) {
      final value =
          ios['strings'][key]['localizations']['en']['stringUnit']['value'];
      final match = RegExp('<string name="$key"[^>]*>([^<]+)</string>')
          .firstMatch(android);
      expect(match, isNotNull, reason: key);
      expect(value, match!.group(1), reason: key);
    }
  });
}
