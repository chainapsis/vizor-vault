import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/scan_progress_ring.dart';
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
        name: 'permission',
        message: ScreenCopy.allowCameraAccess,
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
  test(
    'spoken scan progress is bucketed while visual percentage stays exact',
    () {
      for (final percent in [1, 24, 25, 26, 49, 50, 99, 100]) {
        final view = SharedScanViewport(
          camera: const SizedBox(),
          message: 'Scanning',
          progress: percent / 100,
        );
        expect(view.displayPercent, percent);
        expect(
          view.semanticsMessage,
          ScreenCopy.receivingRequest((percent ~/ 25) * 25),
        );
      }
      const checking = SharedScanViewport(
        camera: SizedBox(),
        message: 'Checking request',
        progress: 1,
        verifying: true,
      );
      expect(checking.semanticsMessage, 'Checking request');
      expect(checking.statusLabel, 'Checking request');
      const next = SharedScanViewport(
        camera: SizedBox(),
        message: 'Point camera',
      );
      expect(next.semanticsMessage, 'Point camera');
    },
  );

  testWidgets(
    'long payment-link status paints fully above guidance at 320/200',
    (tester) async {
      const viewport = (
        name: '320-200-light',
        size: Size(320, 568),
        textScale: 2.0,
        brightness: Brightness.light,
      );
      configureCaptureViewport(tester, viewport, safeArea: true);
      final message = controllerMessageText(
        UnifiedScanController.paymentLinkMessage,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedScanPresentation(
            camera: const ColoredBox(color: Colors.black),
            message: message,
            onCancel: () async {},
          ),
        ),
      );
      await tester.pump();

      final messageText = find.byKey(
        const ValueKey('shared-scan-message-slot'),
      );
      final statusBox = find.byWidgetPredicate(
        (widget) =>
            widget is SizedBox &&
            widget.child is Text &&
            (widget.child! as Text).key ==
                const ValueKey('shared-scan-message-slot'),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: messageText, matching: find.byType(RichText)),
      );
      const lastSentence = 'Show the plain address QR in your wallet app.';
      final sentenceStart = message.indexOf(lastSentence);
      expect(sentenceStart, greaterThanOrEqualTo(0));
      final sentenceBoxes = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: sentenceStart,
          extentOffset: sentenceStart + lastSentence.length,
        ),
      );
      final statusRect = tester.getRect(statusBox);
      final messageRect = tester.getRect(messageText);
      final guidanceRect = tester.getRect(
        find.text(ScreenCopy.scanKeepCameraGuidance),
      );

      expect(sentenceBoxes, isNotEmpty);
      expect(
        sentenceBoxes.every(
          (box) =>
              box.top >= 0 && box.bottom <= tester.getSize(statusBox).height,
        ),
        isTrue,
      );
      expect(messageRect.top, greaterThanOrEqualTo(statusRect.top));
      expect(messageRect.bottom, lessThanOrEqualTo(statusRect.bottom));
      expect(statusRect.bottom, lessThan(guidanceRect.top));
      expect(find.text(message), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  test('ring path starts at top centre and advances clockwise', () {
    const painter = ScanProgressPainter(
      progress: .25,
      strokeWidth: 5,
      trackColor: Color(0xFFE1E1E1),
      progressColor: Color(0xFF2E3232),
    );
    final metric = painter
        .perimeterPath(const Size.square(358))
        .computeMetrics()
        .single;
    final start = metric.getTangentForOffset(0)!;
    final quarter = metric.getTangentForOffset(metric.length * .25)!;

    expect(start.position.dx, closeTo(179, .01));
    expect(start.position.dy, closeTo(2.5, .01));
    expect(start.vector.dx, greaterThan(0));
    expect(quarter.position.dx, closeTo(355.5, .01));
    expect(quarter.position.dy, closeTo(179, .01));
    expect(quarter.vector.dy, greaterThan(0));
  });

  testWidgets('ring eases forward for 120ms and never moves backward', (
    tester,
  ) async {
    var completions = 0;
    Widget subject(double progress, {VoidCallback? onProgressComplete}) =>
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Center(
            child: SizedBox.square(
              dimension: 358,
              child: ScanProgressRing(
                progress: progress,
                onProgressComplete: onProgressComplete,
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        );
    ScanProgressPainter painter() =>
        tester
                .widget<CustomPaint>(
                  find.byKey(const ValueKey('shared-scan-progress-ring')),
                )
                .painter!
            as ScanProgressPainter;

    await tester.pumpWidget(subject(0));
    await tester.pumpWidget(subject(.8));
    await tester.pump(const Duration(milliseconds: 60));
    expect(painter().progress, allOf(greaterThan(0), lessThan(.8)));
    await tester.pump(const Duration(milliseconds: 60));
    expect(painter().progress, closeTo(.8, .001));

    await tester.pumpWidget(subject(.2));
    await tester.pump(const Duration(milliseconds: 200));
    expect(painter().progress, closeTo(.8, .001));

    await tester.pumpWidget(
      subject(1, onProgressComplete: () => completions++),
    );
    await tester.pump(const Duration(milliseconds: 121));
    expect(painter().progress, closeTo(1, .001));
    await tester.pump();
    expect(completions, 1);

    await tester.pumpWidget(
      subject(1, onProgressComplete: () => completions += 10),
    );
    await tester.pump();
    expect(completions, 1, reason: 'A recreated callback is not a new scan.');
  });

  testWidgets('reduced motion reports an initially complete keyed ring once', (
    tester,
  ) async {
    var completions = 0;
    Widget subject(Key key, VoidCallback callback) => MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Center(
          child: SizedBox.square(
            dimension: 358,
            child: ScanProgressRing(
              key: key,
              progress: 1,
              onProgressComplete: callback,
              child: const ColoredBox(color: Colors.black),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(
      subject(const ValueKey('scan-a'), () => completions++),
    );
    expect(completions, 1);
    await tester.pumpWidget(
      subject(const ValueKey('scan-a'), () => completions += 10),
    );
    await tester.pump();
    expect(completions, 1);

    await tester.pumpWidget(
      subject(const ValueKey('scan-b'), () => completions++),
    );
    expect(completions, 2, reason: 'A new logical scan key resets completion.');
  });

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
          final ring = tester.getRect(
            find.byKey(const ValueKey('shared-scan-progress-ring')),
          );
          expect(ring.width, current.width + 16);
          expect(ring.height, current.height + 16);
          expect(ring.center, current.center);
          expect(find.byType(LinearProgressIndicator), findsNothing);
          final ringPainter =
              tester
                      .widget<CustomPaint>(
                        find.byKey(const ValueKey('shared-scan-progress-ring')),
                      )
                      .painter!
                  as ScanProgressPainter;
          expect(ringPainter.strokeWidth, 5);
          expect(
            ringPainter.trackColor,
            viewport.brightness == Brightness.dark
                ? const Color(0xFF2D3232)
                : const Color(0xFFE1E1E1),
          );
          expect(
            ringPainter.progressColor,
            viewport.brightness == Brightness.dark
                ? const Color(0xFFF7F7F7)
                : const Color(0xFF2E3232),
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
          final percent = state.verifying
              ? 100
              : state.progress == null
              ? null
              : (state.progress! * 100).floor();
          if (percent == null) {
            expect(find.text(state.message), findsOneWidget);
            expect(
              find.text(ScreenCopy.scanKeepCameraGuidance),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('shared-scan-progress-percent')),
              findsNothing,
            );
          } else {
            expect(find.text('$percent%'), findsOneWidget);
            expect(
              find.text(
                state.verifying
                    ? ScreenCopy.checkingRequest
                    : ScreenCopy.receivingRequestLabel,
              ),
              findsOneWidget,
            );
            expect(find.text(ScreenCopy.scanKeepCameraGuidance), findsNothing);
            final semantics = state.verifying
                ? state.message
                : ScreenCopy.receivingRequest((percent ~/ 25) * 25);
            final semanticsLabel = state.contextLabel == null
                ? semantics
                : ScreenCopy.scanSemantics(state.contextLabel!, semantics);
            expect(find.bySemanticsLabel(semanticsLabel), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
}
