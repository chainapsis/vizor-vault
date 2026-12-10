import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/warn_mark.dart';

class _Canvas implements Canvas {
  final discs = <(Offset, double, Color)>[];
  final arcs = <(Rect, double, double, Paint)>[];
  @override
  void drawCircle(Offset center, double radius, Paint paint) =>
      discs.add((center, radius, paint.color));
  @override
  void drawArc(
    Rect bounds,
    double start,
    double sweep,
    bool center,
    Paint paint,
  ) => arcs.add((bounds, start, sweep, paint));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

double _out(double value) =>
    VaultMotion.easeOut.transform(value.clamp(0.0, 1.0));

Future<void> _pump(
  WidgetTester tester, {
  ResultTone tone = ResultTone.ok,
  IconData? icon,
  Duration? glyphDelay,
  double size = 72,
  bool reduced = false,
  bool accessibleNavigation = false,
  int rebuild = 0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: reduced,
          accessibleNavigation: accessibleNavigation,
        ),
        child: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ResultBadge(
                  tone: tone,
                  icon: icon,
                  glyphDelay: glyphDelay,
                  size: size,
                ),
                Text('Unrelated rebuild $rebuild'),
                TextButton(onPressed: () {}, child: const Text('Close')),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

_Canvas _geometry(WidgetTester tester) {
  final badge = find.byType(ResultBadge);
  expect(tester.getSize(badge), const Size(72, 72));
  expect(
    find.descendant(of: badge, matching: find.byType(Transform)),
    findsNothing,
    reason: 'Option A never scales the mark.',
  );
  final painted = find.descendant(
    of: badge,
    matching: find.byType(CustomPaint),
  );
  expect(painted, findsOneWidget);
  final canvas = _Canvas();
  tester
      .widget<CustomPaint>(painted)
      .painter!
      .paint(canvas, const Size(72, 72));
  return canvas;
}

bool _badgeAnimating(WidgetTester tester) =>
    (tester
                .widget<AnimatedBuilder>(
                  find.descendant(
                    of: find.byType(ResultBadge),
                    matching: find.byType(AnimatedBuilder),
                  ),
                )
                .animation
            as AnimationController)
        .isAnimating;

void _expectFrame(WidgetTester tester, int ms, {bool reduced = false}) {
  final canvas = _geometry(tester);
  expect(canvas.discs, hasLength(1));
  final (center, radius, fill) = canvas.discs.single;
  expect(center, const Offset(36, 36));
  expect(radius, 36);
  final colors = tester.element(find.byType(ResultBadge)).colors;
  final base = switch (tester
      .widget<ResultBadge>(find.byType(ResultBadge))
      .tone) {
    ResultTone.ok => colors.okSoft,
    ResultTone.warn => colors.warn,
    ResultTone.danger => colors.dangerSoft,
    ResultTone.neutral => colors.surfaceSunken,
  };
  expect(fill.a, closeTo(base.a * (reduced ? 1 : _out(ms / 180)), 1 / 255));
  final ringAlpha = reduced || ms >= 420
      ? 0.0
      : .24 * (ms < 260 ? 1 : 1 - _out((ms - 260) / 160));
  if (ringAlpha == 0) {
    expect(canvas.arcs, isEmpty, reason: 'No lasting result outline.');
  } else {
    expect(canvas.arcs, hasLength(1));
    final (bounds, start, sweep, paint) = canvas.arcs.single;
    expect(bounds, const Rect.fromLTWH(2, 2, 68, 68));
    expect(start, -math.pi / 2);
    expect(sweep, closeTo(math.pi * 2 * _out(ms / 260), .001));
    expect(paint.strokeWidth, closeTo(1.6, .00001));
    expect(paint.style, PaintingStyle.stroke);
    expect(paint.color.a, closeTo(ringAlpha, 1 / 255));
  }
  expect(
    tester.widget<TextButton>(find.byType(TextButton)).onPressed,
    isNotNull,
  );
}

void _expectGlyph(WidgetTester tester, ResultTone tone, int ms) {
  final badge = find.byType(ResultBadge);
  final clips = find.descendant(of: badge, matching: find.byType(ClipPath));
  if (ms >= 300) {
    expect(clips, findsNothing, reason: 'The settled mark is the actual icon.');
    return;
  }
  if (tone == ResultTone.neutral) {
    final dots = find.descendant(of: badge, matching: find.byType(Opacity));
    expect(dots, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      expect(
        tester.widget<Opacity>(dots.at(i)).opacity,
        closeTo(_out((ms - 90 - i * 45) / 90), .001),
      );
    }
    return;
  }
  expect(clips, findsOneWidget);
  final path = tester
      .widget<ClipPath>(clips)
      .clipper!
      .getClip(const Size(36, 36));
  if (ms == 0 || tone == ResultTone.ok && ms == 90) {
    expect(path.getBounds().isEmpty, isTrue);
  } else {
    expect(path.getBounds().isEmpty, isFalse);
  }
  if (tone == ResultTone.danger && ms == 90) {
    expect(path.contains(const Offset(9, 9)), isTrue);
    expect(
      path.contains(const Offset(27, 9)),
      isFalse,
      reason: 'The second danger stroke starts 45ms after the first.',
    );
    expect(
      path.contains(const Offset(21, 15)),
      isFalse,
      reason: 'The first stroke must not expose a second-stroke spur.',
    );
  }
}

void main() {
  testWidgets(
    'bare information mark retains neutral stroke timing and interruption',
    (tester) async {
      await _pump(tester, tone: ResultTone.neutral, icon: VaultIcons.infoI);
      final badge = find.byType(ResultBadge);
      final clips = find.descendant(of: badge, matching: find.byType(ClipPath));
      final fades = find.descendant(of: badge, matching: find.byType(Opacity));
      Path mask() =>
          tester.widget<ClipPath>(clips).clipper!.getClip(const Size(36, 36));
      expect(clips, findsOneWidget);
      expect(fades, findsNothing);
      expect(mask().getBounds().isEmpty, isTrue);
      await tester.pump(const Duration(milliseconds: 90));
      _expectFrame(tester, 90);
      expect(mask().getBounds().isEmpty, isTrue);
      await tester.pump(const Duration(milliseconds: 90));
      _expectFrame(tester, 180);
      expect(mask().contains(const Offset(18, 8)), isTrue);
      expect(mask().contains(const Offset(18, 18)), isTrue);
      await _pump(tester, tone: ResultTone.warn);
      _expectFrame(tester, 0, reduced: true);
      expect(find.byIcon(VaultIcons.infoI), findsNothing);
      await _pump(
        tester,
        tone: ResultTone.neutral,
        icon: VaultIcons.infoI,
        reduced: true,
      );
      expect(clips, findsNothing);
      _expectFrame(tester, 0, reduced: true);
      expect(find.byIcon(VaultIcons.infoI), findsOneWidget);
      expect(_badgeAnimating(tester), isFalse);
    },
  );

  testWidgets('neutral notice keeps its prior glyph delay at forty points', (
    tester,
  ) async {
    await _pump(
      tester,
      tone: ResultTone.neutral,
      icon: VaultIcons.infoI,
      glyphDelay: VaultMotion.stagger,
      size: 40,
    );
    final badge = find.byType(ResultBadge);
    expect(tester.getSize(badge), const Size.square(40));
    final clips = find.descendant(of: badge, matching: find.byType(ClipPath));
    Path mask() =>
        tester.widget<ClipPath>(clips).clipper!.getClip(const Size(20, 20));
    await tester.pump(VaultMotion.stagger);
    expect(mask().getBounds().isEmpty, isTrue);
    await tester.pump(VaultMotion.stagger);
    expect(mask().getBounds().isEmpty, isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(clips, findsNothing);
    expect(find.byIcon(VaultIcons.infoI), findsOneWidget);
  });

  for (final tone in ResultTone.values) {
    testWidgets('draw samples retain circle geometry for ${tone.name}', (
      tester,
    ) async {
      await _pump(tester, tone: tone);
      var previous = 0;
      for (final ms in [0, 90, 180, 300, 700]) {
        await tester.pump(Duration(milliseconds: ms - previous));
        _expectFrame(tester, ms);
        _expectGlyph(tester, tone, ms);
        previous = ms;
      }
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('reduced ${tone.name} is final at the first frame', (
      tester,
    ) async {
      await _pump(tester, tone: tone, reduced: true);
      _expectFrame(tester, 0, reduced: true);
      await tester.pump(const Duration(milliseconds: 700));
      _expectFrame(tester, 700, reduced: true);
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('mid-draw replacement cancels into the new final mark', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 90));
    await _pump(tester, tone: ResultTone.warn);
    _expectFrame(tester, 0, reduced: true);
    expect(find.byIcon(VaultIcons.alert), findsOneWidget);
    expect(find.byIcon(VaultIcons.check), findsNothing);
    await tester.pump(const Duration(milliseconds: 700));
    _expectFrame(tester, 700, reduced: true);
    expect(_badgeAnimating(tester), isFalse);
  });

  testWidgets('enabling reduced motion settles; disabling it does not replay', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 90));
    await _pump(tester, reduced: true);
    _expectFrame(tester, 0, reduced: true);
    await _pump(tester);
    _expectFrame(tester, 0, reduced: true);
    await tester.pump(const Duration(milliseconds: 700));
    expect(_badgeAnimating(tester), isFalse);
  });

  testWidgets('accessible navigation uses the same immediate final mark', (
    tester,
  ) async {
    await _pump(tester, accessibleNavigation: true);
    _expectFrame(tester, 0, reduced: true);
  });

  testWidgets(
    'OS Reduce Motion settles immediately without replay on disable',
    (tester) async {
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await _pump(tester);
      await tester.pump(const Duration(milliseconds: 90));
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      await tester.pump();
      _expectFrame(tester, 0, reduced: true);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: false);
      await tester.pump();
      _expectFrame(tester, 0, reduced: true);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('inactivity cancels an unfinished mark into its final state', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 90));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    _expectFrame(tester, 0, reduced: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    _expectFrame(tester, 0, reduced: true);
  });

  testWidgets('unrelated rebuilds and foreground return do not replay', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 700));
    await _pump(tester, rebuild: 1);
    _expectFrame(tester, 0, reduced: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    _expectFrame(tester, 0, reduced: true);
  });

  testWidgets('custom icon and neutral close keep their actual glyph', (
    tester,
  ) async {
    await _pump(tester, tone: ResultTone.neutral, icon: VaultIcons.close);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.byIcon(VaultIcons.close), findsOneWidget);
    expect(find.byIcon(VaultIcons.more), findsNothing);
    await _pump(tester, tone: ResultTone.ok, icon: Icons.star);
    expect(find.byIcon(Icons.star), findsOneWidget);
    expect(find.byIcon(VaultIcons.check), findsNothing);
  });

  testWidgets('disposing an active result leaves no ticker', (tester) async {
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 90));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 700));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inline WarnMark remains static', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Center(child: WarnMark()),
      ),
    );
    expect(tester.getSize(find.byType(WarnMark)), const Size(20, 20));
    await tester.pump(const Duration(milliseconds: 700));
    expect(tester.binding.transientCallbackCount, 0);
  });
}
