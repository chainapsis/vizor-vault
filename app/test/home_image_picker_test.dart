import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/home_art_store.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/copy/shell_copy.dart';
import 'package:vault/ui/home_art_controller.dart';
import 'package:vault/ui/home_image_picker.dart';
import 'package:vault/ui/scroll_affordance.dart';

import 'support/uiux_round1_capture.dart' show loadCaptureFonts;

class _Store implements HomeArtStore {
  HomeArt value = HomeArt.letter;
  bool failRead = false, failWrite = false;
  Completer<void>? writeGate;
  final writes = <HomeArt>[];
  @override
  Future<HomeArt> read() async {
    if (failRead) throw StateError('private detail');
    return value;
  }

  @override
  Future<void> write(HomeArt next) async {
    writes.add(next);
    if (writeGate != null) await writeGate!.future;
    if (failWrite) throw StateError('private detail');
    value = next;
  }
}

class _Preview {
  final layouts = <HomeArt, ({Size constraints, MediaQueryData media})>{};
  int taps = 0;
  Widget build(BuildContext context, HomeArt art) => LayoutBuilder(
    builder: (context, bounds) {
      layouts[art] = (
        constraints: bounds.biggest,
        media: MediaQuery.of(context),
      );
      return ColoredBox(
        color: Colors.white,
        child: Center(
          child: TextButton(
            onPressed: () => taps++,
            child: const Text('Preview internals must not be exposed'),
          ),
        ),
      );
    },
  );
}

Future<void> _open(
  WidgetTester t,
  HomeArtController controller,
  _Preview preview, {
  Size size = const Size(390, 844),
  double scale = 1,
  Brightness brightness = Brightness.light,
  bool reduced = false,
}) async {
  t.view
    ..physicalSize = size
    ..devicePixelRatio = 1
    ..padding = const FakeViewPadding(top: 47, bottom: 34)
    ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  t.platformDispatcher.accessibilityFeaturesTestValue =
      FakeAccessibilityFeatures(
        disableAnimations: reduced,
        reduceMotion: reduced,
      );
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
  await t.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      scrollBehavior: const VaultScrollBehavior(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => HomeImagePicker(
                  controller: controller,
                  previewBuilder: preview.build,
                ),
              ),
            ),
            child: const Text('Open picker'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('Open picker'));
  await t.pumpAndSettle();
}

