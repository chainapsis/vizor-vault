import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A public OS geometry fixture; it grants no input or operation authority.
Future<void> announceKeyboardFrame(
  WidgetTester tester, {
  required double startInset,
  required double endInset,
}) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'com.keplr.vizor.vault/keyboard_toolbar',
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('keyboardFrame', {
        'startInset': startInset,
        'endInset': endInset,
      }),
    ),
    (_) {},
  );
}
