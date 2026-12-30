import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:vector_math/vector_math.dart' as vm;

import 'padlock_look.dart';
import 'key_disintegration.dart';

/// Home's padlock, loaded and ready to draw: the scene with the lock in it,
/// the lock itself, and the look that finished it.
class LoadedPadlock {
  const LoadedPadlock({
    required Scene scene,
    required this.model,
    required this.look,
    required this.keyDisintegration,
  }) : sceneOrNull = scene;

  @visibleForTesting
  const LoadedPadlock.headless({
    required this.model,
    required this.look,
    required this.keyDisintegration,
  }) : sceneOrNull = null;

  final Scene? sceneOrNull;
  Scene get scene => sceneOrNull!;
  final Node model;
  final PadlockLook look;
  final KeyDisintegration keyDisintegration;

  void dispose() => sceneOrNull?.dispose();
}

// Scene.warmUp yields between pipeline slices. Check again at each actual
// draw, including a slice resumed after waiting for the raster thread.
final class _PreloadScene extends Scene {
  _PreloadScene(this.load);
  final _PadlockLoad load;
  bool warming = false;
  bool skipped = false;

  @override
  void renderViews(
    List<RenderView> views,
    ui.Canvas canvas, {
    ui.Rect? region,
    double? pixelRatio,
  }) {
    if (!load.resumed ||
        (warming && (load.cancelled || PadlockPreload._resume != null))) {
      skipped = true;
      return;
    }
    super.renderViews(views, canvas, region: region, pixelRatio: pixelRatio);
  }
}

// A cancelled load may still be inside an async GPU call. Stop at the next
// slice and let the scene owner dispose it before another load starts.
final class _PadlockLoad with WidgetsBindingObserver {
  Timer? timer;
  Future<LoadedPadlock>? loading;
  final _cancel = Completer<void>();
  bool get cancelled => _cancel.isCompleted;

  bool get resumed =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Completer<void>? _foreground;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground?.complete();
      _foreground = null;
    }
  }

  Future<void> whenIdle() async {
    while (!cancelled) {
      if (!resumed) {
        final ready = _foreground = Completer<void>();
        WidgetsBinding.instance.addObserver(this);
        try {
          await Future.any([ready.future, _cancel.future]);
        } finally {
          WidgetsBinding.instance.removeObserver(this);
          _foreground = null;
        }
      } else if (PadlockPreload._resume case final pause?) {
        await Future.any([pause.future, _cancel.future]);
      } else {
        return;
      }
    }
    throw StateError('Padlock preload retired');
  }

  Future<LoadedPadlock> begin() {
    timer?.cancel();
    timer = null;
    return loading ??= PadlockPreload._load(this);
  }

  void discard() {
    if (!identical(PadlockPreload._waiting, this)) return;
    PadlockPreload._waiting = null;
    timer?.cancel();
    _cancel.complete();
    final pending = loading;
    if (pending != null) {
      PadlockPreload._draining = pending.then<void>(
        (lock) => lock.dispose(),
        onError: (Object _) {}, // A failed load already disposed its scene.
      );
    }
  }
}

/// Loads home's padlock before home is on screen, so home can show it at
/// once instead of waiting for it.
///
/// Loading the lock (its model, the studio light, the shaders) takes a few
/// hundred milliseconds, more on a slow phone. The screens a person is on
/// right before home start it ([start]): the PIN that unlocks the vault, and
/// the end of setup. Home then [take]s what was loaded, or loads it itself
/// if nothing was started.
///
/// One lock is kept at a time. Home owns what it takes, and disposes of it.
abstract final class PadlockPreload {
  static const String model = 'assets/home3d/padlock.glb';
  static const String environment =
      'assets/home3d/environments/product_studio.hdr';

  static _PadlockLoad? _waiting;
  static Future<void>? _draining;
  static Completer<void>? _resume;

  static void setCredentialChecking(bool checking) {
    if (checking) {
      _resume ??= Completer<void>();
    } else {
      final resume = _resume;
      _resume = null;
      resume?.complete();
    }
  }

