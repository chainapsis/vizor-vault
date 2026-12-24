import 'support/response_schedule.dart';
import 'support/packed_qr.dart';
import 'support/wallet_context_fixture.dart';
import 'support/credential_terminal_fixture.dart';

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';
import 'package:vizor_vault/core/qr/qr_frame_source.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/features/signing/response/shared_response_frame_source.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/qr/widgets/lazy_qr_frame_player.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

class _LoadCall {
  _LoadCall(this.position);

  final int position;
  final completer = Completer<QrFrame>();
}

class _FakeSource implements QrFrameSource {
  _FakeSource(this.frameCount, {this.repairFrameCount = 0});

  @override
  final int frameCount;

  @override
  final int repairFrameCount;

  @override
  bool isClosed = false;

  final calls = <_LoadCall>[];
  int activeLoads = 0;
  int maximumActiveLoads = 0;

  @override
  Future<QrFrame> load(int position) {
    final call = _LoadCall(position);
    calls.add(call);
    activeLoads++;
    if (activeLoads > maximumActiveLoads) maximumActiveLoads = activeLoads;
    return call.completer.future.whenComplete(() => activeLoads--);
  }
}

QrFrame _frame(int marker) {
  const size = 21;
  final modules = Uint8List(QrFrame.byteLength(size));
  modules[marker >> 3] = 0x80 >> (marker & 7);
  return QrFrame.fromNativeBytes(size, modules);
}

final _plate = find.byWidgetPredicate(
  (widget) => widget is CustomPaint && widget.painter is QrMatrixPainter,
);
final _controls = find.byWidgetPredicate(
  (widget) =>
      widget.key == const ValueKey('qr-frame-controls') ||
      widget.key == const ValueKey('account-qr-controls-slot'),
);
final _playPause = find.byKey(const ValueKey('qr-frame-play-pause'));
final _next = find.byKey(const ValueKey('qr-frame-next'));

QrFrame _paintedFrame(WidgetTester tester) =>
    (tester.widget<CustomPaint>(_plate).painter! as QrMatrixPainter).frame;

