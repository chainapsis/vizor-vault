import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:vizor_vault/features/home/motion/unlock_motion.dart';
import 'package:vizor_vault/features/home/widgets/key_disintegration.dart';
import 'package:vizor_vault/features/home/widgets/padlock_look.dart';
import 'package:vizor_vault/features/home/widgets/padlock_preload.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/home/native/home_presentation_client.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

class _Effects implements HomePresentationClient {
  var listens = 0;
  late final samples = StreamController<HomeRotation>.broadcast(
    onListen: () => listens++,
  );
  @override
  Future<bool> prepare() async => true;
  @override
  Stream<HomeRotation> get rotations => samples.stream;
  @override
  Future<void> playUnlock() async {}
  @override
  Future<void> stop() async {}
}

class _Lock extends Fake implements LoadedPadlock {
  int disposals = 0;
  @override
  void dispose() => disposals++;
}

final class _SceneProbe {
  int renderCount = 0;
  PerspectiveCamera? lastCamera;
}

class _HeadlessSceneView extends StatefulWidget {
  const _HeadlessSceneView({
    required this.probe,
    required this.autoTick,
    required this.onTick,
    required this.cameraBuilder,
  });

  final _SceneProbe probe;
  final bool autoTick;
  final SceneTickCallback onTick;
  final SceneCameraBuilder cameraBuilder;

  @override
  State<_HeadlessSceneView> createState() => _HeadlessSceneViewState();
}

class _PaintSignal extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _HeadlessSceneViewState extends State<_HeadlessSceneView>
    with SingleTickerProviderStateMixin {
  final _repaint = _PaintSignal();
  Duration _elapsed = Duration.zero;
  Ticker? _ticker;

  @override
  void initState() {
    super.initState();
    if (widget.autoTick) {
      _ticker = createTicker(_handleTick)..start();
    }
  }

  @override
  void didUpdateWidget(_HeadlessSceneView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.autoTick != oldWidget.autoTick) {
      _ticker?.dispose();
      _ticker = widget.autoTick ? (createTicker(_handleTick)..start()) : null;
    }
    _repaint.notify();
  }

  void _handleTick(Duration elapsed) {
    final dt = (elapsed - _elapsed).inMicroseconds / 1e6;
    _elapsed = elapsed;
    widget.onTick(elapsed, dt);
    _repaint.notify();
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: _HeadlessScenePainter(
      repaint: _repaint,
      onPaint: () {
        widget.probe.renderCount++;
        final camera = widget.cameraBuilder(_elapsed);
        if (camera is PerspectiveCamera) widget.probe.lastCamera = camera;
      },
    ),
  );
}

class _HeadlessScenePainter extends CustomPainter {
  const _HeadlessScenePainter({required super.repaint, required this.onPaint});
  final VoidCallback onPaint;