  /// Told when the model file changes in a debug session, so the home on
  /// screen can bind the new parts.
  static void Function(Node model)? onReload;

  /// Stands in for loading in tests, where there is no GPU to load onto.
  @visibleForTesting
  static Future<LoadedPadlock> Function()? debugLoad;

  /// Starts loading the lock, unless it is already loading or loaded.
  ///
  /// Loading holds up drawing for a moment (measured on a phone: 26 to 42 ms
  /// once, as the light around the lock is prepared), so a screen passes
  /// [after]: long enough for its own entrance to have played, so the moment
  /// lands on a screen at rest. Taken sooner, it starts then.
  ///
  /// The returned callback retires only this unclaimed preload. Once Home
  /// takes it, a late cancellation cannot dispose Home or a successor.
  static VoidCallback start({Duration after = Duration.zero}) {
    final load = _waiting ??= _PadlockLoad();
    void begin() {
      load.begin().ignore();
    }

    if (after <= Duration.zero) {
      begin();
    } else if (load.loading == null) {
      load.timer ??= Timer(after, begin);
    }
    return load.discard;
  }

  /// What [start] loaded, or a fresh load. Either way it is now the caller's.
  static Future<LoadedPadlock> take() {
    final load = _waiting ?? _PadlockLoad();
    _waiting = null;
    return load.begin();
  }

  @visibleForTesting
  static void debugReset() {
    _waiting?.discard();
    _draining = null;
    setCredentialChecking(false);
  }

  /// After the screen's own entrance has played: the PIN screen, the end of
  /// setup.
  static const Duration afterEntrance = Duration(milliseconds: 350);

  /// After the end of setup's picture has landed (the tick, then its spring).
  static const Duration afterConnected = Duration(milliseconds: 1300);

  static Future<LoadedPadlock> _load(_PadlockLoad load) async {
    if (_draining case final draining?) {
      await draining;
      if (identical(_draining, draining)) _draining = null;
    }
    await load.whenIdle();
    final stand = debugLoad;
    if (stand != null) return stand();
    return _loadScene(load);
  }

  static Future<LoadedPadlock> _loadScene(_PadlockLoad load) async {
    await Scene.initializeStaticResources();
    await load.whenIdle();
    final scene = _PreloadScene(load);
    try {
      final look = await PadlockLook.load();
      await load.whenIdle();
      final lock = await loadScene(
        model,
        onReload: (node) => onReload?.call(node),
      );
      await load.whenIdle();
      await scene.loadEnvironment(environment, showSkybox: false);
      await load.whenIdle();
      look.applyToScene(scene);
      look.applyToModel(lock);
      scene.add(lock);
      final keyDisintegration = await KeyDisintegration.load(scene, lock);
      // Compile every pipeline now, so the first frame that shows the lock
      // (mid fade-in) doesn't stall. Any camera will do: the shaders are
      // the same from every side.
      Future<void> warmUp() async {
        do {
          await load.whenIdle();
          scene.skipped = false;
          scene.warming = true;
          try {
            await scene.warmUp(
              [
                RenderView(
                  camera: PerspectiveCamera(
                    position: vm.Vector3(0, 1, -12),
                    target: vm.Vector3(0, 1, 0),
                  ),
                ),
              ],
              // Every part of the lock, whatever this camera sees of it, and
              // both shader tiers: measured on a phone, the first frames that
              // showed it still built pipelines (40 ms each) without these.
              includeOffscreen: true,
              allShadingTiers: true,
              // In slices, so the screen it loads behind (the PIN, the end of
              // setup) keeps its frames while it compiles.
              sliceBudget: const Duration(milliseconds: 6),
            );
          } finally {
            scene.warming = false;
          }
        } while (scene.skipped);
      }

      // The cutout and grain pipelines must also be ready before their first
      // visible use. Restore the ordinary materials after the discarded draw.
      await keyDisintegration.warmUp(warmUp);
      return LoadedPadlock(
        scene: scene,
        model: lock,
        look: look,
        keyDisintegration: keyDisintegration,
      );
    } catch (_) {
      scene.dispose();
      rethrow;
    }
  }
}
