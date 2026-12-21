import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final scale in [1.0, 2.0]) {
    testWidgets('scanner status clears safely at text scale $scale', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'mini-light',
        size: const Size(375, 812),
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      var closes = 0;
      Widget subject(bool online) => MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SharedScanViewport(
            fullScreen: true,
            connectionStatus: online ? ScreenCopy.connectedToNetwork : null,
            maxSide: 375,
            maxHeight: 812,
            camera: const ColoredBox(color: Colors.black),
            message: 'Point your camera at the request',
            closeControl: TextButton(
              onPressed: () => closes++,
              child: const Text('Close scan'),
            ),
          ),
        ),
      );
      await tester.pumpWidget(subject(true));
      await tester.pump(const Duration(seconds: 1));
      final banner = find.byKey(const ValueKey('scan-connection-warning'));
      expect(banner, findsOneWidget);
      expect(find.text(ScreenCopy.connectedToNetwork), findsOneWidget);
      expect(tester.getRect(banner).top, greaterThanOrEqualTo(59));
      expect(
        tester.getRect(banner).bottom,
        lessThan(tester.getRect(find.text(ScreenCopy.scanRequest)).top),
      );
      expect(find.text('Close scan').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Close scan'));
      expect(closes, 1);
      await tester.pumpWidget(subject(false));
      await tester.pump(const Duration(seconds: 1));
      expect(banner, findsNothing);
      expect(find.text(ScreenCopy.connectedToNetwork), findsNothing);
      expect(find.text('Close scan').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