  @override
  void paint(ui.Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(covariant _HeadlessScenePainter oldDelegate) => false;
}

({LoadedPadlock padlock, _SceneProbe scene, Node key, Node shackle})
_buildRecordingPadlock() {
  final probe = _SceneProbe();
  final key = Node(name: 'KEY');
  final shackle = Node(name: 'SHACKLE');
  final model = Node(name: 'PADLOCK')..addAll([key, shackle]);
  final disintegration = KeyDisintegration.withResources(
    materials: const {},
    grainRoot: Node(name: 'key_grains'),
    grains: const [],
  );
  const look = PadlockLook(
    background: Color(0xFFF7F7F7),
    toneMapping: ToneMappingMode.pbrNeutral,
    exposure: 1,
    environmentIntensity: 1,
    environmentRotationDeg: 0,
    materials: {},
  );
  return (
    padlock: LoadedPadlock.headless(
      model: model,
      look: look,
      keyDisintegration: disintegration,
    ),
    scene: probe,
    key: key,
    shackle: shackle,
  );
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('preload waits for resume and abandons a retired wait', (
    tester,
  ) async {
    PadlockPreload.debugReset();
    final previous = PadlockPreload.debugLoad;
    addTearDown(() {
      PadlockPreload.debugLoad = previous;
      PadlockPreload.debugReset();
    });
    var loads = 0;
    final lock = _Lock();
    PadlockPreload.debugLoad = () async {
      loads++;
      return lock;
    };
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final cancel = PadlockPreload.start();
    await tester.pump();
    expect(loads, 0);
    cancel();
    final taken = PadlockPreload.take();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(loads, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(await taken, same(lock));
    expect(loads, 1);
  });

  testWidgets('discard serializes late loads and cannot retire a taken lock', (
    tester,
  ) async {
    PadlockPreload.debugReset();
    final previous = PadlockPreload.debugLoad;
    addTearDown(() {
      PadlockPreload.debugReset();
      PadlockPreload.debugLoad = previous;
    });
    final first = Completer<LoadedPadlock>();
    final abandoned = _Lock(), taken = _Lock();
    var loads = 0;
    PadlockPreload.debugLoad = () async => ++loads == 1 ? first.future : taken;
    final retire = PadlockPreload.start();
    await tester.pump();
    retire();
    final next = PadlockPreload.start();
    await tester.pump();
    expect(loads, 1);
    first.complete(abandoned);
    await tester.pump();
    expect(abandoned.disposals, 1);
    expect(loads, 2);
    retire();
    expect(await PadlockPreload.take(), same(taken));
    next();
    await tester.pump();
    expect(taken.disposals, 0);
    expect(abandoned.disposals, 1);
  });

  testWidgets('discard retires a delayed or paused start without loading', (
    tester,
  ) async {
    PadlockPreload.debugReset();
    final previous = PadlockPreload.debugLoad;
    addTearDown(() {
      PadlockPreload.debugReset();
      PadlockPreload.debugLoad = previous;
    });
    var loads = 0;
    final ready = _Lock();
    PadlockPreload.debugLoad = () async {
      loads++;
      return ready;
    };
    final cancelTimer = PadlockPreload.start(
      after: PadlockPreload.afterEntrance,
    );
    cancelTimer();
    await tester.pump(const Duration(seconds: 1));
    PadlockPreload.setCredentialChecking(true);
    final cancelCheck = PadlockPreload.start();
    await tester.pump();
    cancelCheck();
    PadlockPreload.setCredentialChecking(false);
    await tester.pump();
    expect(loads, 0);
    final retire = PadlockPreload.start();
    await tester.pump();
    expect(loads, 1);
    retire();
    await tester.pump();
    expect(ready.disposals, 1);
  });

  testWidgets('padlock preload waits for credential checks after entrance', (
    tester,
  ) async {
    PadlockPreload.debugReset();
    final previous = PadlockPreload.debugLoad;
    var loads = 0;
    PadlockPreload.debugLoad = () {
      loads++;
      return Completer<LoadedPadlock>().future;
    };
    addTearDown(() {
      PadlockPreload.debugReset();
      PadlockPreload.debugLoad = previous;
    });
    PadlockPreload.start(after: PadlockPreload.afterEntrance);
    await tester.pump(const Duration(milliseconds: 349));
    expect(loads, 0);
    PadlockPreload.setCredentialChecking(true);
    await tester.pump(const Duration(seconds: 1));
    expect(loads, 0);
    PadlockPreload.setCredentialChecking(false);
    await tester.pump();
    expect(loads, 1);
  });

  testWidgets(
    'concealed first Home waits before offering the network warning',
    (tester) async {
      // Exercise the late-load path without depending on host GPU/file I/O.
      PadlockPreload.debugReset();
      final previousLoader = PadlockPreload.debugLoad;
      final loading = Completer<LoadedPadlock>();
      PadlockPreload.debugLoad = () => loading.future;
      addTearDown(() {
        PadlockPreload.debugLoad = previousLoader;
        PadlockPreload.debugReset();
      });
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final effects = _Effects();
      addTearDown(effects.samples.close);
      final active = ValueNotifier(false);
      final warning = ValueNotifier(true);
      addTearDown(active.dispose);
      addTearDown(warning.dispose);
      var completed = 0;
      var offers = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: Listenable.merge([active, warning]),
            builder: (_, _) => HomeVisibility(
              active: active.value,
              child: HomeContent(
                firstRun: true,
                effects: effects,
                name: 'Vault 1',
                avatar: const SizedBox.square(dimension: 40),
                onArrivalComplete: () => completed++,
                onSettings: () {},
                onScan: () {},
                onConnect: () {},
                onAddress: () {},
                warning: warning.value ? () => offers++ : null,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 4));
      expect(completed, 0);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionWarning),
        findsNothing,
      );
      expect(offers, 0);
      active.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 710));
      // The headless renderer takes the bounded late-lock path. The action
      // slot is already laid out, but no warning action may arrive early.
      final slot = tester.getRect(find.byKey(const ValueKey('online')));
      expect(slot.height, 54);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionWarning),
        findsNothing,
      );
      expect(completed, 0);
      expect(offers, 0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(completed, 1);
      expect(offers, 0);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionWarning).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
      expect(offers, 1);
      expect(tester.getSize(find.byKey(const ValueKey('online'))), slot.size);
      warning.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      active.value = false;
      await tester.pump();
      active.value = true;
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
      expect(completed, 1);
      expect(effects.listens, greaterThanOrEqualTo(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Connect remains only the permanent Home shortcut', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final effects = _Effects();
    addTearDown(effects.samples.close);
    var connects = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(2),
          ),
          child: HomeContent(
            effects: effects,
            name: 'Public vault',
            avatar: const SizedBox.square(dimension: 40),
            onSettings: () {},
            onScan: () {},
            onConnect: () => connects++,
            onAddress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final connect = vaultControl(VaultSemanticIds.homeConnectWallet);
    expect(connect, findsOneWidget);
    await tester.ensureVisible(connect);
    await tester.pumpAndSettle();
    await tester.tap(connect);
    expect(connects, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Reduce Motion leaves no motion subscription or idle ticker', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final effects = _Effects();
    addTearDown(effects.samples.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(393, 852),
            disableAnimations: true,
          ),
          child: HomeContent(
            effects: effects,
            name: 'Vault 1',
            avatar: const SizedBox.square(dimension: 40),
            onSettings: () {},
            onScan: () {},
            onConnect: () {},
            onAddress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(effects.listens, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('late camera admission cannot reset a newer Home attempt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final effects = _Effects();
    addTearDown(effects.samples.close);
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final first = Completer<void>();
    final second = Completer<void>();
    var scans = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ValueListenableBuilder<bool>(
          valueListenable: active,
          builder: (_, shown, _) => HomeVisibility(
            active: shown,
            child: HomeContent(
              effects: effects,
              name: 'Vault 1',
              avatar: const SizedBox.square(dimension: 40),
              onSettings: () {},
              onConnect: () {},
              onAddress: () {},
              onScan: () {
                scans++;
                return scans == 1
                    ? first.future
                    : scans == 2
                    ? second.future
                    : Future<void>.value();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scan = vaultControl(VaultSemanticIds.actionScanRequest);
    await tester.tap(scan);
    await tester.pump();
    expect(scans, 1);
    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pumpAndSettle();
    await tester.tap(scan);
    await tester.pump();
    expect(scans, 2);
    first.complete();
    await tester.pumpAndSettle();
    await tester.tap(scan);
    await tester.pump();
    expect(
      scans,
      2,
      reason: 'An older completion must not reopen the current admission',
    );
    second.complete();
    await tester.pumpAndSettle();
    await tester.tap(scan);
    await tester.pumpAndSettle();
    expect(scans, 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    '3D SceneView sleeps at 0fps when idle or under MEMS noise and wakes on tilt, drag, scroll, unlock, and theme changes',
    (tester) async {
      PadlockPreload.debugReset();
      final previousLoader = PadlockPreload.debugLoad;
      final rig = _buildRecordingPadlock();
      PadlockPreload.debugLoad = () async => rig.padlock;
      HomeContent.debugSceneViewBuilder =
          ({required autoTick, required onTick, required cameraBuilder}) =>
              _HeadlessSceneView(
                probe: rig.scene,
                autoTick: autoTick,
                onTick: onTick,
                cameraBuilder: cameraBuilder,
              );
      addTearDown(() {
        HomeContent.debugSceneViewBuilder = null;
        PadlockPreload.debugLoad = previousLoader;
        PadlockPreload.debugReset();
      });
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final effects = _Effects();
      addTearDown(effects.samples.close);
      final mode = ValueNotifier<ThemeMode>(ThemeMode.light);
      addTearDown(mode.dispose);
      final scannerOpen = Completer<void>();
      var scans = 0;

      await tester.pumpWidget(
        ValueListenableBuilder<ThemeMode>(
          valueListenable: mode,
          builder: (_, themeMode, _) => MaterialApp(
            theme: buildAppTheme(Brightness.light),
            darkTheme: buildAppTheme(Brightness.dark),
            themeMode: themeMode,
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 568),
                textScaler: TextScaler.linear(1.6),
              ),
              child: HomeContent(
                animateEntrance: false,
                effects: effects,
                name: 'Vault 1',
                avatar: const SizedBox.square(dimension: 40),
                onSettings: () {},
                onConnect: () {},
                onAddress: () {},
                onScan: () {
                  scans++;
                  return scannerOpen.future;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(rig.scene.renderCount, greaterThan(0));
      expect(tester.binding.hasScheduledFrame, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.byType(_HeadlessSceneView), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(_HeadlessSceneView), findsOneWidget);
      // Stop acknowledgements settle before the gyro subscription reopens.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(effects.listens, 2);

      // 1. Idle Home schedules zero 3D renders across elapsed seconds and
      //    stationary MEMS gyroscope jitter.
      final idleBaseline = rig.scene.renderCount;
      await tester.pump(const Duration(seconds: 2));
      expect(rig.scene.renderCount, idleBaseline);

      var t = 1.0;
      for (var i = 0; i < 20; i++) {
        t += 0.02;
        effects.samples.add(
          HomeRotation(
            x: i.isEven ? 0.005 : -0.004,
            y: i.isEven ? -0.006 : 0.005,
            timestamp: t,
          ),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(rig.scene.renderCount, idleBaseline);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 2. Real phone tilt wakes SceneView, orbits camera, and settles back to
      //    0 scheduled frames once rotation stops.
      final restCameraX = rig.scene.lastCamera!.position.x;
      for (var i = 0; i < 8; i++) {
        t += 0.02;
        effects.samples.add(HomeRotation(x: 0, y: 0.8, timestamp: t));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(rig.scene.renderCount, greaterThan(idleBaseline + 2));
      expect(rig.scene.lastCamera!.position.x, greaterThan(restCameraX + 0.05));
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 3. Scrolling Home while autoTick is off repaints updated framing.
      final beforeScrollRenders = rig.scene.renderCount;
      final beforeScrollTargetY = rig.scene.lastCamera!.target.y;
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      expect(rig.scene.renderCount, greaterThan(beforeScrollRenders));
      expect(rig.scene.lastCamera!.target.y, isNot(beforeScrollTargetY));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 4. Theme change repaints without reviving idle continuous ticking.
      final beforeThemeRenders = rig.scene.renderCount;
      mode.value = ThemeMode.dark;
      await tester.pumpAndSettle();
      expect(rig.scene.renderCount, greaterThan(beforeThemeRenders));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 5. Tapping Scan presents the key, settles to 0fps while waiting for
      //    finger drag, repaints on partial vertical drag without freezing,
      //    and completes unlock + relock cleanly.
      final scan = vaultControl(VaultSemanticIds.actionScanRequest);
      await tester.ensureVisible(scan);
      await tester.pumpAndSettle();
      final hiddenKeyY = rig.key.position.y;
      await tester.tap(scan);
      await tester.pumpAndSettle();
      final presentedKeyY = rig.key.position.y;
      expect(presentedKeyY, greaterThan(hiddenKeyY));
      expect(tester.binding.hasScheduledFrame, isFalse);

      final beforeDragRenders = rig.scene.renderCount;
      final drag = await tester.startGesture(const Offset(160, 420));
      await drag.moveBy(const Offset(0, -45));
      await tester.pump();
      expect(rig.scene.renderCount, greaterThan(beforeDragRenders));
      expect(rig.key.position.y, greaterThan(presentedKeyY));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Complete insertion and unlock; shackle lifts and scanner opens.
      final restShackleY = rig.shackle.position.y;
      await drag.moveBy(const Offset(0, -260));
      await drag.up();
      await tester.pumpAndSettle();
      expect(rig.shackle.position.y, greaterThan(restShackleY));
      await tester.pump(UnlockMotion.scanDelay);
      expect(scans, 1);

      // Scanner dismiss triggers relock and settles back to 0fps idle.
      scannerOpen.complete();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(rig.shackle.position.y, closeTo(restShackleY, 1e-6));
      expect(tester.binding.hasScheduledFrame, isFalse);
      final afterRelockRenders = rig.scene.renderCount;
      await tester.pump(const Duration(seconds: 1));
      expect(rig.scene.renderCount, afterRelockRenders);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Reduce Motion repaints 3D key presentation and unlock without idle ticking',
    (tester) async {
      PadlockPreload.debugReset();
      final previousLoader = PadlockPreload.debugLoad;
      final rig = _buildRecordingPadlock();
      PadlockPreload.debugLoad = () async => rig.padlock;
      HomeContent.debugSceneViewBuilder =
          ({required autoTick, required onTick, required cameraBuilder}) =>
              _HeadlessSceneView(
                probe: rig.scene,
                autoTick: autoTick,
                onTick: onTick,
                cameraBuilder: cameraBuilder,
              );
      addTearDown(() {
        HomeContent.debugSceneViewBuilder = null;
        PadlockPreload.debugLoad = previousLoader;
        PadlockPreload.debugReset();
      });
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var scans = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(393, 852),
              disableAnimations: true,
            ),
            child: HomeContent(
              animateEntrance: false,
              effects: _Effects(),
              name: 'Vault 1',
              avatar: const SizedBox.square(dimension: 40),
              onSettings: () {},
              onConnect: () {},
              onAddress: () {},
              onScan: () {
                scans++;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final initialRenders = rig.scene.renderCount;
      expect(initialRenders, greaterThan(0));
      expect(tester.binding.hasScheduledFrame, isFalse);

      final hiddenKeyY = rig.key.position.y;
      await tester.tap(vaultControl(VaultSemanticIds.actionScanRequest));
      await tester.pumpAndSettle();
      expect(rig.key.position.y, greaterThan(hiddenKeyY));
      expect(rig.scene.renderCount, greaterThan(initialRenders));
      expect(tester.binding.hasScheduledFrame, isFalse);

      final beforeUnlockRenders = rig.scene.renderCount;
      await tester.drag(find.byType(HomeContent), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(scans, 1);
      expect(rig.scene.renderCount, greaterThan(beforeUnlockRenders));
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
