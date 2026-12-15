import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';

const _task = ValueKey('task');
const _other = ValueKey('other');

ui.DisplayFeature _feature(
  Rect bounds, {
  ui.DisplayFeatureType type = ui.DisplayFeatureType.hinge,
  ui.DisplayFeatureState state = ui.DisplayFeatureState.unknown,
}) => ui.DisplayFeature(bounds: bounds, type: type, state: state);

Future<VaultWindowMode> _pump(
  WidgetTester tester,
  Size size, {
  EdgeInsets safe = EdgeInsets.zero,
  EdgeInsets ime = EdgeInsets.zero,
  List<ui.DisplayFeature> features = const [],
  Size primary = const Size(327, 440),
  Size? companion = const Size(300, 400),
  double scale = 1,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  late VaultWindowMode mode;
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(
          size: size,
          viewPadding: safe,
          padding: safe,
          viewInsets: ime,
          displayFeatures: features,
          textScaler: TextScaler.linear(scale),
        ),
        child: Builder(
          builder: (context) {
            // Model a fixed plate with a scalable heading and controls.
            final heading = MediaQuery.textScalerOf(context).scale(40);
            final layout = VaultWindowLayout.of(
              context,
              primaryMinimum: Size(primary.width, primary.height + heading),
              companionMinimum: companion,
            );
            mode = layout.mode;
            if (layout.companion != null) expect(layout.unusedPane, isNull);
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fromRect(
                  rect: layout.primary,
                  child: const SizedBox(key: _task),
                ),
                if (layout.companion case final rect?)
                  Positioned.fromRect(
                    rect: rect,
                    child: const SizedBox(key: _other),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
  expect(find.byKey(_task), findsOneWidget);
  return mode;
}

Future<void> _pumpTask(
  WidgetTester tester,
  List<ui.DisplayFeature> features,
) async {
  const size = Size(900, 800);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(size: size, displayFeatures: features),
        child: const VaultTaskFrame(
          minimum: Size(272, 320),
          backgroundColor: Color(0xff111111),
          child: SizedBox(key: _task),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'a decorative mark follows the unused pane without taking input',
    (t) async {
      final mark = find.byType(CustomPaint);
      await _pumpTask(t, [_feature(const Rect.fromLTWH(400, 0, 24, 800))]);
      final task = t.element(find.byKey(_task));
      expect(
        t.getRect(find.byKey(_task)),
        const Rect.fromLTWH(424, 0, 476, 800),
      );
      expect(t.getCenter(mark), const Offset(200, 400));
      expect(mark.hitTestable(), findsNothing);
      expect(
        find.ancestor(of: mark, matching: find.byType(ExcludeSemantics)),
        findsOneWidget,
      );
      expect(t.hasRunningAnimations, isFalse);

      await _pumpTask(t, [
        _feature(
          const Rect.fromLTWH(0, 400, 900, 0),
          type: ui.DisplayFeatureType.fold,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ]);
      expect(t.getCenter(mark), const Offset(450, 600));
      expect(t.getRect(find.byKey(_task)).bottom, 400);
      await _pumpTask(t, []);
      expect(mark, findsNothing);
      expect(t.element(find.byKey(_task)), same(task));
    },
  );

  testWidgets(
    'gutters, cutouts, flat creases and obstructed panes stay blank',
    (t) async {
      final notch = _feature(
        const Rect.fromLTWH(660, 380, 32, 40),
        type: ui.DisplayFeatureType.cutout,
      );
      for (final features in <List<ui.DisplayFeature>>[
        [],
        [notch],
        [
          _feature(
            const Rect.fromLTWH(450, 0, 0, 800),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
        [_feature(const Rect.fromLTWH(438, 0, 24, 300))],
        [_feature(const Rect.fromLTWH(438, 0, 24, 800)), notch],
        [_feature(const Rect.fromLTWH(60, 0, 24, 800))],
      ]) {
        await _pumpTask(t, features);
        expect(find.byType(CustomPaint), findsNothing);
      }
    },
  );

  testWidgets('600 uses safe width and the outer page stays capped', (t) async {
    const safe = EdgeInsets.fromLTRB(12, 47, 24, 34);
    for (final width in [599.0, 600.0, 839.0]) {
      final mode = await _pump(t, Size(width + 36, 800), safe: safe);
      expect(
        mode,
        width < 600 ? VaultWindowMode.compact : VaultWindowMode.centered,
      );
      final page = t.getRect(find.byKey(_task));
      expect(page.center.dx, 12 + width / 2);
      expect(page.width, width > 680 ? 680 : width);
      expect(page.top, 47);
      expect(page.bottom, 766);
      expect(find.byKey(_other), findsNothing);
    }
  });

  testWidgets('840 fits two 360 columns after gutters', (t) async {
    const safe = EdgeInsets.symmetric(horizontal: 10);
    await _pump(t, const Size(859, 600), safe: safe);
    expect(find.byKey(_other), findsNothing);
    final task = t.element(find.byKey(_task));
    final mode = await _pump(t, const Size(860, 600), safe: safe);
    expect(mode, VaultWindowMode.sideBySide);
    expect(t.getRect(find.byKey(_task)), const Rect.fromLTWH(10, 0, 408, 600));
    expect(
      t.getRect(find.byKey(_other)),
      const Rect.fromLTWH(442, 0, 408, 600),
    );
    expect(t.element(find.byKey(_task)), same(task));
    await _pump(t, const Size(840, 600), companion: const Size(361, 400));
    expect(find.byKey(_other), findsNothing);
    expect(t.element(find.byKey(_task)), same(task));
  });

  testWidgets('single owner stays centered on a wide window', (t) async {
    await _pump(t, const Size(1200, 800), companion: null);
    expect(t.getRect(find.byKey(_task)), const Rect.fromLTWH(260, 0, 680, 800));
    expect(find.byKey(_other), findsNothing);
  });

  testWidgets('IME and scaled controls must both fit', (t) async {
    const size = Size(840, 800);
    const safe = EdgeInsets.only(top: 20, bottom: 34);
    const ime = EdgeInsets.only(bottom: 300);
    final mode = await _pump(t, size, safe: safe, ime: ime);
    expect(mode, VaultWindowMode.sideBySide);
    expect(t.getRect(find.byKey(_task)).height, 480);
    expect(t.getRect(find.byKey(_other)).bottom, 500);
    await _pump(t, size, safe: safe, ime: ime, scale: 2);
    expect(find.byKey(_other), findsNothing);
    expect(t.getRect(find.byKey(_task)).bottom, 500);
    await _pump(t, size, safe: safe, ime: ime, companion: const Size(300, 481));
    expect(find.byKey(_other), findsNothing);
  });

  testWidgets('exclude hinge width and check both segments', (t) async {
    const hinge = Rect.fromLTWH(420, 0, 24, 800);
    final features = [_feature(hinge)];
    await _pump(t, const Size(863, 800), features: features);
    expect(find.byKey(_other), findsNothing);
    expect(t.getRect(find.byKey(_task)).right, 420);
    final mode = await _pump(t, const Size(864, 800), features: features);
    expect(mode, VaultWindowMode.sideBySide);
    expect(t.getRect(find.byKey(_task)).right, hinge.left);
    expect(t.getRect(find.byKey(_other)).left, hinge.right);
    // The gross 360 segment has only 312 after page insets.
    await _pump(
      t,
      const Size(1000, 800),
      features: [_feature(const Rect.fromLTWH(360, 0, 24, 800))],
    );
    expect(find.byKey(_other), findsNothing);
    expect(t.getRect(find.byKey(_task)), const Rect.fromLTWH(384, 0, 616, 800));
  });

  testWidgets('half-open crease separates but flat fold does not', (t) async {
    const crease = Rect.fromLTWH(280, 0, 0, 720);
    for (final flat in [false, true]) {
      await _pump(
        t,
        const Size(900, 720),
        features: [
          _feature(
            crease,
            type: ui.DisplayFeatureType.fold,
            state: flat
                ? ui.DisplayFeatureState.postureFlat
                : ui.DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );
      expect(t.getRect(find.byKey(_task)).left, flat ? 0 : 280);
      expect(find.byKey(_other), flat ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('horizontal hinge requires two tall enough segments', (t) async {
    const size = Size(900, 1000);
    final features = [_feature(const Rect.fromLTWH(0, 500, 900, 24))];
    expect(await _pump(t, size, features: features), VaultWindowMode.stacked);
    expect(t.getRect(find.byKey(_task)).bottom, 500);
    expect(t.getRect(find.byKey(_other)).top, 524);
    await _pump(
      t,
      size,
      features: features,
      ime: const EdgeInsets.only(bottom: 100),
    );
    expect(find.byKey(_other), findsNothing);
    expect(t.getRect(find.byKey(_task)).bottom, 500);
  });

  testWidgets('edge cutouts retain fit regardless of hinge order', (t) async {
    final top = _feature(
      const Rect.fromLTWH(185, 0, 20, 50),
      type: ui.DisplayFeatureType.cutout,
    );
    final single = await _pump(t, const Size(390, 800), features: [top]);
    expect(single, VaultWindowMode.compact);
    expect(find.byKey(_other), findsNothing);
    final page = t.getRect(find.byKey(_task));
    expect(page, const Rect.fromLTWH(0, 50, 390, 750));
    expect(page.width - 48, greaterThanOrEqualTo(327));
    expect(page.height, greaterThanOrEqualTo(480));

    for (final (size, cut, expected) in const [
      (
        Size(390, 800),
        Rect.fromLTWH(0, 10, 20, 20),
        Rect.fromLTWH(0, 30, 390, 770),
      ),
      (
        Size(430, 500),
        Rect.fromLTWH(20, 0, 30, 40),
        Rect.fromLTWH(50, 0, 380, 500),
      ),
    ]) {
      final partial = _feature(cut, type: ui.DisplayFeatureType.cutout);
      final mode = await _pump(t, size, features: [partial]);
      expect(mode, VaultWindowMode.compact);
      expect(find.byKey(_other), findsNothing);
      final frame = t.getRect(find.byKey(_task));
      expect(frame, expected);
      expect(frame.overlaps(cut), isFalse);
      expect(frame.width - 48, greaterThanOrEqualTo(327));
      expect(frame.height, greaterThanOrEqualTo(480));
    }

    // Both rows are too short. Equal fitting alternatives stay on their
    // own sides of the hinge. Keep one task on the left in either order.
    final obstacles = [
      _feature(const Rect.fromLTWH(430, 0, 40, 500)),
      for (final x in [20.0, 850.0])
        _feature(
          Rect.fromLTWH(x, 0, 30, 40),
          type: ui.DisplayFeatureType.cutout,
        ),
    ];
    for (final order in [obstacles, obstacles.reversed.toList()]) {
      final mode = await _pump(t, const Size(900, 500), features: order);
      expect(mode, VaultWindowMode.compact);
      expect(find.byKey(_other), findsNothing);
      final task = t.getRect(find.byKey(_task));
      expect(task, const Rect.fromLTWH(50, 0, 380, 500));
      for (final obstacle in obstacles) {
        expect(task.overlaps(obstacle.bounds), isFalse);
      }
    }

    const size = Size(900, 800);
    final hinge = _feature(const Rect.fromLTWH(438, 0, 24, 800));
    for (final bounds in const [
      Rect.fromLTWH(380, 0, 140, 40),
      Rect.fromLTWH(419, 0, 62, 40),
    ]) {
      final notch = _feature(bounds, type: ui.DisplayFeatureType.cutout);
      for (final features in [
        [notch, hinge],
        [hinge, notch],
      ]) {
        final mode = await _pump(
          t,
          size,
          features: features,
          primary: const Size(380, 440),
        );
        expect(mode, VaultWindowMode.sideBySide);
        final first = t.getRect(find.byKey(_task));
        final last = t.getRect(find.byKey(_other));
        expect(first, const Rect.fromLTWH(0, 40, 438, 760));
        expect(last, const Rect.fromLTWH(462, 40, 438, 760));
        for (final frame in [first, last]) {
          expect(frame.width - 48, greaterThanOrEqualTo(380));
          expect(frame.height, greaterThanOrEqualTo(480));
          expect(frame.overlaps(bounds), isFalse);
          expect(frame.overlaps(hinge.bounds), isFalse);
        }
      }
    }
  });

  testWidgets('full keyboard coverage leaves zero usable area', (t) async {
    const size = Size(900, 800);
    await _pump(t, size, ime: const EdgeInsets.only(bottom: 800));
    expect(t.getSize(find.byKey(_task)), Size.zero);
    expect(find.byKey(_other), findsNothing);
  });
}
