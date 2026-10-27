import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/unified_scan_controller.dart';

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
  setUpAll(loadCaptureFonts);

  for (final viewport in _viewports) {
    testWidgets(
      'all scan states keep one full-range geometry at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final semantics = tester.ensureSemantics();
        final boundary = GlobalKey();

        Future<void> pump(
          ({
            String name,
            String message,
            String? contextLabel,
            double? progress,
            bool verifying,
          })
          state,
        ) async {
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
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
                  onCancel: () async {},
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        ({Rect title, Rect camera, Rect context, Rect message, Rect progress})?
        baseline;
        for (final state in _states) {
          await pump(state);
          final scroll = tester.state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(SingleChildScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          final maximum = scroll.position.maxScrollExtent;
          expect(maximum, 0);
          final geometry = (
            title: tester.getRect(find.text('Scan request')),
            camera: tester.getRect(
              find.byKey(const ValueKey('scan-viewport-square')),
            ),
            context: tester.getRect(
              find.byKey(const ValueKey('shared-scan-context-slot')),
            ),
            message: tester.getRect(
              find.byKey(const ValueKey('shared-scan-message-slot')),
            ),
            progress: tester.getRect(
              find.byKey(const ValueKey('shared-scan-progress')),
            ),
          );
          final expected = baseline;
          if (expected == null) {
            baseline = geometry;
          } else {
            expect(geometry.title, expected.title);
            expect(geometry.camera, expected.camera);
            expect(geometry.context, expected.context);
            expect(geometry.message, expected.message);
            expect(geometry.progress, expected.progress);
          }

          final dock = tester.getRect(
            find.byKey(const ValueKey('shared-scan-action-dock')),
          );
          final actualMessage = tester.getRect(find.text(state.message));
          expect(geometry.camera.width, geometry.camera.height);
          expect(
            geometry.camera.top,
            greaterThanOrEqualTo(geometry.title.bottom),
          );
          expect(geometry.camera.bottom, lessThanOrEqualTo(dock.top));
          expect(
            actualMessage.top,
            greaterThanOrEqualTo(geometry.camera.bottom),
          );
          expect(actualMessage.bottom, lessThanOrEqualTo(dock.top));
          expect(geometry.progress.bottom, lessThanOrEqualTo(dock.top));
          expect(
            find.byKey(const ValueKey('scan-viewport-square')).hitTestable(),
            findsOneWidget,
          );
          expect(find.text(state.message).hitTestable(), findsOneWidget);
          expect(
            find.byKey(const ValueKey('shared-scan-progress')).hitTestable(),
            findsOneWidget,
          );
          expect(find.text('Cancel').hitTestable(), findsOneWidget);
          if (state.contextLabel != null) {
            expect(
              find.text(state.contextLabel!).hitTestable(),
              findsOneWidget,
            );
          }
          if (state.name == 'continuation') {
            final nodes = _semanticsNodes(tester);
            expect(
              nodes.any(
                (node) =>
                    node.label ==
                    'Request 2 of 3. '
                        'Point your camera at the request',
              ),
              isTrue,
            );
          }
          expect(tester.takeException(), isNull);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'shared-scan-${state.name}',
            viewport: viewport,
            primaryControls: const ['Cancel'],
            evidence: {
              'cameraInput': 'synthetic black widget surface',
              'nativeCameraClaimed': false,
              'physicalAndroidSurfaceFlashVerified': false,
              'scrollOffset': scroll.position.pixels,
              'maximumScrollExtent': maximum,
              'contextLabel': state.contextLabel,
              'cameraRect': [
                geometry.camera.left,
                geometry.camera.top,
                geometry.camera.width,
                geometry.camera.height,
              ],
              'messageRect': [
                actualMessage.left,
                actualMessage.top,
                actualMessage.width,
                actualMessage.height,
              ],
              'progressBottom': geometry.progress.bottom,
              'dockTop': dock.top,
            },
            devicePixelRatio: 3,
          );

          expect(
            tester
                .widget<ColoredBox>(
                  find.byKey(const ValueKey('shared-scan-black-backing')),
                )
                .color,
            Colors.black,
          );
          expect(
            tester
                .widget<LinearProgressIndicator>(
                  find.byKey(const ValueKey('shared-scan-progress')),
                )
                .value,
            state.verifying ? 1 : state.progress ?? 0,
          );
        }

        if (viewport.textScale == 2) {
          expect(baseline!.camera.width, greaterThanOrEqualTo(100));
          expect(
            tester.getRect(find.text('Checking this request…')).bottom,
            lessThanOrEqualTo(
              tester
                  .getRect(
                    find.byKey(const ValueKey('shared-scan-action-dock')),
                  )
                  .top,
            ),
          );
        }
        final nodes = _semanticsNodes(tester);
        expect(
          nodes.where(
            (node) =>
                node.label == '0' || node.value == '0' || node.value == '0%',
          ),
          isEmpty,
        );
        semantics.dispose();
      },
    );
  }
}

List<SemanticsNode> _semanticsNodes(WidgetTester tester) {
  // The test binding's pipeline is scoped to this test isolate. The binding's
  // root pipeline can belong to another concurrently executing test.
  // ignore: deprecated_member_use
  final root = tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
  final result = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    result.add(node);
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root);
  return result;
}
