import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/unified_scan_controller.dart';
import 'package:vault/ui/copy/screen_copy.dart';

import 'support/design_capture.dart';

const _viewports = <CaptureViewport>[
  (
    name: '375-light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375-dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320-short-light',
    size: Size(320, 568),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '320-short-dark',
    size: Size(320, 568),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '375-short-light',
    size: Size(375, 667),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375-short-dark',
    size: Size(375, 667),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320-200-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final _states =
    <
      ({
        String name,
        String message,
        String? contextLabel,
        double? progress,
        bool verifying,
      })
    >[
      (
        name: 'neutral',
        message: controllerMessageText(UnifiedScanController.guidance),
        contextLabel: null,
        progress: null,
        verifying: false,
      ),
      (
        name: 'selected',
        message: 'Receiving request… 75% estimated',
        contextLabel: null,
        progress: .75,
        verifying: false,
      ),
      (
        name: 'unsupported',
        message: controllerMessageText(
          UnifiedScanController.unsupportedMessage,
        ),
        contextLabel: null,
        progress: null,
        verifying: false,
      ),
      (
        name: 'continuation',
        message: 'Point your camera at the request',
        contextLabel: 'Request 2 of 3',
        progress: null,
        verifying: false,
      ),
      (
        name: 'verifying',
        message: 'Checking this request…',
        contextLabel: 'Request 2 of 3',
        progress: null,
        verifying: true,
      ),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final viewport in _viewports) {
    testWidgets(
      'scan keeps camera stable and progress below it at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        var cancellations = 0;
        Rect? camera;
        for (final state in _states) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              home: SharedScanPresentation(
                camera: const ColoredBox(
                  key: ValueKey('honest-synthetic-camera'),
                  color: Colors.black,
                ),
                message: state.message,
                contextLabel: state.contextLabel,
                progress: state.progress,
                verifying: state.verifying,
                onCancel: () async {
                  cancellations++;
                },
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          final current = tester.getRect(
            find.byKey(const ValueKey('scan-viewport-square')),
          );
          camera ??= current;
          expect(
            current,
            camera,
            reason:
                'Selecting a request must not resize/reposition the camera.',
          );
          expect(current.width, current.height);
          expect(current.width, greaterThanOrEqualTo(120));
          final progress = tester.getRect(
            find.byKey(const ValueKey('shared-scan-progress')),
          );
          expect(progress.width, 160);
          expect(progress.top, greaterThan(current.bottom));
          expect(progress.height, 4);
          expect(
            tester
                .widget<LinearProgressIndicator>(
                  find.byKey(const ValueKey('shared-scan-progress')),
                )
                .value,
            state.verifying ? 1 : state.progress ?? 0,
          );
          expect(
            find.byKey(const ValueKey('honest-synthetic-camera')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('shared-scan-action-dock')),
            findsNothing,
          );
          final close = find.byTooltip(ScreenCopy.cancelScan);
          expect(close.hitTestable(), findsOneWidget);
          expect(tester.getSize(close), const Size(44, 44));
          await tester.tap(close);
          expect(cancellations, greaterThan(0));
          final status = state.verifying
              ? state.message
              : ScreenCopy.receivingRequest(
                  ((state.progress ?? 0) * 100).floor(),
                );
          expect(find.text(status), findsOneWidget);
          expect(find.text(ScreenCopy.scanKeepCameraGuidance), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
}
