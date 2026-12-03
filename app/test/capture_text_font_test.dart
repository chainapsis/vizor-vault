import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets('capture rejects fallback to the Flutter test font', (
    tester,
  ) async {
    final boundary = GlobalKey();
    Future<void> mount(String family) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: boundary,
          child: Text(
            'Transaction details',
            style: TextStyle(fontFamily: family),
          ),
        ),
      ),
    );

    await mount('Missing capture font');
    expect(() => requireCaptureTextFonts(tester, boundary), throwsStateError);
    await mount('Roboto');
    expect(() => requireCaptureTextFonts(tester, boundary), returnsNormally);
  });

  if (Platform.isMacOS &&
      (const bool.fromEnvironment('VAULT_CAPTURE_RULES') ||
          const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isNotEmpty)) {
    testWidgets('macOS capture resolves the product Menlo address face', (
      tester,
    ) async {
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: const Scaffold(body: AddressBlock('Public address fixture')),
          ),
        ),
      );
      expect(() => requireCaptureTextFonts(tester, boundary), returnsNormally);
    });
  }
}