Future<void> _next(WidgetTester t) async {
  final rect = t.getRect(find.byKey(const ValueKey('home-image-carousel')));
  await t.dragFrom(rect.center, const Offset(-160, 0));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets(
    'full viewport precedes scale; neighbours have16gap and applied26badge',
    (t) async {
      final store = _Store();
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      await controller.load();
      final preview = _Preview();
      await _open(t, controller, preview);
      final centre = t.getRect(
        find.byKey(const ValueKey('home-image-card-letter')),
      );
      final neighbour = t.getRect(
        find.byKey(const ValueKey('home-image-card-ronin')),
      );
      expect(centre.width, closeTo(390 * .64, .01));
      expect(centre.height, closeTo(844 * .64, .01));
      expect(neighbour.width, closeTo(390 * .55, .01));
      expect(neighbour.height, closeTo(844 * .55, .01));
      expect(neighbour.left - centre.right, closeTo(16, .01));
      expect(
        t.getSize(find.byKey(const ValueKey('home-image-applied-letter'))),
        const Size.square(26),
      );
      for (final layout in preview.layouts.values) {
        expect(layout.constraints, const Size(390, 844));
        expect(layout.media.size, const Size(390, 844));
        expect(
          layout.media.viewPadding,
          const EdgeInsets.only(top: 47, bottom: 34),
        );
      }
      await t.tapAt(centre.center);
      await t.pumpAndSettle();
      expect(preview.taps, 0);
      expect(store.writes, isEmpty);
      expect(
        t.getSize(find.byKey(const ValueKey('home-image-dot-letter'))),
        const Size(18, 6),
      );
      expect(
        t.getSize(find.byKey(const ValueKey('home-image-dot-ronin'))),
        const Size(6, 6),
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('neighbour tap and swipe only browse; Back discards the draft', (
    t,
  ) async {
    final store = _Store();
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    await controller.load();
    await _open(t, controller, _Preview());
    final neighbour = t.getRect(
      find.byKey(const ValueKey('home-image-card-ronin')),
    );
    await t.tapAt(Offset(375, neighbour.center.dy));
    await t.pumpAndSettle();
    expect(
      t.getSize(find.byKey(const ValueKey('home-image-dot-ronin'))),
      const Size(18, 6),
    );
    await _next(t);
    expect(
      t.getSize(find.byKey(const ValueKey('home-image-dot-dragon'))),
      const Size(18, 6),
    );
    expect(controller.value, HomeArt.letter);
    expect(store.writes, isEmpty);
    await t.tap(find.byKey(const ValueKey('home-image-back')));
    await t.pumpAndSettle();
    expect(find.text('Open picker'), findsOneWidget);
    expect(store.value, HomeArt.letter);
    expect(t.takeException(), isNull);
  });

  testWidgets('system Back discards a browsed choice without writes', (
    t,
  ) async {
    final store = _Store();
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    await controller.load();
    await _open(t, controller, _Preview());
    await _next(t);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(HomeImagePicker), findsNothing);
    expect(store.writes, isEmpty);
  });

  testWidgets(
    'Save awaits acknowledgement, guards pending Back, then pops once',
    (t) async {
      final store = _Store()..writeGate = Completer<void>();
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      await controller.load();
      await _open(t, controller, _Preview());
      await _next(t);
      await t.tap(find.byKey(const ValueKey('home-image-save')));
      await t.pump();
      expect(controller.busy, isTrue);
      expect(controller.value, HomeArt.letter);
      expect(store.writes, [HomeArt.ronin]);
      await t.binding.handlePopRoute();
      await t.pump();
      expect(find.byType(HomeImagePicker), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('home-image-save')));
      await t.pump();
      expect(store.writes, [HomeArt.ronin]);
      store.writeGate!.complete();
      await t.pumpAndSettle();
      expect(find.text('Open picker'), findsOneWidget);
      expect(controller.value, HomeArt.ronin);
      expect(store.value, HomeArt.ronin);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'failed Save keeps choice uncommitted and offers the same Save retry',
    (t) async {
      final store = _Store()..failWrite = true;
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      await controller.load();
      await _open(t, controller, _Preview());
      await _next(t);
      await t.tap(find.byKey(const ValueKey('home-image-save')));
      await t.pumpAndSettle();
      expect(find.text(ScreenCopy.homeImageSaveFailed), findsOneWidget);
      expect(find.textContaining('private detail'), findsNothing);
      expect(controller.value, HomeArt.letter);
      expect(find.byType(HomeImagePicker), findsOneWidget);
      store.failWrite = false;
      await t.tap(find.byKey(const ValueKey('home-image-save')));
      await t.pumpAndSettle();
      expect(find.byType(HomeImagePicker), findsNothing);
      expect(store.value, HomeArt.ronin);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('failed read has a retry action and no false applied badge', (
    t,
  ) async {
    final store = _Store()..failRead = true;
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    await _open(t, controller, _Preview());
    expect(controller.loaded, isFalse);
    expect(find.text(ShellCopy.couldnTLoadTapToRetry), findsOneWidget);
    expect(
      find.byKey(const ValueKey('home-image-applied-letter')),
      findsNothing,
    );
    store
      ..failRead = false
      ..value = HomeArt.ronin;
    await t.tap(find.text(ShellCopy.couldnTLoadTapToRetry));
    await t.pumpAndSettle();
    expect(controller.value, HomeArt.ronin);
    expect(
      t.getSize(find.byKey(const ValueKey('home-image-dot-ronin'))),
      const Size(18, 6),
    );
    expect(store.writes, isEmpty);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      '320 text200 preserves full preview and reachable Save $brightness',
      (t) async {
        final store = _Store()..value = HomeArt.stamp;
        final controller = HomeArtController(store);
        addTearDown(controller.dispose);
        await controller.load();
        final preview = _Preview();
        final size = Size(320, brightness == Brightness.dark ? 693 : 740);
        await _open(
          t,
          controller,
          preview,
          size: size,
          scale: 2,
          brightness: brightness,
        );
        expect(
          find.byKey(const ValueKey('home-image-save')).hitTestable(),
          findsOneWidget,
        );
        expect(
          t.getRect(find.byKey(const ValueKey('home-image-save'))).bottom,
          lessThanOrEqualTo(size.height - 34),
        );
        expect(preview.layouts[HomeArt.stamp]!.constraints, size);
        expect(preview.layouts[HomeArt.stamp]!.media.textScaler.scale(15), 30);
        await t.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -250),
        );
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('home-image-save')).hitTestable(),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('a fast full-width swipe advances one image', (t) async {
    final controller = HomeArtController(_Store());
    addTearDown(controller.dispose);
    await controller.load();
    await _open(t, controller, _Preview());
    final rect = t.getRect(find.byKey(const ValueKey('home-image-carousel')));
    await t.flingFrom(
      Offset(rect.right - 12, rect.center.dy),
      const Offset(-360, 0),
      4000,
    );
    await t.pumpAndSettle();
    expect(
      t.getSize(find.byKey(const ValueKey('home-image-dot-ronin'))),
      const Size(18, 6),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'reduced motion snaps a released swipe without a ballistic transition',
    (t) async {
      final controller = HomeArtController(_Store());
      addTearDown(controller.dispose);
      await controller.load();
      await _open(t, controller, _Preview(), reduced: true);
      final rect = t.getRect(find.byKey(const ValueKey('home-image-carousel')));
      final gesture = await t.startGesture(rect.center);
      await gesture.moveBy(const Offset(-30, 0));
      await t.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(-140, 0));
      await t.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await t.pump();
      final card = t.getRect(
        find.byKey(const ValueKey('home-image-card-ronin')),
      );
      expect(card.center.dx, closeTo(195, .01));
      expect(card.width, closeTo(390 * .64, .01));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'mid-swipe scales interpolate without losing the applied choice',
    (t) async {
      final controller = HomeArtController(_Store());
      addTearDown(controller.dispose);
      await controller.load();
      await _open(t, controller, _Preview());
      final rect = t.getRect(find.byKey(const ValueKey('home-image-carousel')));
      final gesture = await t.startGesture(rect.center);
      await gesture.moveBy(const Offset(-30, 0));
      await t.pump();
      await gesture.moveBy(const Offset(-90, 0));
      await t.pump();
      final width = t
          .getSize(find.byKey(const ValueKey('home-image-card-letter')))
          .width;
      expect(width, greaterThan(390 * .55));
      expect(width, lessThan(390 * .64));
      expect(controller.value, HomeArt.letter);
      expect(
        find.byKey(const ValueKey('home-image-applied-letter')),
        findsOneWidget,
      );
      await gesture.up();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('a late Save acknowledgement cannot pop a replacement route', (
    t,
  ) async {
    final store = _Store()..writeGate = Completer<void>();
    final controller = HomeArtController(store);
    addTearDown(controller.dispose);
    await controller.load();
    await _open(t, controller, _Preview());
    await _next(t);
    await t.tap(find.byKey(const ValueKey('home-image-save')));
    await t.pump();
    final navigator = Navigator.of(t.element(find.byType(HomeImagePicker)));
    unawaited(
      navigator.pushReplacement<void, void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Replacement route')),
        ),
      ),
    );
    await t.pumpAndSettle();
    store.writeGate!.complete();
    await t.pumpAndSettle();
    expect(find.text('Replacement route'), findsOneWidget);
    expect(controller.value, HomeArt.ronin);
    expect(t.takeException(), isNull);
  });

  testWidgets('sixth image keeps its neighbour and saves for reopening', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    try {
      final store = _Store()..value = HomeArt.seer;
      final controller = HomeArtController(store);
      addTearDown(controller.dispose);
      await controller.load();
      await _open(t, controller, _Preview());
      await _next(t);
      expect(
        find.bySemanticsLabel('Knight sealing the letter, 6 of 6'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home-image-card-seer')),
        findsOneWidget,
      );
      expect(
        t.getSize(find.byKey(const ValueKey('home-image-dot-stamp'))),
        const Size(18, 6),
      );
      expect(controller.value, HomeArt.seer);
      expect(store.writes, isEmpty);
      await t.tap(find.byKey(const ValueKey('home-image-save')));
      await t.pumpAndSettle();
      expect(store.writes, [HomeArt.stamp]);
      final reopened = HomeArtController(store);
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.value, HomeArt.stamp);
      expect(HomeArt.defaultValue, HomeArt.letter);
      expect(t.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'semantics expose only card names and reduced motion snaps scales',
    (t) async {
      final semantics = t.ensureSemantics();
      try {
        final controller = HomeArtController(_Store());
        addTearDown(controller.dispose);
        await controller.load();
        await _open(t, controller, _Preview(), reduced: true);
        expect(
          find.bySemanticsLabel('Sealed letter at dawn, 1 of 6'),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel('Preview internals must not be exposed'),
          findsNothing,
        );
        final neighbour = t.getRect(
          find.byKey(const ValueKey('home-image-card-ronin')),
        );
        await t.tapAt(Offset(375, neighbour.center.dy));
        await t.pump();
        expect(
          t.getSize(find.byKey(const ValueKey('home-image-card-ronin'))).width,
          closeTo(390 * .64, .01),
        );
        expect(
          t.getSize(find.byKey(const ValueKey('home-image-card-letter'))).width,
          closeTo(390 * .55, .01),
        );
        expect(t.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