Widget _host(
  QrFrameSource source, {
  required void Function(NativeFailure failure) onUnavailable,
  bool tickerEnabled = true,
  double maxWidth = 280,
  double platePadding = 28,
  double textScale = 1,
  Brightness brightness = Brightness.light,
  bool reduceMotion = false,
  bool preparing = false,
  bool helpOpen = true,
  VoidCallback? onHelp,
  int maximumFrameCount = 12,
  Duration frameInterval = const Duration(milliseconds: 500),
  GlobalKey? boundaryKey,
  GlobalKey<NavigatorState>? navigatorKey,
}) => MaterialApp(
  navigatorKey: navigatorKey,
  theme: buildAppTheme(brightness),
  home: MediaQuery(
    data: MediaQueryData(
      textScaler: TextScaler.linear(textScale),
      disableAnimations: reduceMotion,
      accessibleNavigation: reduceMotion,
    ),
    child: Scaffold(
      body: TickerMode(
        enabled: tickerEnabled,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: RepaintBoundary(
              key: boundaryKey,
              child: LazyQrFramePlayer(
                source: source,
                platePadding: platePadding,
                maximumFrameCount: maximumFrameCount,
                frameInterval: frameInterval,
                label: 'Signed response QR',
                onUnavailable: onUnavailable,
                preparing: preparing,

                helpOpen: helpOpen,
                onHelp: onHelp,
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _showFirst(
  WidgetTester tester,
  _FakeSource source, {
  void Function(NativeFailure failure)? onUnavailable,
}) async {
  await tester.pumpWidget(
    _host(source, onUnavailable: onUnavailable ?? (_) {}),
  );
  expect(source.calls.map((call) => call.position), [0]);
  source.calls.single.completer.complete(_frame(0));
  await tester.pump();
  expect(_plate, findsOneWidget);
}

void main() {
  testWidgets(
    'shared help keeps geometry and manually wraps a 40-part response',
    (tester) async {
      final source = _FakeSource(40);
      var helpTaps = 0;
      final boundary = GlobalKey();
      Widget host(bool open) => _host(
        source,
        boundaryKey: boundary,
        onUnavailable: (_) => fail('source unavailable'),
        maxWidth: 327,
        maximumFrameCount: ResponseLimits.maximumPlaybackFrames,

        helpOpen: open,
        onHelp: () => helpTaps++,
      );
      await tester.pumpWidget(host(false));
      source.calls.single.completer.complete(_frame(0));
      await tester.pump();
      final plate = tester.getRect(
        find.byKey(const ValueKey('qr-plate-square')),
      );
      final slot = tester.getRect(
        find.byKey(const ValueKey('account-qr-controls-slot')),
      );
      expect(find.textContaining('Part '), findsNothing);
      expect(_playPause, findsNothing);
      Future<List<int>> pixels() async => (await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List().toList();
      }))!;
      final idle = await pixels();
      final press = await tester.startGesture(
        tester.getCenter(find.text('Scan not working?')),
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(await pixels(), idle, reason: 'help has no pointer-down effect');
      await press.up();
      expect(helpTaps, 1);
      await tester.pumpWidget(host(true));
      expect(
        tester.getRect(find.byKey(const ValueKey('qr-plate-square'))),
        plate,
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('account-qr-controls-slot'))),
        slot,
      );
      expect(find.text('Part 1 of 40'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('qr-frame-previous')));
      expect(source.calls.last.position, 39);
      source.calls.last.completer.complete(_frame(39));
      await tester.pump();
      expect(find.text('Part 40 of 40'), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.qrPlay), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      expect(source.calls, hasLength(2));
      await tester.tap(_next);
      expect(source.calls.last.position, 0);
      source.calls.last.completer.complete(_frame(0));
      await tester.pump();
      expect(find.text('Part 1 of 40'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('single-part help retains its slot without playback controls', (
    tester,
  ) async {
    final source = _FakeSource(1);
    Widget host(bool open) => _host(
      source,
      onUnavailable: (_) => fail('source unavailable'),

      helpOpen: open,
      onHelp: () {},
    );
    await tester.pumpWidget(host(false));
    source.calls.single.completer.complete(_frame(0));
    await tester.pump();
    final slot = tester.getRect(
      find.byKey(const ValueKey('account-qr-controls-slot')),
    );
    await tester.pumpWidget(host(true));
    expect(_playPause, findsNothing);
    expect(find.textContaining('Part '), findsNothing);
    expect(
      tester.getRect(find.byKey(const ValueKey('account-qr-controls-slot'))),
      slot,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  testWidgets(
    'preparing reserves the plate and controls without reading frames',
    (tester) async {
      final source = _FakeSource(2);
      await tester.pumpWidget(
        _host(source, preparing: true, onUnavailable: (_) {}),
      );
      final plate = find.byKey(const ValueKey('qr-plate-square'));
      final before = tester.getRect(plate);
      final controls = tester.getRect(_controls);
      expect(source.calls, isEmpty);
      expect(_plate, findsNothing);
      expect(find.text('Preparing QR…'), findsOneWidget);
      await tester.pumpWidget(_host(source, onUnavailable: (_) {}));
      expect(source.calls, hasLength(1));
      source.calls.single.completer.complete(_frame(0));
      await tester.pump();
      expect(tester.getRect(plate), before);
      expect(tester.getRect(_controls), controls);
      expect(_plate, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final count in [2, 8, 9]) {
    testWidgets(
      'response card keeps its $count-part controls without position marks',
      (tester) async {
        final source = _FakeSource(count);
        await _showFirst(tester, source);
        final card = find.byKey(const ValueKey('response-qr-card'));
        expect(find.descendant(of: card, matching: _controls), findsOneWidget);
        expect(
          tester.getRect(_controls).top,
          greaterThanOrEqualTo(
            tester
                .getRect(find.byKey(const ValueKey('qr-plate-square')))
                .bottom,
          ),
        );
        expect(find.bySemanticsLabel('Pause QR'), findsOneWidget);
        expect(find.bySemanticsLabel('Next frame'), findsOneWidget);
        expect(find.text('Pause'), findsNothing);
        await tester.tap(_playPause);
        await tester.pump();
        expect(find.text('Play'), findsNothing);
        expect(find.text('Next'), findsNothing);
        await tester.tap(_next);
        await tester.pump();
        source.calls.last.completer.complete(_frame(1));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.text('Part 2 of $count'), findsOneWidget);
        expect(find.bySemanticsLabel('Play QR'), findsOneWidget);
        final playButton = tester.widget<TextButton>(_playPause);
        expect(playButton.style!.backgroundColor, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('response padding preserves the QR budget without a B-line', (
    tester,
  ) async {
    for (final padding in [28.0, 20.0]) {
      final source = _FakeSource(4);
      await tester.pumpWidget(
        _host(
          source,
          maxWidth: 358,
          platePadding: padding,
          onUnavailable: (_) {},
        ),
      );
      source.calls.single.completer.complete(_frame(0));
      await tester.pump();
      final plate = tester.getRect(
        find.byKey(const ValueKey('qr-plate-square')),
      );
      final code = tester.getRect(_plate);
      final painter =
          tester.widget<CustomPaint>(_plate).painter as QrMatrixPainter;
      expect(plate.size, const Size.square(358));
      expect(code.size, Size.square(358 - 2 * padding));
      expect(code.left - plate.left, padding);
      expect(code.top - plate.top, padding);
      expect(painter.quietZoneOutside, padding);
      expect(tester.getRect(_playPause).top - plate.bottom, 8);
      expect(tester.getSize(_playPause).height, 48);
      expect(
        tester.getRect(_next).right,
        lessThanOrEqualTo(tester.getRect(_controls).right),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('response controls omit position marks in both motion modes', (
    tester,
  ) async {
    for (final reduced in [false, true]) {
      for (final count in [4, 32]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: Scaffold(
                body: SizedBox(
                  width: 358,
                  child: ResponseQrControls(
                    count: count,
                    index: 0,
                    playing: true,
                    onTogglePlaying: () {},
                    onNext: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        final before = tester.getRect(_controls);
        await tester.pump(const Duration(seconds: 1));
        expect(tester.getRect(_controls), before);
        expect(find.byType(IconButton), findsNothing);
        expect(find.text('Pause'), findsOneWidget);
        expect(_next, findsNothing);
      }
    }
  });

  testWidgets('response text controls retain keyboard focus and semantic IDs', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final strategy = FocusManager.instance.highlightStrategy;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: Scaffold(
            body: ResponseQrControls(
              count: 4,
              index: 0,
              playing: false,
              onTogglePlaying: () {},
              onNext: () {},
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        Focus.of(tester.element(find.text('Play'))).hasPrimaryFocus,
        isTrue,
      );
      for (final (target, identifier, label) in [
        (_playPause, VaultSemanticIds.qrPlay, 'Play QR'),
        (_next, VaultSemanticIds.qrNextFrame, 'Next frame'),
      ]) {
        final style = tester
            .widget<TextButton>(
              find.descendant(of: target, matching: find.byType(TextButton)),
            )
            .style!;
        final focus = style.side!.resolve({WidgetState.focused})!;
        expect(focus.color, const Color(0xFF141818));
        expect(focus.width, 2);
        expect(focus.strokeAlign, BorderSide.strokeAlignOutside);
        expect(vaultControl(identifier), findsOneWidget);
        expect(find.bySemanticsLabel(label), findsOneWidget);
      }
    } finally {
      FocusManager.instance.highlightStrategy = strategy;
      semantics.dispose();
    }
  });

  testWidgets(
    'compact large-text controls move below the unscaled part count',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      try {
        for (final brightness in Brightness.values) {
          for (final count in [4, 32]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                home: MediaQuery(
                  data: const MediaQueryData(
                    size: Size(320, 740),
                    textScaler: TextScaler.linear(2),
                  ),
                  child: Scaffold(
                    body: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: ResponseQrControls(
                        index: count - 1,
                        count: count,
                        playing: false,
                        onTogglePlaying: () {},
                        onNext: () {},
                      ),
                    ),
                  ),
                ),
              ),
            );
            final label = 'Part $count of $count';
            final paragraph = tester.renderObject<RenderParagraph>(
              find.text(label),
            );
            final painted = MatrixUtils.transformRect(
              paragraph.getTransformTo(null),
              Offset.zero & paragraph.size,
            );
            expect(paragraph.didExceedMaxLines, isFalse);
            expect(
              painted.bottom,
              lessThanOrEqualTo(tester.getRect(_playPause).top),
            );
            expect(
              tester.getRect(_next).right,
              closeTo(tester.getRect(_controls).right - 20, .01),
            );
            expect(paragraph.textScaler.scale(15), 30);
            expect(
              paragraph.getBoxesForSelection(
                TextSelection(baseOffset: 0, extentOffset: label.length),
              ),
              hasLength(1),
            );
            for (final target in [_playPause, _next]) {
              expect(tester.getSize(target).width, greaterThanOrEqualTo(44));
              expect(tester.getSize(target).height, greaterThanOrEqualTo(44));
            }
            expect(find.bySemanticsLabel('Play QR'), findsOneWidget);
            expect(find.bySemanticsLabel('Next frame'), findsOneWidget);
            expect(find.bySemanticsLabel(label), findsOneWidget);
            expect(tester.takeException(), isNull);
          }
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('narrow paused response controls wrap and retain both actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final brightness in Brightness.values) {
      var toggles = 0;
      var advances = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 220,
                  child: ResponseQrControls(
                    index: 1,
                    count: 32,
                    playing: false,
                    onTogglePlaying: () => toggles++,
                    onNext: () => advances++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final bounds = tester.getRect(_controls).deflate(20);
      final play = tester.getRect(_playPause);
      final next = tester.getRect(_next);
      expect(next.top, greaterThanOrEqualTo(play.bottom + 4));
      for (final button in [play, next]) {
        expect(button.left, greaterThanOrEqualTo(bounds.left));
        expect(button.right, lessThanOrEqualTo(bounds.right));
        expect(button.width, greaterThanOrEqualTo(44));
        expect(button.height, greaterThanOrEqualTo(44));
      }
      await tester.tap(_playPause);
      await tester.tap(_next);
      expect(toggles, 1);
      expect(advances, 1);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('compact response controls retain whole play and pause labels', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final playing in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 147,
                  child: ResponseQrControls(
                    index: 1,
                    count: 32,
                    playing: playing,
                    onTogglePlaying: () {},
                    onNext: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final label = playing ? 'Pause' : 'Play';
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(label), matching: find.byType(RichText)),
      );
      expect(
        paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: label.length),
        ),
        hasLength(1),
      );
      final bounds = tester.getRect(_controls);
      for (final target in [_playPause, if (!playing) _next]) {
        final button = tester.getRect(target);
        expect(button.left, greaterThanOrEqualTo(bounds.left));
        expect(button.right, lessThanOrEqualTo(bounds.right));
        expect(button.width, greaterThanOrEqualTo(44));
        expect(button.height, greaterThanOrEqualTo(44));
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('one response frame keeps the slot without playback controls', (
    tester,
  ) async {
    final source = _FakeSource(1);
    await _showFirst(tester, source);

    expect(
      find.bySemanticsLabel(
        'Signed response QR frame 1 of 1. Scan with Vizor Wallet.',
      ),
      findsOneWidget,
    );
    expect(_controls, findsOneWidget);
    expect(_playPause, findsNothing);
    expect(find.textContaining('Part '), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('prefetches one frame without publishing it before the dwell', (
    tester,
  ) async {
    final source = _FakeSource(3);
    await _showFirst(tester, source);
    final first = _paintedFrame(tester);

    await tester.pump(const Duration(milliseconds: 249));
    expect(source.calls.length, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(source.calls.map((call) => call.position), [0, 1]);
    expect(source.maximumActiveLoads, 1);
    final second = _frame(1);
    source.calls[1].completer.complete(second);
    await tester.pump();
    await tester.pump();
    expect(_paintedFrame(tester), same(first));
    await tester.pump(const Duration(milliseconds: 249));
    expect(_paintedFrame(tester), same(first));
    await tester.pump(const Duration(milliseconds: 1));
    expect(_paintedFrame(tester), same(second));
    expect(first.isDark(0, 0), isFalse);

    await tester.pump(const Duration(milliseconds: 249));
    expect(source.calls.length, 2);
    await tester.pump(const Duration(milliseconds: 1));
    expect(source.calls.map((call) => call.position), [0, 1, 2]);
    expect(source.maximumActiveLoads, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(second.isDark(1, 0), isFalse);
    source.calls[2].completer.complete(_frame(2));
    await tester.pump();
  });

  testWidgets('playback continues into repair frames, then starts again', (
    tester,
  ) async {
    final source = _FakeSource(3, repairFrameCount: 5);
    await _showFirst(tester, source);
    for (var position = 1; position < 12; position++) {
      await tester.pump(const Duration(milliseconds: 500));
      source.calls.last.completer.complete(_frame(position));
      await tester.pump();
      expect(source.calls.last.position, position % 8);
      await tester.pump();
      // Repair frames continue the parts' count.
      expect(
        tester.widget<QrHelpPlayback>(find.byType(QrHelpPlayback)).index,
        position % 8 % 3,
      );
    }
    expect(source.calls, hasLength(12));

    // A source without them repeats its frames.
    final plain = _FakeSource(2);
    await _showFirst(tester, plain);
    for (var position = 1; position < 6; position++) {
      await tester.pump(const Duration(milliseconds: 500));
      plain.calls.last.completer.complete(_frame(position));
      await tester.pump();
    }
    expect(plain.calls.map((call) => call.position), [0, 1, 0, 1, 0, 1]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('playback admits the last cycle frame and rejects one over', (
    tester,
  ) async {
    const limit = ResponseLimits.maximumPlaybackFrames;
    final source = _FakeSource(limit);
    await tester.pumpWidget(
      _host(
        source,
        maximumFrameCount: limit,
        helpOpen: true,
        onUnavailable: (_) => fail('unexpected refusal'),
      ),
    );
    source.calls.single.completer.complete(_frame(0));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('qr-frame-previous')));
    expect(source.calls.last.position, limit - 1);
    source.calls.last.completer.complete(_frame(limit - 1));
    await tester.pump();
    final over = _FakeSource(limit + 1);
    NativeFailure? failure;
    await tester.pumpWidget(
      _host(
        over,
        maximumFrameCount: limit,
        onUnavailable: (value) => failure = value,
      ),
    );
    await tester.pump();
    expect(over.calls, isEmpty);
    expect(failure?.code, 'invalid_shared_spend_frame');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a source with too many repair frames is unavailable', (
    tester,
  ) async {
    for (final repairFrameCount in [-1, 1025]) {
      NativeFailure? failure;
      final source = _FakeSource(3, repairFrameCount: repairFrameCount);
      await tester.pumpWidget(
        _host(source, onUnavailable: (value) => failure = value),
      );
      await tester.pump();
      expect(failure?.code, 'invalid_shared_spend_frame');
      expect(source.calls, isEmpty);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a paused player shows the part that its label names', (
    tester,
  ) async {
    final source = _FakeSource(3, repairFrameCount: 6);
    await _showFirst(tester, source);
    Future<void> load(int marker) async {
      source.calls.last.completer.complete(_frame(marker));
      await tester.pump();
    }

    for (var position = 1; position < 5; position++) {
      await tester.pump(const Duration(milliseconds: 500));
      await load(position);
    }
    expect(source.calls.last.position, 4);

    await tester.tap(_playPause);
    await tester.pump();
    expect(source.calls.last.position, 1);
    await load(5);
    expect(_paintedFrame(tester).isDark(5, 0), isTrue);
    await tester.tap(_next);
    await tester.pump();
    expect(source.calls.last.position, 2);
    await load(6);
    await tester.tap(_next);
    await tester.pump();
    expect(source.calls.last.position, 0);
    await load(7);

    // Playback goes on from there.
    await tester.tap(_playPause);
    await tester.pump(const Duration(milliseconds: 500));
    expect(source.calls.last.position, 1);
    await load(8);

    // A step back from a repair frame shows the part before it.
    for (var position = 2; position < 6; position++) {
      await tester.pump(const Duration(milliseconds: 500));
      await load(position + 7);
    }
    expect(source.calls.last.position, 5);
    await tester.pump();
    expect(tester.widget<QrHelpPlayback>(find.byType(QrHelpPlayback)).index, 2);
    await tester.tap(find.byKey(const ValueKey('qr-frame-previous')));
    await tester.pump();
    expect(source.calls.last.position, 1);
    await load(13);
    await tester.pump();
    expect(tester.widget<QrHelpPlayback>(find.byType(QrHelpPlayback)).index, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('round dwell starts after each load and never catches up', (
    tester,
  ) async {
    final source = _FakeSource(32);
    await tester.pumpWidget(
      _host(
        source,
        maximumFrameCount: 32,
        frameInterval: const Duration(milliseconds: 250),
        onUnavailable: (_) {},
      ),
    );
    final first = _frame(0);
    source.calls.single.completer.complete(first);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 124));
    expect(source.calls, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    expect(source.calls, hasLength(2));
    await tester.pump(const Duration(milliseconds: 900));
    expect(source.calls, hasLength(2));
    expect(source.maximumActiveLoads, 1);
    final second = _frame(1);
    source.calls.last.completer.complete(second);
    await tester.pump();
    await tester.pump();
    expect(first.isDark(0, 0), isFalse);
    await tester.pump(const Duration(milliseconds: 124));
    expect(source.calls, hasLength(2));
    await tester.pump(const Duration(milliseconds: 1));
    expect(source.calls, hasLength(3));
    await tester.pumpWidget(const SizedBox.shrink());
    final late = _frame(2);
    source.calls.last.completer.complete(late);
    await tester.pump();
    expect(late.isDark(2, 0), isFalse);
  });

  testWidgets(
    'round dwell changes retire pending loads without widening authority',
    (tester) async {
      final source = _FakeSource(2);
      await tester.pumpWidget(
        _host(
          source,
          frameInterval: const Duration(milliseconds: 250),
          onUnavailable: (_) {},
        ),
      );
      final pending = source.calls.single;
      await tester.pumpWidget(_host(source, onUnavailable: (_) {}));
      final late = _frame(0);
      pending.completer.complete(late);
      await tester.pump();
      await tester.pump();
      expect(late.isDark(0, 0), isFalse);
      expect(source.maximumActiveLoads, 1);
      final current = _frame(1);
      source.calls.last.completer.complete(current);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 249));
      expect(source.calls, hasLength(2));
      await tester.pump(const Duration(milliseconds: 1));
      expect(source.calls, hasLength(3));
      await tester.pumpWidget(const SizedBox.shrink());
      source.calls.last.completer.complete(_frame(2));
      await tester.pump();
    },
  );

  testWidgets(
    'round reduced-motion manual controls and lifecycle erase late frames',
    (tester) async {
      final source = _FakeSource(3);
      await tester.pumpWidget(
        _host(
          source,
          reduceMotion: true,
          frameInterval: const Duration(milliseconds: 250),
          onUnavailable: (_) {},
        ),
      );
      final first = _frame(0);
      source.calls.single.completer.complete(first);
      await tester.pump();
      await tester.pump();
      await tester.tap(vaultControl(VaultSemanticIds.qrPause));
      await tester.pump(const Duration(milliseconds: 500));
      expect(source.calls, hasLength(1));
      await tester.tap(vaultControl(VaultSemanticIds.qrNextFrame));
      await tester.pump();
      expect(source.calls, hasLength(2));
      final second = _frame(1);
      source.calls.last.completer.complete(second);
      await tester.pump();
      await tester.pump();
      expect(first.isDark(0, 0), isFalse);
      await tester.pump(const Duration(milliseconds: 500));
      expect(source.calls, hasLength(2));
      await tester.tap(vaultControl(VaultSemanticIds.qrPlay));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(source.calls, hasLength(3));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      final late = _frame(2);
      source.calls.last.completer.complete(late);
      await tester.pump();
      await tester.pump();
      expect(second.isDark(1, 0), isFalse);
      expect(late.isDark(2, 0), isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(source.calls, hasLength(3));
      expect(source.maximumActiveLoads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('native inactivity before Flutter cover retries on resume', (
    tester,
  ) async {
    final source = _FakeSource(3);
    await _showFirst(tester, source);
    final first = _paintedFrame(tester);
    await tester.pump(const Duration(milliseconds: 500));
    source.calls.last.completer.completeError(const NativeFailure('inactive'));
    await tester.pump();
    await tester.pump();
    expect(first.isClosed, isTrue);
    expect(_plate, findsNothing);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 1));
    expect(source.calls, hasLength(2));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(source.calls, hasLength(3));
    final resumed = _frame(2);
    source.calls.last.completer.complete(resumed);
    await tester.pump();
    await tester.pump();
    expect(_paintedFrame(tester), same(resumed));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'pause and background erase a prefetched matrix before its dwell',
    (tester) async {
      final source = _FakeSource(3);
      await _showFirst(tester, source);
      final first = _paintedFrame(tester);
      await tester.pump(const Duration(milliseconds: 250));
      final next = _frame(1);
      source.calls.last.completer.complete(next);
      await tester.pump();
      expect(next.isClosed, isFalse);
      await tester.tap(_playPause);
      await tester.pump();
      expect(next.isClosed, isTrue);
      expect(_paintedFrame(tester), same(first));
      await tester.tap(_playPause);
      await tester.pump(const Duration(milliseconds: 250));
      final resumed = _frame(1);
      source.calls.last.completer.complete(resumed);
      await tester.pump();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(resumed.isClosed, isTrue);
      expect(first.isClosed, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('pause cancels a pending automatic frame and closes it late', (
    tester,
  ) async {
    final source = _FakeSource(3);
    await _showFirst(tester, source);
    final first = _paintedFrame(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(source.calls.map((call) => call.position), [0, 1]);

    await tester.tap(vaultControl(VaultSemanticIds.qrPause));
    await tester.pump();
    expect(find.bySemanticsLabel('Play QR'), findsOneWidget);
    final late = _frame(1);
    source.calls[1].completer.complete(late);
    await tester.pump();
    expect(_paintedFrame(tester), same(first));
    expect(late.isDark(1, 0), isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(source.calls.length, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'pause keeps the displayed shared response frame while a stale reply closes',
    (tester) async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final id = '11' * 32;
      final displayId = '22' * 32;
      final binding = SharedRoundBinding.fromNative({
        'reviewId': '33' * 32,
        'binding': '77' * 32,
      });
      final pendingSecond = Completer<Object?>();
      final requested = <int>[];

      Map<String, Object> nativeFrame(int index) {
        const size = 21;
        final modules = List.filled(size * size, '0');
        modules[index] = '1';
        return {
          'version': 1,
          'id': id,
          'displayId': displayId,
          'index': index,
          'count': 3,
          'size': size,
          'modules': packedQr(modules.join()),
        };
      }

      mockCredentialMethods(messenger, channel, (call) async {
        if (call.method == 'finishSharedSpend') {
          return {
            'version': 1,
            'id': id,
            'phase': 'response',
            'displayId': displayId,
            ...responseSchedule(3),
          };
        }
        if (call.method == 'sharedSpendResponseFrame') {
          final index = (call.arguments as Map)['index'] as int;
          requested.add(index);
          if (index == 0) return nativeFrame(0);
          if (index == 1 && requested.length == 2) {
            return await pendingSecond.future;
          }
          return nativeFrame(index);
        }
        throw PlatformException(code: 'unavailable');
      });
      addTearDown(() => mockCredentialMethods(messenger, channel, null));

      final service = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      );
      final response = await service.finish(id, binding);
      final source = SharedResponseFrameSource(
        service: service,
        response: response,
      );
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        _host(source, boundaryKey: boundaryKey, onUnavailable: (_) {}),
      );
      await tester.pump();
      final first = _paintedFrame(tester);
      expect(first.isDark(0, 0), isTrue);
      expect(requested, [0]);

      await tester.pump(const Duration(milliseconds: 500));
      expect(requested, [0, 1]);
      expect(source.isClosed, isFalse);
      expect(_plate, findsOneWidget);
      expect(_controls, findsOneWidget);
      await tester.tap(_playPause);
      await tester.pump();
      pendingSecond.complete(nativeFrame(1));
      await tester.pump();

      expect(_paintedFrame(tester), same(first));
      expect(first.isDark(0, 0), isTrue);
      tester.renderObject<RenderCustomPaint>(_plate).markNeedsPaint();
      await tester.pump();
      await tester.runAsync(() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        int pixel(int x, int y, int channel) =>
            bytes!.getUint8((y * image.width + x) * 4 + channel);
        expect(pixel(44, 44, 0), 0);
        expect(pixel(44, 44, 1), 0);
        image.dispose();
      });

      await tester.tap(_playPause);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(requested, [0, 1, 1]);
      expect(_paintedFrame(tester).isDark(1, 0), isTrue);

      await tester.tap(_playPause);
      await tester.pump();
      await tester.tap(_next);
      await tester.pump();
      await tester.pump();
      expect(requested, [0, 1, 1, 2]);
      final manual = _paintedFrame(tester);
      expect(manual.isDark(2, 0), isTrue);
      source.close();
      expect(manual.isClosed, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Next serializes behind auto load and coalesces repeated taps', (
    tester,
  ) async {
    final source = _FakeSource(4);
    await _showFirst(tester, source);
    await tester.pump(const Duration(milliseconds: 500));
    expect(source.calls.map((call) => call.position), [0, 1]);

    await tester.tap(vaultControl(VaultSemanticIds.qrPause));
    await tester.pump();
    await tester.tap(vaultControl(VaultSemanticIds.qrNextFrame));
    await tester.tap(vaultControl(VaultSemanticIds.qrNextFrame));
    await tester.pump();
    expect(source.calls.length, 2);
    final staleAuto = _frame(1);
    source.calls[1].completer.complete(staleAuto);
    await tester.pump();
    expect(staleAuto.isDark(1, 0), isFalse);
    expect(source.calls.map((call) => call.position), [0, 1, 1]);
    expect(source.maximumActiveLoads, 1);

    await tester.tap(vaultControl(VaultSemanticIds.qrNextFrame));
    await tester.tap(vaultControl(VaultSemanticIds.qrNextFrame));
    await tester.pump();
    expect(source.calls.length, 3);
    final manual = _frame(1);
    source.calls[2].completer.complete(manual);
    await tester.pump();
    expect(_paintedFrame(tester), same(manual));
    expect(find.text('Part 2 of 4'), findsOneWidget);
    expect(find.bySemanticsLabel('Play QR'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('source replacement never paints the old late callback', (
    tester,
  ) async {
    final oldSource = _FakeSource(2);
    final newSource = _FakeSource(2);
    await _showFirst(tester, oldSource);
    final oldCurrent = _paintedFrame(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(oldSource.calls.map((call) => call.position), [0, 1]);

    await tester.pumpWidget(_host(newSource, onUnavailable: (_) {}));
    expect(_plate, findsNothing);
    expect(oldCurrent.isDark(0, 0), isFalse);
    expect(newSource.calls, isEmpty);
    final stale = _frame(1);
    oldSource.calls[1].completer.complete(stale);
    await tester.pump();
    expect(stale.isDark(1, 0), isFalse);
    expect(newSource.calls.map((call) => call.position), [0]);
    expect(_plate, findsNothing);

    final current = _frame(2);
    newSource.calls.single.completer.complete(current);
    await tester.pump();
    expect(_paintedFrame(tester), same(current));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('switching sources delays the loading label until 300 ms', (
    tester,
  ) async {
    final first = _FakeSource(1);
    final quick = _FakeSource(2);
    final slow = _FakeSource(3);
    await _showFirst(tester, first);
    final plate = find.byKey(const ValueKey('qr-plate-square'));
    final preparing = find.text('Preparing QR…');

    await tester.pumpWidget(_host(quick, onUnavailable: (_) {}));
    expect(plate, findsOneWidget);
    expect(_plate, findsNothing);
    expect(preparing, findsNothing);
    await tester.pump(const Duration(milliseconds: 70));
    quick.calls.single.completer.complete(_frame(1));
    await tester.pump();
    expect(_plate, findsOneWidget);
    expect(preparing, findsNothing);

    await tester.pumpWidget(_host(slow, onUnavailable: (_) {}));
    await tester.pump(const Duration(milliseconds: 299));
    expect(plate, findsOneWidget);
    expect(_plate, findsNothing);
    expect(preparing, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(preparing, findsOneWidget);
    slow.calls.single.completer.complete(_frame(2));
    await tester.pump();
    expect(_plate, findsOneWidget);
    expect(preparing, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('dispose closes both the current and a late pending frame', (
    tester,
  ) async {
    final source = _FakeSource(2);
    await _showFirst(tester, source);
    final current = _paintedFrame(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(current.isDark(0, 0), isFalse);

    final late = _frame(1);
    source.calls[1].completer.complete(late);
    await tester.pump();
    expect(late.isDark(1, 0), isFalse);
  });

  for (final viewport in <CaptureViewport>[
    ...captureViewports.take(2),
    (
      name: 'compact',
      size: const Size(320, 568),
      textScale: 2,
      brightness: Brightness.dark,
    ),
    (
      name: 'landscape',
      size: const Size(844, 390),
      textScale: 2,
      brightness: Brightness.dark,
    ),
    (
      name: 'tablet',
      size: const Size(768, 1024),
      textScale: 1,
      brightness: Brightness.dark,
    ),
  ]) {
    testWidgets('public full-screen QR ${viewport.name}', (tester) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      final boundary = GlobalKey();
      final signature = viewport.brightness == Brightness.dark;
      final title = signature
          ? ScreenCopy.signedResponseQr
          : ScreenCopy.connectionQr;
      final source = _FakeSource(2);
      final frame = QrFrame.fromNativeBytes(
        85,
        File('test/support/public_qr_fixture.bin').readAsBytesSync(),
      );
      addTearDown(frame.close);
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: Scaffold(
              body: SafeArea(
                child: Align(
                  alignment: const Alignment(0, -0.45),
                  child: signature
                      ? LazyQrFramePlayer(
                          source: source,
                          label: ScreenCopy.signedResponseQr,
                          maxSide: 272,
                          platePadding: 16,
                          onUnavailable: (_) => fail('unavailable'),
                        )
                      : QrFramePlayer(
                          frames: [frame],
                          label: ScreenCopy.connectionQr,
                          isClosed: () => frame.isClosed,
                          maxSide: 272,
                          quietZoneInPlate: true,
                          platePadding: 16,
                        ),
                ),
              ),
            ),
          ),
        ),
      );
      if (signature) {
        source.calls.single.completer.complete(frame);
        await tester.pump();
      }
      Future<void> capture(String phase) async {
        if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isEmpty) {
          return;
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'public-qr-$phase',
          viewport: viewport,
          primaryControls: [title],
          evidence: const {'fixture': 'Frozen public matrix for layout only'},
        );
      }

      final original = tester.getRect(_plate);
      await tester.tap(_plate);
      await tester.pump();
      expect(tester.getRect(_plate), original);
      await tester.pump(const Duration(milliseconds: 130));
      final opening = tester.getRect(_plate);
      final landscape = viewport.size.width > viewport.size.height;
      if (!landscape) {
        expect(
          opening.width,
          inExclusiveRange(original.width, viewport.size.width - 24),
        );
      }
      expect(_paintedFrame(tester), same(frame));
      await capture('opening');
      await tester.pump(const Duration(milliseconds: 130));
      final expanded = tester.getRect(_plate);
      if (!landscape) {
        expect(expanded.width, viewport.size.width - 24);
        expect(expanded.center, viewport.size.center(Offset.zero));
      } else {
        expect(expanded.width, greaterThanOrEqualTo(original.width));
      }
      final close = vaultControl(VaultSemanticIds.qrCloseFullscreen)
          .hitTestable();
      for (final control in [
        close,
        if (signature) ...[_playPause.hitTestable(), _next.hitTestable()],
      ]) {
        final box = tester.getRect(control);
        expect(box.overlaps(expanded), isFalse);
        expect(box.shortestSide, greaterThanOrEqualTo(48));
      }
      expect(find.text(title).hitTestable(), findsNothing);
      expect(_next.hitTestable(), signature ? findsOneWidget : findsNothing);
      await capture('fullscreen');
      await tester.tap(vaultControl(VaultSemanticIds.qrCloseFullscreen));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(_plate), opening);
      expect(_paintedFrame(tester), same(frame));
      await capture('closing');
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(_plate), original);
      expect(find.text(title), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('tap during expansion reverses from the current live matrix', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final source = _FakeSource(1);
    await _showFirst(tester, source);
    final original = tester.getRect(_plate);
    await tester.tap(_plate);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    final midpoint = tester.getRect(_plate);
    expect(midpoint.width, greaterThan(original.width));
    await tester.tap(_plate);
    await tester.pump();
    expect(tester.getRect(_plate), midpoint);
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getSize(_plate).width,
      inExclusiveRange(original.width, midpoint.width),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getRect(_plate), original);
    expect(source.calls, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'full-screen playback keeps prefetch, dwell, pause and manual order',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final source = _FakeSource(2, repairFrameCount: 1);
      await tester.pumpWidget(
        _host(
          source,
          onUnavailable: (_) => fail('unavailable'),
          frameInterval: const Duration(milliseconds: 167),
          helpOpen: false,
        ),
      );
      final first = _frame(0), second = _frame(1);
      source.calls.single.completer.complete(first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(_plate);
      await tester.pump();
      source.calls.last.completer.complete(second);
      await tester.pump(const Duration(milliseconds: 66));
      expect(_paintedFrame(tester), same(first));
      expect(tester.getSize(_plate).width, inExclusiveRange(224, 366));
      await tester.pump(const Duration(milliseconds: 1));
      expect(_paintedFrame(tester), same(second));
      expect(first.isClosed, isTrue);
      await tester.tap(_playPause.hitTestable());
      await tester.pump();
      await tester.tap(_plate);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(_paintedFrame(tester), same(second));
      expect(source.calls.map((c) => c.position), [0, 1]);
      await tester.tap(_plate);
      await tester.pump();
      await tester.tap(_next.hitTestable());
      source.calls.last.completer.complete(_frame(2));
      await tester.pump();
      expect(source.calls.map((c) => c.position), [0, 1, 0]);
      await tester.tap(_playPause.hitTestable());
      await tester.pump(const Duration(milliseconds: 100));
      expect(source.calls.map((c) => c.position), [0, 1, 0, 1]);
      expect(source.maximumActiveLoads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('background and TickerMode hide, close, and reacquire', (
    tester,
  ) async {
    final source = _FakeSource(2);
    await _showFirst(tester, source);
    await tester.tap(_plate);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final close = find.bySemanticsIdentifier(
      VaultSemanticIds.qrCloseFullscreen,
    );
    expect(close, findsOneWidget);
    final first = _paintedFrame(tester);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(close, findsNothing);
    expect(_plate, findsNothing);
    expect(first.isDark(0, 0), isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(source.calls.map((call) => call.position), [0, 0]);
    final resumed = _frame(2);
    source.calls[1].completer.complete(resumed);
    await tester.pump();
    await tester.pump();
    expect(_plate, findsOneWidget);

    await tester.pumpWidget(
      _host(source, onUnavailable: (_) {}, tickerEnabled: false),
    );
    expect(_plate, findsNothing);
    expect(resumed.isDark(2, 0), isFalse);
    await tester.pumpWidget(
      _host(source, onUnavailable: (_) {}, tickerEnabled: true),
    );
    expect(source.calls.map((call) => call.position), [0, 0, 0]);
    source.calls[2].completer.complete(_frame(3));
    await tester.pump();
    await tester.pump();
    expect(_plate, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a covered route hides and closes until the route is current', (
    tester,
  ) async {
    final source = _FakeSource(2);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _host(source, onUnavailable: (_) {}, navigatorKey: navigatorKey),
    );
    source.calls.single.completer.complete(_frame(0));
    await tester.pump();
    await tester.tap(_plate);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final close = find.bySemanticsIdentifier(
      VaultSemanticIds.qrCloseFullscreen,
    );
    expect(close, findsOneWidget);
    final current = _paintedFrame(tester);

    unawaited(
      navigatorKey.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold()),
      ),
    );
    await tester.pump();
    expect(close, findsNothing);
    expect(_plate, findsNothing);
    await tester.pumpAndSettle();
    expect(current.isDark(0, 0), isFalse);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(source.calls.map((call) => call.position), [0, 0]);
    source.calls[1].completer.complete(_frame(1));
    await tester.pump();
    await tester.pump();
    expect(_plate, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('source closure hides the QR and reports unavailable once', (
    tester,
  ) async {
    final source = _FakeSource(1);
    var unavailable = 0;
    await _showFirst(tester, source, onUnavailable: (_) => unavailable++);
    await tester.tap(_plate);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final close = find.bySemanticsIdentifier(
      VaultSemanticIds.qrCloseFullscreen,
    );
    expect(close, findsOneWidget);
    final current = _paintedFrame(tester);
    source.isClosed = true;
    await tester.pumpWidget(_host(source, onUnavailable: (_) => unavailable++));
    await tester.pump();
    expect(close, findsNothing);
    expect(_plate, findsNothing);
    expect(current.isDark(0, 0), isFalse);
    expect(unavailable, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(unavailable, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const primaryLimit = ResponseLimits.maximumFrames;
  for (final count in [13, primaryLimit, primaryLimit + 1]) {
    testWidgets('round player checks the primary limit for $count frames', (
      tester,
    ) async {
      final source = _FakeSource(count);
      var unavailable = 0;
      await tester.pumpWidget(
        _host(
          source,
          maximumFrameCount: primaryLimit,
          onUnavailable: (_) => unavailable++,
        ),
      );
      await tester.pump();
      if (count > primaryLimit) {
        expect(source.calls, isEmpty);
        expect(unavailable, 1);
      } else {
        expect(source.calls.single.position, 0);
        source.calls.single.completer.complete(_frame(0));
        await tester.pump();
        await tester.pump();
        expect(_plate, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 249));
        expect(source.calls, hasLength(1));
        await tester.pump(const Duration(milliseconds: 1));
        expect(source.calls, hasLength(2));
        final late = _frame(1);
        await tester.pumpWidget(const SizedBox.shrink());
        source.calls.last.completer.complete(late);
        await tester.pump();
        expect(late.isDark(1, 0), isFalse);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('changing admitted capacity invalidates an outstanding load', (
    tester,
  ) async {
    final source = _FakeSource(32);
    var unavailable = 0;
    await tester.pumpWidget(
      _host(source, maximumFrameCount: 32, onUnavailable: (_) => unavailable++),
    );
    final pending = source.calls.single;
    await tester.pumpWidget(_host(source, onUnavailable: (_) => unavailable++));
    await tester.pump();
    expect(unavailable, 1);
    final late = _frame(0);
    pending.completer.complete(late);
    await tester.pump();
    expect(late.isDark(0, 0), isFalse);
    expect(_plate, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an invalid native frame count never starts a load', (
    tester,
  ) async {
    final source = _FakeSource(13);
    var unavailable = 0;
    await tester.pumpWidget(_host(source, onUnavailable: (_) => unavailable++));
    await tester.pump();
    expect(source.calls, isEmpty);
    expect(_plate, findsNothing);
    expect(unavailable, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('native load failure is fail closed and reports once', (
    tester,
  ) async {
    final source = _FakeSource(2);
    var unavailable = 0;
    NativeFailure? reported;
    const failure = NativeFailure('native');
    await tester.pumpWidget(
      _host(
        source,
        onUnavailable: (value) {
          unavailable++;
          reported = value;
        },
      ),
    );
    source.calls.single.completer.completeError(failure);
    await tester.pump();
    await tester.pump();
    expect(_plate, findsNothing);
    expect(unavailable, 1);
    expect(reported, same(failure));
    expect(source.calls.length, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(unavailable, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('untyped load failure is normalized before reporting', (
    tester,
  ) async {
    final source = _FakeSource(1);
    NativeFailure? reported;
    await tester.pumpWidget(
      _host(source, onUnavailable: (failure) => reported = failure),
    );
    source.calls.single.completer.completeError(StateError('private payload'));
    await tester.pump();
    await tester.pump();

    expect(reported?.code, 'response_frame_unavailable');
    expect(reported?.diagnostic, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'reuses square quiet-zone painter and 44 targets at 320/200% $brightness',
      (tester) async {
        final source = _FakeSource(2);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          _host(
            source,
            onUnavailable: (_) {},
            maxWidth: 280,
            textScale: 2,
            brightness: brightness,
            reduceMotion: true,
            boundaryKey: boundaryKey,
          ),
        );
        source.calls.single.completer.complete(_frame(0));
        await tester.pump();

        final plate = tester.getRect(
          find.byKey(const ValueKey('qr-plate-square')),
        );
        final controls = tester.getRect(_controls);
        expect(plate.width, 280);
        expect(plate.height, 280);
        expect(controls.width, closeTo(plate.width, 1));
        expect(controls.top, greaterThanOrEqualTo(plate.bottom));
        expect(_next, findsOneWidget);
        await tester.tap(_playPause);
        await tester.pump();
        for (final target in [_playPause, _next]) {
          expect(tester.getRect(target).width, greaterThanOrEqualTo(44));
          expect(tester.getRect(target).height, greaterThanOrEqualTo(44));
        }
        expect(
          tester.widget<CustomPaint>(_plate).painter,
          isA<QrMatrixPainter>(),
        );

        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          int pixel(int x, int y, int channel) =>
              bytes!.getUint8((y * image.width + x) * 4 + channel);
          // The quiet zone takes the theme's QR plate.
          final plate = brightness == Brightness.dark ? 0xEB : 0xFF;
          expect(pixel(28, 28, 0), plate);
          expect(pixel(28, 28, 1), plate);
          expect(pixel(44, 44, 0), 0);
          expect(pixel(44, 44, 1), 0);
          image.dispose();
        });

        await tester.tap(_playPause);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(source.calls.map((call) => call.position), [0, 1]);
        final next = _frame(1);
        source.calls[1].completer.complete(next);
        await tester.pump();
        await tester.pump();
        expect(_paintedFrame(tester), same(next));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
