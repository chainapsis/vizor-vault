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
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320-200-dark',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

void main() {
  setUpAll(loadCaptureFonts);

  for (final viewport in _viewports) {
    testWidgets(
      'neutral and selected scans keep one geometry at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final semantics = tester.ensureSemantics();
        final boundary = GlobalKey();

        Future<void> pump({
          required String message,
          required double? progress,
        }) async {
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
                  message: message,
                  progress: progress,
                  onCancel: () async {},
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        await pump(message: UnifiedScanController.guidance, progress: null);
        final neutralCamera = tester.getRect(
          find.byKey(const ValueKey('scan-viewport-square')),
        );
        final neutralMessage = tester.getRect(
          find.byKey(const ValueKey('shared-scan-message-slot')),
        );
        final neutralProgress = tester.getRect(
          find.byKey(const ValueKey('shared-scan-progress')),
        );
        expect(
          tester
              .widget<ColoredBox>(
                find.byKey(const ValueKey('shared-scan-black-backing')),
              )
              .color,
          Colors.black,
        );
        final nodes = _semanticsNodes(tester);
        expect(
          nodes.any((node) => node.label == UnifiedScanController.guidance),
          isTrue,
        );
        expect(
          nodes.where(
            (node) =>
                node.label == '0' || node.value == '0' || node.value == '0%',
          ),
          isEmpty,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'shared-scan-neutral',
          viewport: viewport,
          primaryControls: const ['Cancel'],
          evidence: const {
            'cameraInput': 'synthetic black widget surface',
            'nativeCameraClaimed': false,
          },
        );

        await pump(message: 'Receiving request… 75% estimated', progress: .75);
        expect(
          tester.getRect(find.byKey(const ValueKey('scan-viewport-square'))),
          neutralCamera,
        );
        expect(
          tester.getRect(
            find.byKey(const ValueKey('shared-scan-message-slot')),
          ),
          neutralMessage,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('shared-scan-progress'))),
          neutralProgress,
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byKey(const ValueKey('shared-scan-progress')),
              )
              .value,
          .75,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'shared-scan-selected',
          viewport: viewport,
          primaryControls: const ['Cancel'],
          evidence: const {
            'cameraInput': 'synthetic black widget surface',
            'nativeCameraClaimed': false,
            'fragmentProgress': .75,
          },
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
