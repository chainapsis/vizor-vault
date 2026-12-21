import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:vector_math/vector_math.dart' as vm;

import 'padlock_look.dart';
import 'key_disintegration.dart';

/// Home's padlock, loaded and ready to draw: the scene with the lock in it,
/// the lock itself, and the look that finished it.
class LoadedPadlock {
  const LoadedPadlock({
    required this.scene,
    required this.model,
    required this.look,
    required this.keyDisintegration,
  });

  final Scene scene;
  final Node model;
  final PadlockLook look;
  final KeyDisintegration keyDisintegration;
}

// Scene.warmUp yields between pipeline slices. Check again at each actual
// draw, including a slice resumed after waiting for the raster thread.
final class _PreloadScene extends Scene {
  bool warming = false;
  bool skipped = false;

  @override
  void renderViews(
    List<RenderView> views,
    ui.Canvas canvas, {
    ui.Rect? region,
    double? pixelRatio,
  }) {
    if (warming && PadlockPreload._resume != null) {
      skipped = true;
      return;
    }
    super.renderViews(views, canvas, region: region, pixelRatio: pixelRatio);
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

  static Future<LoadedPadlock>? _waiting;

  /// A start asked for, not yet begun (see [start]'s `after`).
  static Timer? _soon;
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

  static Future<void> _whenIdle() async {
    while (_resume != null) {
      await _resume!.future;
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
  static void start({Duration after = Duration.zero}) {
    if (after > Duration.zero) {
      if (_waiting == null) _soon ??= Timer(after, start);
      return;
    }
    _soon?.cancel();
    _soon = null;
    final waiting = _waiting ??= _load();
    // Nobody may ever take it (the person goes elsewhere): a failure is
    // then nobody's to report. Whoever takes it still hears of it.
    waiting.ignore();
  }

  /// What [start] loaded, or a fresh load. Either way it is now the caller's.
  static Future<LoadedPadlock> take() {
    _soon?.cancel();
    _soon = null;
    final waiting = _waiting ?? _load();
    _waiting = null;
    return waiting;
  }

  /// Forgets what was started, without disposing of it: for tests.
  @visibleForTesting
  static void debugReset() {
    setCredentialChecking(false);
    _waiting = null;
    _soon?.cancel();
    _soon = null;
  }

  /// After the screen's own entrance has played: the PIN screen, the end of
  /// setup.
  static const Duration afterEntrance = Duration(milliseconds: 350);

  /// After the end of setup's picture has landed (the tick, then its spring).
  static const Duration afterConnected = Duration(milliseconds: 1300);

  static Future<LoadedPadlock> _load() async {
    if (_resume != null) await _whenIdle();
    final stand = debugLoad;
    if (stand != null) return stand();
    return _loadScene();
  }

  static Future<LoadedPadlock> _loadScene() async {
    await Scene.initializeStaticResources();
    final scene = _PreloadScene();
    try {
      final look = await PadlockLook.load();
      final lock = await loadScene(
        model,
        onReload: (node) => onReload?.call(node),
      );
      await _whenIdle();
      await scene.loadEnvironment(environment, showSkybox: false);
      look.applyToScene(scene);
      look.applyToModel(lock);
      scene.add(lock);
      final keyDisintegration = await KeyDisintegration.load(scene, lock);
      // Compile every pipeline now, so the first frame that shows the lock
      // (mid fade-in) doesn't stall. Any camera will do: the shaders are
      // the same from every side.
      Future<void> warmUp() async {
        do {
          await _whenIdle();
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
