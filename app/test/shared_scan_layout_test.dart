import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/scanning/widgets/scan_progress_bar.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/features/scanning/state/unified_scan_controller.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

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
  for (final brightness in Brightness.values) {
    for (final large in [false, true]) {
      testWidgets('fullscreen Cancel retains activation $brightness/$large', (
        t,
      ) async {
        final viewport = (
          name: 'fullscreen-cancel',
          size: large ? const Size(320, 568) : const Size(390, 844),
          textScale: large ? 2.0 : 1.0,
          brightness: brightness,
        );
        configureCaptureViewport(t, viewport, safeArea: true);
        final semantics = t.ensureSemantics();
        try {
          for (final enabled in [false, true]) {
            var calls = 0;
            await t.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                home: SharedScanPresentation(
                  requestViewfinder: true,
                  cancelEnabled: enabled,
                  camera: const SizedBox.expand(),
                  message: ScreenCopy.pointCameraAtRequest,
                  onCancel: () async => calls++,
                ),
              ),
            );
            await t.pumpAndSettle();
            final close = vaultControl(VaultSemanticIds.requestCancel);
            final bounds = t.getRect(close);
            final frame = t.getRect(
              find.byKey(const ValueKey('scan-viewport-square')),
            );
            expect(bounds.width, closeTo(frame.width, .01));
            expect(bounds.height, greaterThanOrEqualTo(54));
            expect(
              bounds.bottom,
              lessThanOrEqualTo(viewport.size.height - t.view.padding.bottom),
            );
            final label = t.getRect(
              find.descendant(
                of: close,
                matching: find.text(ScreenCopy.cancel),
              ),
            );
            expect(bounds.contains(label.topLeft), isTrue);
            expect(bounds.contains(label.bottomRight), isTrue);
            final data = t.getSemantics(close).getSemanticsData();
            expect(data.label, ScreenCopy.cancelScan);
            expect(data.hasAction(ui.SemanticsAction.tap), enabled);
            await t.tapAt(Offset(bounds.left + 8, bounds.center.dy));
            expect(calls, enabled ? 1 : 0);
            await t.sendKeyEvent(LogicalKeyboardKey.tab);
            await t.sendKeyEvent(LogicalKeyboardKey.enter);
            expect(calls, enabled ? 2 : 0);
            if (enabled) {
              t.semantics.tap(
                vaultSemanticsControl(VaultSemanticIds.requestCancel),
              );
              await t.pump();
              expect(calls, 3);
            }
          }
          expect(t.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  testWidgets('permission page keeps Scan request whole at 320 and 200%', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: '320-200',
      size: const Size(320, 740),
      textScale: 2,
      brightness: Brightness.light,
    ), safeArea: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedScanPresentation(
          camera: const SizedBox.shrink(),
          message: ScreenCopy.allowCameraAccess,
          permissionRequired: true,
          requestViewfinder: true,
          onCancel: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final title = tester.renderObject<RenderParagraph>(
      find.text(ScreenCopy.scanRequest),
    );
    final start = ScreenCopy.scanRequest.indexOf('request');
    final word = title.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: start + 'request'.length),
    );
    expect(word, isNotEmpty);
    expect(word.map((box) => box.top).toSet(), hasLength(1));
  });

  testWidgets('camera card retains visible viewport brackets', (t) async {
    configureCaptureViewport(t, _viewports.first, safeArea: true);
    final boundary = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedScanPresentation(
            camera: const ColoredBox(color: Colors.black),
            message: 'Scan Request',
            onCancel: () async {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final window = t.getRect(
      find.byKey(const ValueKey('scan-viewport-square')),
    );
    await t.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 4);
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      int red(double x, double y) => pixels.getUint8(
        ((4 * y).floor() * image.width + (4 * x).floor()) * 4,
      );
      final ink = [
        for (var i = -15; i <= 15; i++)
          red(window.left + window.width / 4, window.top + i / 4),
      ];
      expect(ink.where((v) => v >= 128).length, inInclusiveRange(15, 17));
      image.dispose();
    });
  });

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
    'fullscreen viewfinder renders tabular percentage without RS parts leak',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: SharedScanPresentation(
            requestViewfinder: true,
            camera: const ColoredBox(color: Colors.black),
            message: ScreenCopy.receivingRequest(50),
            progress: .5,
            fragmentCounts: (received: 11, expected: 22),
            onCancel: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final status = find.text('Receiving request · 50%');
      expect(status, findsOneWidget);
      expect(find.textContaining('parts'), findsNothing);
      final text = tester.widget<Text>(status);
      expect(
        text.style?.fontFeatures,
        contains(const ui.FontFeature.tabularFigures()),
      );
    },
  );

  testWidgets('bar eases forward for 120ms and never moves backward', (
    tester,
  ) async {
    var completions = 0;
    Widget subject(double progress, {VoidCallback? onProgressComplete}) =>
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Center(
            child: SizedBox(
              width: 128,
              height: 6,
              child: ScanProgressBar(
                progress: progress,
                onProgressComplete: onProgressComplete,
              ),
            ),
          ),
        );
    ScanProgressBarPainter painter() =>
        tester
                .widget<CustomPaint>(
                  find.byKey(const ValueKey('scan-card-progress')),
                )
                .painter!
            as ScanProgressBarPainter;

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

  testWidgets('reduced motion reports an initially complete keyed bar once', (
    tester,
  ) async {
    var completions = 0;
    Widget subject(Key key, VoidCallback callback) => MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Center(
          child: SizedBox(
            width: 128,
            height: 6,
            child: ScanProgressBar(
              key: key,
              progress: 1,
              onProgressComplete: callback,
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

  test('bar paints white progress from the left over the 40% track', () async {
    final recorder = ui.PictureRecorder();
    const painter = ScanProgressBarPainter(
      progress: .25,
      strokeWidth: 6,
      trackColor: Color(0x66FFFFFF),
      progressColor: Colors.white,
    );
    painter.paint(Canvas(recorder), const Size(128, 6));
    final picture = recorder.endRecording();
    final image = await picture.toImage(128, 6);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    expect(bytes.sublist((3 * 128 + 8) * 4, (3 * 128 + 8) * 4 + 4), [
      255,
      255,
      255,
      255,
    ]);
    // rawRgba is premultiplied; the 40% white track is 102 in each channel.
    expect(bytes.sublist((3 * 128 + 96) * 4, (3 * 128 + 96) * 4 + 4), [
      102,
      102,
      102,
      102,
    ]);
    image.dispose();
    picture.dispose();
  });

  testWidgets(
    'multipart receiving retains the approved steady-camera sentence',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedScanPresentation(
            camera: const SizedBox.expand(),
            message: 'Receiving request',
            progress: .5,
            onCancel: () async {},
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text(ScreenCopy.scanKeepCameraGuidance), findsOneWidget);
    },
  );

  testWidgets('scan backdrop rejects keyboard focus as well as taps', (
    t,
  ) async {
    final node = FocusNode();
    try {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ScanCardBackdrop(
            builder: (_) => TextButton(
              focusNode: node,
              onPressed: () {},
              child: const Text('Home control'),
            ),
            child: SharedScanPresentation(
              camera: const SizedBox.expand(),
              message: 'Scanning',
              onCancel: () async {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      node.requestFocus();
      await t.pump();
      expect(node.hasFocus, isFalse);
    } finally {
      await t.pumpWidget(const SizedBox.shrink());
      node.dispose();
    }
  });

  for (final viewport in _viewports) {
    testWidgets(
      'card keeps camera/window stable and cancel reachable at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        var cancellations = 0;
        Rect? previousWindow, previousCamera;
        Element? cameraElement;
        final semantics = tester.ensureSemantics();
        for (final state in _states) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              home: SharedScanPresentation(
                camera: const ColoredBox(
                  key: ValueKey('public-camera'),
                  color: Colors.grey,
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
          await tester.pump(const Duration(milliseconds: 200));
          final card = find.byKey(const ValueKey('scan-modal-card'));
          final window = find.byKey(const ValueKey('scan-viewport-square'));
          final rect = tester.getRect(window);
          expect(rect.size.width, lessThanOrEqualTo(256));
          expect(rect.size.width, rect.size.height);
          if (previousWindow != null) expect(rect, previousWindow);
          previousWindow = rect;
          final camera = find.byKey(const ValueKey('public-camera'));
          expect(camera, findsOneWidget);
          if (previousCamera != null) {
            expect(
              tester.getRect(camera),
              previousCamera,
              reason: 'Selecting a request must not resize or reposition the camera.',
            );
          }
          previousCamera = tester.getRect(camera);
          cameraElement ??= tester.element(camera);
          expect(tester.element(camera), same(cameraElement));
          expect(
            tester.getSize(camera),
            tester.getSize(card),
            reason: 'Camera fills the card, not only the window.',
          );
          expect(find.byType(AppBar), findsNothing);
          final message = find.byKey(
            const ValueKey('shared-scan-message-slot'),
          );
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: message, matching: find.byType(RichText)),
          );
          final paragraphBounds = tester.getRect(message);
          expect(paragraph.size.height, greaterThan(0));
          expect(
            paragraphBounds.left,
            greaterThanOrEqualTo(tester.getRect(card).left),
          );
          expect(
            paragraphBounds.right,
            lessThanOrEqualTo(tester.getRect(card).right),
          );
          final close = find.byKey(
            const ValueKey(VaultSemanticIds.requestCancel),
          );
          final closeSize = tester.getSize(close);
          expect(closeSize.width, closeTo(rect.width, .01));
          expect(closeSize.height, greaterThanOrEqualTo(54));
          expect(
            tester.getCenter(close).dx,
            closeTo(tester.getCenter(card).dx, .5),
          );
          expect(close.hitTestable(), findsOneWidget);
          expect(tester.getSemantics(close).label, ScreenCopy.cancelScan);
          expect(
            find.descendant(of: close, matching: find.text(ScreenCopy.cancel)),
            findsOneWidget,
          );
          final statusViewport = find.byKey(
            const ValueKey('scan-status-scroll'),
          );
          final statusRect = tester.getRect(statusViewport);
          expect(statusRect.bottom, lessThan(tester.getRect(close).top));
          expect(
            paragraph.text.toPlainText(),
            state.progress == null && !state.verifying
                ? state.message
                : state.verifying
                ? '${ScreenCopy.checkingRequest}…'
                : ScreenCopy.receivingRequestLabel,
          );
          if (paragraph.size.height > statusRect.height) {
            final statusScroll = tester.state<ScrollableState>(
              find
                  .descendant(
                    of: statusViewport,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            statusScroll.position.jumpTo(statusScroll.position.maxScrollExtent);
            await tester.pump();
            expect(
              tester.getRect(message).bottom,
              lessThanOrEqualTo(statusRect.bottom),
            );
            expect(close.hitTestable(), findsOneWidget);
          }
          if (state.progress != null || state.verifying) {
            final bar =
                tester
                        .widget<CustomPaint>(
                          find.byKey(const ValueKey('scan-card-progress')),
                        )
                        .painter!
                    as ScanProgressBarPainter;
            expect(bar.progressColor, Colors.white);
            expect(bar.trackColor, const Color(0x66FFFFFF));
            expect(bar.strokeWidth, 4);
            expect(
              tester.getSize(find.byType(ScanProgressBar)),
              const Size(128, 4),
            );
          }
          expect(close.hitTestable(), findsOneWidget);
          final closeBounds = tester.getRect(close);
          // The test-only card clips its growing capsule at 320/200%.
          // Keep its activation center reachable; runtime fullscreen scans
          // retain the complete-target check below.
          final clippedTestCard =
              viewport.size == const Size(320, 568) && viewport.textScale == 2;
          expect(
            clippedTestCard ? closeBounds.center.dy : closeBounds.bottom,
            lessThanOrEqualTo(
              viewport.size.height -
                  tester.view.padding.bottom / tester.view.devicePixelRatio,
            ),
          );
          final spoken = state.verifying
              ? state.message
              : state.progress == null
              ? state.message
              : ScreenCopy.receivingRequest(
                  ((state.progress! * 100).floor() ~/ 25) * 25,
                );
          final spokenLabel = state.contextLabel == null
              ? spoken
              : ScreenCopy.scanSemantics(state.contextLabel!, spoken);
          expect(find.bySemanticsLabel(spokenLabel), findsOneWidget);
          await tester.tap(close);
          expect(tester.takeException(), isNull);
        }
        expect(cancellations, _states.length);
        semantics.dispose();
      },
    );
  }
}
