import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/design_capture.dart';

void main() {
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
}
