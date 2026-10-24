import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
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

const _states =
    <({String name, String message, String? contextLabel, double? progress})>[
      (
        name: 'neutral',
        message: UnifiedScanController.guidance,
        contextLabel: null,
        progress: null,
      ),
      (
        name: 'selected',
        message: 'Receiving request… 75% estimated',
        contextLabel: null,
        progress: .75,
      ),
      (
        name: 'unsupported',
        message: UnifiedScanController.unsupportedMessage,
        contextLabel: null,
        progress: null,
      ),
      (
        name: 'continuation',
        message: 'Point your camera at the request',
        contextLabel: 'Request 2 of 3',
        progress: null,
      ),
    ];

void main() {
  setUpAll(loadCaptureFonts);

  for (final viewport in _viewports) {
    testWidgets(
      'all scan states keep one full-range geometry at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final semantics = tester.ensureSemantics();
        final boundary = GlobalKey();

        Future<void> pump(
          ({
            String name,
            String message,
            String? contextLabel,
            double? progress,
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
                  onCancel: () async {},
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        final baseline =
            <
              double,
              ({Rect camera, Rect context, Rect message, Rect progress})
            >{};
        double? baselineMaximum;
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
          baselineMaximum ??= maximum;
          expect(maximum, baselineMaximum);
          final offsets = <double>[0, if (maximum > 0) maximum];
          for (final offset in offsets) {
            scroll.position.jumpTo(offset);
            await tester.pump();
            final geometry = (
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
            final expected = baseline[offset];
            if (expected == null) {
              baseline[offset] = geometry;
            } else {
              expect(geometry.camera, expected.camera);
              expect(geometry.context, expected.context);
              expect(geometry.message, expected.message);
              expect(geometry.progress, expected.progress);
            }
            expect(find.text('Cancel').hitTestable(), findsOneWidget);
            expect(tester.takeException(), isNull);
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario:
                  'shared-scan-${state.name}-${offset == 0 ? 'top' : 'bottom'}',
              viewport: viewport,
              primaryControls: const ['Cancel'],
              evidence: {
                'cameraInput': 'synthetic black widget surface',
                'nativeCameraClaimed': false,
                'physicalAndroidSurfaceFlashVerified': false,
                'scrollOffset': offset,
                'maximumScrollExtent': maximum,
                'contextLabel': state.contextLabel,
              },
            );
          }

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
            state.progress ?? 0,
          );
        }

        if (viewport.textScale == 2) {
          expect(baselineMaximum, greaterThan(0));
        }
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
