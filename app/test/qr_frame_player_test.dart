import 'dart:ui' show SemanticsAction;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/vault_icon_finders.dart';

List<QrFrame> _frames(int count) => List.generate(
  count,
  (_) => QrFrame.fromNativeBytes(21, Uint8List(QrFrame.byteLength(21))),
);

Widget _host(
  List<QrFrame> frames, {
  double maxWidth = 300,
  double scale = 1,
  bool Function()? isClosed,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: MediaQuery.withClampedTextScaling(
    minScaleFactor: scale,
    maxScaleFactor: scale,
    child: Scaffold(
      body: ListView(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: QrFramePlayer(
                frames: frames,
                isClosed: isClosed ?? () => false,
                label: 'Signed response QR',
                semanticsIdentifierForPosition:
                    VaultSemanticIds.qrResponseFrame,
              ),
            ),
          ),
        ],
      ),
    ),
  ),
);

Widget _responseHost({
  int count = 2,
  bool playing = false,
  double side = 358,
  double scale = 1,
  VoidCallback? onTogglePlaying,
  VoidCallback? onNext,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: MediaQuery.withClampedTextScaling(
    minScaleFactor: scale,
    maxScaleFactor: scale,
    child: Scaffold(
      body: ListView(
        children: [
          Center(
            child: ResponseQrPresentation(
              side: side,
              index: 0,
              count: count,
              playing: playing,
              onTogglePlaying: onTogglePlaying ?? () {},
              onNext: onNext ?? () {},
              plate: VaultQrPlate(
                size: side,
                padding: 20,
                child: const ColoredBox(
                  key: ValueKey('test-response-qr-canvas'),
                  color: Colors.black,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  ),
);

final _plate = find.byWidgetPredicate(
  (widget) => widget is CustomPaint && widget.painter is QrMatrixPainter,
);
final _bar = find.byKey(const ValueKey('qr-frame-controls'));
final _playPause = find.byKey(const ValueKey('qr-frame-play-pause'));
final _next = find.byKey(const ValueKey('qr-frame-next'));

void _expectBarUnderPlate(WidgetTester tester, {required double side}) {
  final plate = tester.getRect(find.byKey(const ValueKey('qr-plate-square')));
  final code = tester.getRect(_plate);
  expect(code.width, side - 56);
  expect(code.height, side - 56);
  expect(code.left - plate.left, 28);
  expect(code.top - plate.top, 28);
  final bar = tester.getRect(_bar);
  expect(plate.width, side);
  expect(plate.height, side);
  expect(bar.width, closeTo(plate.width, 1));
  expect(bar.left, closeTo(plate.left, 1));
  expect(bar.top, greaterThanOrEqualTo(plate.bottom));
  expect(bar.overlaps(plate), isFalse);
  for (final button in [_playPause, _next]) {
    final rect = tester.getRect(button);
    expect(rect.width, greaterThanOrEqualTo(48));
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(rect.overlaps(plate), isFalse);
    expect(rect.left, greaterThanOrEqualTo(bar.left));
    expect(rect.right, lessThanOrEqualTo(bar.right));
    expect(rect.bottom, lessThanOrEqualTo(bar.bottom));
  }
}

void main() {
  for (final direction in TextDirection.values) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('expanded QR gap follows TextButton.icon $direction/$scale', (
        t,
      ) async {
        const referenceIcon = ValueKey('reference-icon');
        const referenceLabel = ValueKey('reference-label');
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Directionality(
                textDirection: direction,
                child: Scaffold(
                  body: Column(
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          minimumSize: const Size.square(48),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: () {},
                        icon: const SizedBox.square(
                          key: referenceIcon,
                          dimension: 24,
                        ),
                        label: const Text('Reference', key: referenceLabel),
                      ),
                      QrPlaybackControls(
                        part: '1 of 3',
                        playing: false,
                        onTogglePlaying: () {},
                        onNext: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        double gap(Finder icon, Finder label) {
          final iconRect = t.getRect(icon), labelRect = t.getRect(label);
          return direction == TextDirection.ltr
              ? labelRect.left - iconRect.right
              : iconRect.left - labelRect.right;
        }

        final actualGap = gap(
          find.descendant(of: _playPause, matching: find.byType(VaultIcon)),
          find.descendant(of: _playPause, matching: find.text('Play')),
        );
        expect(
          actualGap,
          closeTo(
            gap(find.byKey(referenceIcon), find.byKey(referenceLabel)),
            .01,
          ),
        );
        expect(actualGap, closeTo(8 - 4 * (scale - 1), .01));
        expect(t.getSize(_playPause).height, greaterThanOrEqualTo(48));
        expect(t.takeException(), isNull);
      });
    }
  }

  for (final playing in [false, true]) {
    testWidgets(
      'named QR controls have no long-press tooltip; playing=$playing',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(_responseHost(playing: playing));
          await tester.pumpAndSettle();
          final label = playing ? ScreenCopy.pauseQr : ScreenCopy.playQr;
          expect(find.bySemanticsLabel(label), findsOneWidget);
          final pointer = await tester.startGesture(
            tester.getCenter(_playPause),
          );
          await tester.pump(const Duration(seconds: 1));
          expect(find.byType(Tooltip), findsNothing);
          expect(find.bySemanticsLabel(label), findsOneWidget);
          await pointer.cancel();
          if (!playing) {
            expect(find.bySemanticsLabel(ScreenCopy.nextFrame), findsOneWidget);
          }
        } finally {
          semantics.dispose();
        }
      },
    );
  }
  testWidgets(
    'account control group stays fixed across digit and play changes',
    (tester) async {
      final frames = _frames(12);
      addTearDown(() {
        for (final frame in frames) {
          frame.close();
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 327,
                child: QrFramePlayer(
                  frames: frames,
                  isClosed: () => false,
                  label: 'Public account fixture',
                  accountPlayback: true,
                  scanHelpOpen: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final previous = find.byKey(const ValueKey('qr-frame-previous'));
      final next = find.byKey(const ValueKey('qr-frame-next'));
      final toggle = find.byKey(const ValueKey('qr-frame-play-pause'));
      final previousRect = tester.getRect(previous),
          nextRect = tester.getRect(next);
      final right = tester.getRect(find.text('Part 1 of 12')).right;
      for (var index = 2; index <= 12; index++) {
        await tester.tap(next);
        await tester.pump();
        expect(tester.getRect(previous), previousRect);
        expect(tester.getRect(next), nextRect);
        expect(tester.getRect(find.text('Part $index of 12')).right, right);
      }
      await tester.tap(toggle);
      await tester.pump();
      expect(tester.getRect(previous), previousRect);
      expect(tester.getRect(next), nextRect);
      expect(tester.getRect(find.text('Part 12 of 12')).right, right);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'QrFramePlayer wraps Previous from frame 1 to last and Next from last to frame 1',
    (tester) async {
      final frames = _frames(3);
      addTearDown(() {
        for (final frame in frames) {
          frame.close();
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 327,
                child: QrFramePlayer(
                  frames: frames,
                  isClosed: () => false,
                  label: 'Public account fixture',
                  accountPlayback: true,
                  scanHelpOpen: true,
                  semanticsIdentifierForPosition:
                      VaultSemanticIds.qrAccountFrame,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Part 1 of 3'), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrAccountFrame(1)),
        findsOneWidget,
      );

      final previous = find.bySemanticsIdentifier(
        VaultSemanticIds.qrPreviousFrame,
      );
      final next = find.bySemanticsIdentifier(VaultSemanticIds.qrNextFrame);

      await tester.tap(previous);
      await tester.pump();
      expect(find.text('Part 3 of 3'), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrAccountFrame(3)),
        findsOneWidget,
      );

      await tester.tap(next);
      await tester.pump();
      expect(find.text('Part 1 of 3'), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrAccountFrame(1)),
        findsOneWidget,
      );

      await tester.tap(next);
      await tester.pump();
      await tester.tap(next);
      await tester.pump();
      expect(find.text('Part 3 of 3'), findsOneWidget);
      await tester.tap(next);
      await tester.pump();
      expect(find.text('Part 1 of 3'), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrAccountFrame(1)),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('account frame accessibility bounds match the visible QR plate', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 343,
            child: QrFramePlayer(
              frames: _frames(1),
              label: 'Account QR',
              isClosed: () => false,
              maxSide: 244,
              compactControls: true,
              semanticsIdentifierForPosition: VaultSemanticIds.qrAccountFrame,
            ),
          ),
        ),
      ),
    );
    final frame = find.bySemanticsIdentifier(
      VaultSemanticIds.qrAccountFrame(1),
    );
    final plate = find.byKey(const ValueKey('qr-plate-square'));
    expect(tester.getSemantics(frame).rect.size, tester.getSize(plate));
  });

  test(
    'account QR counts plate whitespace once and keeps four modules',
    () async {
      Future<int> firstBlackPixel(
        int size,
        double outside, {
        int side = 244,
      }) async {
        final packed = Uint8List(QrFrame.byteLength(size));
        packed.fillRange(0, packed.length - 1, 255);
        packed.last = 0x80;
        final frame = QrFrame.fromNativeBytes(size, packed);
        final recorder = ui.PictureRecorder();
        QrMatrixPainter(
          frame,
          quietZoneOutside: outside,
        ).paint(ui.Canvas(recorder), Size.square(side.toDouble()));
        final picture = recorder.endRecording();
        final image = await picture.toImage(side, side);
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final first = Iterable<int>.generate(
          side,
        ).firstWhere((x) => bytes.getUint8(((side ~/ 2) * side + x) * 4) == 0);
        image.dispose();
        picture.dispose();
        frame.close();
        return first;
      }

      for (final size in [85, 93, 113]) {
        expect(await firstBlackPixel(size, 28), 0);
      }
      for (final size in [85, 93, 113]) {
        expect(await firstBlackPixel(size, 20, side: 318), 0);
      }
      final accountInset = await firstBlackPixel(21, 20, side: 318);
      final accountModuleWidth = (318 - 2 * accountInset) / 21;
      expect(accountInset + 20, greaterThanOrEqualTo(4 * accountModuleWidth));
      for (final side in [240, 295]) {
        for (final modules in [21, 73, 97, 117]) {
          final inset = await firstBlackPixel(modules, 16, side: side);
          final step = (side - 2 * inset) / modules;
          expect(inset + 16, greaterThanOrEqualTo(4 * step));
        }
      }
      expect(await firstBlackPixel(85, 0), greaterThan(0));
      final inset = await firstBlackPixel(21, 28);
      final moduleWidth = (244 - 2 * inset) / 21;
      expect(inset + 28, greaterThanOrEqualTo(4 * moduleWidth));
    },
  );

  setUpAll(loadCaptureFonts);

  testWidgets(
    'animated QR image keeps an exact frame label separate from text',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final frames = _frames(3);
      addTearDown(() {
        for (final frame in frames) {
          frame.close();
        }
      });
      try {
        await tester.pumpWidget(_host(frames));

        void expectPosition(int index) {
          final label =
              'Signed response QR frame $index of 3. Scan with Vizor Wallet.';
          expect(find.bySemanticsLabel(label), findsOneWidget);
          final frame = find.bySemanticsIdentifier(
            VaultSemanticIds.qrResponseFrame(index),
          );
          expect(frame, findsOneWidget);
          expect(find.bySemanticsLabel('Part $index of 3'), findsOneWidget);
          final image = tester.getSemantics(frame);
          final counter = tester.getSemantics(
            find.bySemanticsLabel('Part $index of 3'),
          );
          expect(image.label, label);
          expect(counter.label, 'Part $index of 3');
          expect(image.id, isNot(counter.id));
        }

        expectPosition(1);
        final pause = find.bySemanticsIdentifier(VaultSemanticIds.qrPause);
        expect(pause, findsOneWidget);
        final pauseData = tester.getSemantics(pause).getSemanticsData();
        expect(pauseData.label, 'Pause QR');
        expect(pauseData.flagsCollection.isButton, isTrue);
        expect(pauseData.hasAction(SemanticsAction.tap), isTrue);
        expect(find.bySemanticsLabel('Pause QR'), findsOneWidget);
        expect(find.bySemanticsLabel('Next frame'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 500));
        expectPosition(2);
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.qrResponseFrame(1)),
          findsNothing,
        );
        await tester.tap(pause);
        await tester.pump();
        expect(find.text('Play'), findsOneWidget);
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.qrPlay),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('Play QR'), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expectPosition(2);
        await tester.tap(
          find.bySemanticsIdentifier(VaultSemanticIds.qrNextFrame),
        );
        await tester.pump();
        expectPosition(3);
        await tester.tap(find.bySemanticsIdentifier(VaultSemanticIds.qrPlay));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expectPosition(1);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final (name, maxWidth, scale) in const [
    ('ordinary text', 300.0, 1.0),
    ('ordinary text on a 320 phone', 280.0, 1.0),
    ('a wide body', 600.0, 1.0),
    ('large text in a narrow body', 272.0, 2.0),
  ]) {
    testWidgets('control bar matches the QR plate width with $name', (
      tester,
    ) async {
      final frames = _frames(2);
      addTearDown(() {
        for (final frame in frames) {
          frame.close();
        }
      });
      await tester.pumpWidget(_host(frames, maxWidth: maxWidth, scale: scale));
      expect(tester.takeException(), isNull);
      final side = maxWidth < 360 ? maxWidth : 360.0;
      _expectBarUnderPlate(tester, side: side);
      expect(find.text('Part 1 of 2'), findsOneWidget);
      expect(
        find.descendant(of: _bar, matching: findVaultIcon(VaultGlyph.pause)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _bar, matching: findVaultIcon(VaultGlyph.skipNext)),
        findsOneWidget,
      );
      if (scale == 1) {
        // Part text, Pause and Next share one row.
        final text = tester.getRect(find.text('Part 1 of 2'));
        expect(text.center.dy, closeTo(tester.getRect(_next).center.dy, 1));
        expect(text.right, lessThan(tester.getRect(_playPause).left));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('many parts add no per-part marks to the control bar', (
    tester,
  ) async {
    int barElements(List<QrFrame> frames) => find
        .descendant(of: _bar, matching: find.byWidgetPredicate((_) => true))
        .evaluate()
        .length;
    final few = _frames(2);
    final many = _frames(40);
    addTearDown(() {
      for (final frame in [...few, ...many]) {
        frame.close();
      }
    });
    await tester.pumpWidget(_host(few));
    final fewCount = barElements(few);
    final fewHeight = tester.getSize(_bar).height;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_host(many));
    expect(find.text('Part 1 of 40'), findsOneWidget);
    expect(barElements(many), fewCount);
    expect(tester.getSize(_bar).height, fewHeight);
    _expectBarUnderPlate(tester, side: 300);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'single-frame QR survives former deadlines until its exact owner closes',
    (tester) async {
      final frames = _frames(1);
      addTearDown(frames.single.close);
      final semantics = tester.ensureSemantics();
      var closed = false;
      try {
        await tester.pumpWidget(_host(frames, isClosed: () => closed));
        final frame = find.bySemanticsIdentifier(
          VaultSemanticIds.qrResponseFrame(1),
        );
        expect(frame, findsOneWidget);
        await tester.pump(const Duration(days: 1));
        expect(_plate, findsOneWidget);
        expect(frame, findsOneWidget);
        expect(find.textContaining('Closes in'), findsNothing);
        expect(
          (tester.widget<CustomPaint>(_plate).painter! as QrMatrixPainter)
              .frame,
          same(frames.single),
        );
        closed = true;
        await tester.pumpWidget(_host(frames, isClosed: () => closed));
        expect(_plate, findsNothing);
        expect(frame, findsNothing);
        expect(find.byKey(const ValueKey('qr-plate-square')), findsOneWidget);
      } finally {
        semantics.dispose();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets('a closed single-frame owner leaves an unlabelled plate', (
    tester,
  ) async {
    final frames = _frames(1);
    addTearDown(frames.single.close);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(_host(frames));
      expect(_plate, findsOneWidget);

      await tester.pumpWidget(_host(frames, isClosed: () => true));
      expect(_plate, findsNothing);
      expect(find.byKey(const ValueKey('qr-plate-square')), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrResponseFrame(1)),
        findsNothing,
      );
      expect(find.text('Preparing QR…'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('a paused multipart QR hides when its owner closes', (
    tester,
  ) async {
    final frames = _frames(3);
    addTearDown(() {
      for (final frame in frames) {
        frame.close();
      }
    });
    var closed = false;
    await tester.pumpWidget(_host(frames, isClosed: () => closed));
    expect(_plate, findsOneWidget);
    await tester.tap(_playPause);
    await tester.pump();
    expect(find.text('Play'), findsOneWidget);

    closed = true;
    await tester.pump(const Duration(milliseconds: 500));
    expect(_plate, findsNothing);
    expect(find.byKey(const ValueKey('qr-plate-square')), findsOneWidget);
    expect(_bar, findsNothing);
    expect(find.text('Preparing QR…'), findsNothing);
  });

  testWidgets('replacing three frames with one selects the replacement', (
    tester,
  ) async {
    final frames = _frames(3);
    final replacement = _frames(1);
    addTearDown(() {
      for (final frame in [...frames, ...replacement]) {
        frame.close();
      }
    });
    await tester.pumpWidget(_host(frames));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Part 3 of 3'), findsOneWidget);

    await tester.pumpWidget(_host(replacement));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    final painter =
        tester.widget<CustomPaint>(_plate).painter! as QrMatrixPainter;
    expect(painter.frame, same(replacement.single));
    expect(_bar, findsNothing);
  });

  testWidgets('expanding one frame to three starts automatic playback', (
    tester,
  ) async {
    final frames = _frames(1);
    addTearDown(() {
      for (final frame in frames) {
        frame.close();
      }
    });
    await tester.pumpWidget(_host(frames));

    frames.addAll(_frames(2));
    await tester.pumpWidget(_host(frames));
    expect(find.text('Part 1 of 3'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Part 2 of 3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('single-frame QR shows no player controls', (tester) async {
    final frames = _frames(1);
    addTearDown(frames.single.close);
    await tester.pumpWidget(_host(frames));
    expect(_plate, findsOneWidget);
    expect(_bar, findsNothing);
    expect(find.textContaining('Part '), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'response controls use only the quiet zone above their idle content',
    (tester) async {
      var toggles = 0;
      var nexts = 0;
      await tester.pumpWidget(
        _responseHost(onTogglePlaying: () => toggles++, onNext: () => nexts++),
      );

      final canvas = tester.getRect(
        find.byKey(const ValueKey('test-response-qr-canvas')),
      );
      final card = tester.getRect(
        find.byKey(const ValueKey('response-qr-card')),
      );
      final part = tester.getRect(find.text('Part 1 of 2'));
      final play = tester.getRect(_playPause);
      final next = tester.getRect(_next);
      final visible = [
        find.text('Part 1 of 2'),
        find.text('Play'),
        find.text('Next'),
        findVaultIcon(VaultGlyph.play),
        findVaultIcon(VaultGlyph.skipNext),
      ];
      final visibleBottom = visible
          .map((finder) => tester.getRect(finder).bottom)
          .reduce((left, right) => left > right ? left : right);

      expect(part.top - canvas.bottom, closeTo(20, .01));
      expect(play.height, 44);
      expect(next.height, 44);
      expect(play.top, lessThan(part.top));
      expect(next.top, lessThan(part.top));
      expect(card.bottom - visibleBottom, closeTo(16, .01));
      for (final finder in visible) {
        expect(
          tester.getRect(finder).top,
          greaterThanOrEqualTo(canvas.bottom + 20),
        );
      }
      await tester.tapAt(play.topLeft + const Offset(1, 1));
      await tester.tapAt(next.bottomRight - const Offset(1, 1));
      expect(toggles, 1);
      expect(nexts, 1);
    },
  );

  testWidgets('large response controls wrap below the quiet zone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_responseHost(side: 288, scale: 2));

    final canvas = tester.getRect(
      find.byKey(const ValueKey('test-response-qr-canvas')),
    );
    final card = tester.getRect(find.byKey(const ValueKey('response-qr-card')));
    final part = tester.getRect(find.text('Part 1 of 2'));
    final play = tester.getRect(_playPause);
    final next = tester.getRect(_next);
    final visibleBottom =
        [
              find.text('Part 1 of 2'),
              find.text('Play'),
              find.text('Next'),
              findVaultIcon(VaultGlyph.play),
              findVaultIcon(VaultGlyph.skipNext),
            ]
            .map((finder) => tester.getRect(finder).bottom)
            .reduce((left, right) => left > right ? left : right);

    expect(part.top - canvas.bottom, closeTo(20, .01));
    expect(play.top, greaterThan(part.bottom));
    expect(next.top, greaterThan(part.bottom));
    expect(play.height, greaterThanOrEqualTo(44));
    expect(next.height, greaterThanOrEqualTo(44));
    expect(card.bottom - visibleBottom, closeTo(16, .01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('single-frame response card keeps the QR-only geometry', (
    tester,
  ) async {
    await tester.pumpWidget(_responseHost(count: 1));

    final card = tester.getRect(find.byKey(const ValueKey('response-qr-card')));
    final plate = tester.getRect(find.byKey(const ValueKey('qr-plate-square')));
    expect(card.size, plate.size);
    expect(_bar, findsNothing);
    expect(find.textContaining('Part '), findsNothing);
  });

  testWidgets('keyboard focus draws a visible ring outside the button', (
    tester,
  ) async {
    final frames = _frames(2);
    addTearDown(() {
      for (final frame in frames) {
        frame.close();
      }
    });
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await tester.pumpWidget(_host(frames));
    BorderSide sideOf(Finder button) {
      final material = tester.widget<Material>(
        find.descendant(of: button, matching: find.byType(Material)).first,
      );
      return (material.shape! as OutlinedBorder).side;
    }

    expect(sideOf(_playPause), BorderSide.none);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    // The QR itself is the first keyboard action.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final ring = sideOf(_playPause);
    expect(ring.width, 2);
    expect(ring.strokeAlign, BorderSide.strokeAlignOutside);
    expect(sideOf(_next), BorderSide.none);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'playback timer pauses during preparing or muted TickerMode and resumes cleanly',
    (tester) async {
      final frames = _frames(3);
      addTearDown(() {
        for (final frame in frames) {
          frame.close();
        }
      });
      Widget buildPlayer({required bool preparing, required bool tickers}) =>
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: TickerMode(
                enabled: tickers,
                child: QrFramePlayer(
                  frames: frames,
                  preparing: preparing,
                  isClosed: () => false,
                  label: 'Account QR',
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildPlayer(preparing: true, tickers: true));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Part 1 of 3'), findsOneWidget);

      await tester.pumpWidget(buildPlayer(preparing: false, tickers: true));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Part 2 of 3'), findsOneWidget);

      await tester.pumpWidget(buildPlayer(preparing: false, tickers: false));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Part 2 of 3'), findsOneWidget);

      await tester.pumpWidget(buildPlayer(preparing: false, tickers: true));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Part 3 of 3'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
