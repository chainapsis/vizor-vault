import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/vault_circular_button.dart';

import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:vector_math/vector_math.dart' as vm;

import '../../../core/design/widgets/vault_identity.dart';
import '../../wallet/widgets/testnet_badge.dart';
import '../../../core/design/haptics.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart'
    show VaultMotion, VaultSizing;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/ascii_field.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_toast.dart';
import '../native/home_presentation_client.dart';
import '../motion/home_motion.dart';
import '../motion/tilt_parallax.dart';
import '../motion/unlock_motion.dart';
import '../widgets/key_lane.dart';
import '../widgets/home_column.dart';
import '../widgets/home_shortcut_cards.dart';
import '../widgets/key_disintegration.dart';
import '../widgets/lock_framing.dart';
import '../widgets/lock_slot_geometry.dart';
import '../widgets/lock_skeleton.dart';
import '../widgets/padlock_look.dart';
import '../widgets/padlock_preload.dart';

part 'home_arrival.dart';
part 'home_layout.dart';
part 'home_padlock.dart';

/// Freezes cosmetic work while Home is an obscured scanner backdrop or blocked.
class HomeVisibility extends InheritedWidget {
  const HomeVisibility({super.key, required this.active, required super.child});
  final bool active;
  static bool activeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeVisibility>()?.active ??
      true;
  @override
  bool updateShouldNotify(HomeVisibility oldWidget) =>
      oldWidget.active != active;
}

enum _Stage { home, locked, unlocking, unlocked }

/// Vault home, from the padlock prototype: one screen, one 3D padlock, from
/// home to open.
///
/// * home: the wallet and settings, the lock, Scan request, and two
///   shortcuts. While the phone is online the network sheet rises by itself
///   and a slim strip sits under the wallet;
///   until the person turns the radios off (or chooses to carry on until
///   Vault locks), Scan request and the shortcuts wait.
/// * locked: after Scan request the home UI clears and the key rises in
///   below the lock; drag it up to unlock.
/// * unlocking/unlocked: the key turns, the shackle pops, then the scanner
///   fades up. Coming back from it resets to home.
///
/// The lock never leaves the screen or reloads between these states.
class HomeContent extends StatefulWidget {
  const HomeContent({
    super.key,
    required this.name,
    required this.avatar,
    required this.onSettings,
    required this.onScan,
    required this.onConnect,
    required this.onAddress,
    this.animateEntrance = true,
    this.preview = false,
    this.onHomeBack,
    this.firstRun = false,
    this.onArrivalComplete,
    this.effects,
    this.isTestnet = false,
    this.scrollStorageKey,
    this.warning,
    this.admittedWithRisk = false,
    this.scanBusy = false,
  });

  final bool preview;
  final String name;
  final Widget avatar;
  final VoidCallback? onHomeBack;
  final VoidCallback? onSettings;
  final FutureOr<void> Function()? onScan;
  final VoidCallback? onConnect;
  final VoidCallback? onAddress;
  final bool animateEntrance;
  final PageStorageKey<Object>? scrollStorageKey;
  final VoidCallback? warning;
  final bool admittedWithRisk;
  final bool scanBusy;

  final bool firstRun, isTestnet;
  final VoidCallback? onArrivalComplete;
  final HomePresentationClient? effects;

  /// Stands in for [SceneView] in headless host tests without Flutter GPU.
  @visibleForTesting
  static Widget Function({
    required bool autoTick,
    required SceneTickCallback onTick,
    required SceneCameraBuilder cameraBuilder,
  })?
  debugSceneViewBuilder;

  static const hintText = 'Slide up\nto unlock Vizor Vault';
  static const _hintVisualText = 'Slide up\nto unlock Vizor\u00A0Vault';
  @override
  State<HomeContent> createState() => _HomeContentState();
}

class _HomeContentState extends State<HomeContent>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// Home layout entrance.
  static const Duration _entranceTotal = Duration(milliseconds: 600);

  // ---- The first home after setup ------------------------------------------
  //
  // The person's first look at their vault, seen once ([HomeIntroMotion]).
  // The lock comes first, alone on the page: it turns in to face them,
  // swelling as it turns, hangs a beat, and drops into its place with a
  // thud. A ring runs out from where it landed and home appears behind it.

  /// The longest the first home waits, on a bare page, for the lock. If it
  /// is not there by then, home arrives as it does every other time and the
  /// lock comes when it can. Setup loads the lock ahead, so it is nearly
  /// always there.
  static const Duration _introWaitMax = Duration(milliseconds: 700);

  // ---- Loading ---------------------------------------------------------------

  /// How long the lock may take before its outline stands in for it. Under
  /// this, the page simply waits: a skeleton that flashes is worse than none.
  static const Duration _skeletonDelay = Duration(milliseconds: 150);

  /// Once shown, the outline stays at least this long, so it never flickers.
  static const Duration _skeletonLeast = Duration(milliseconds: 400);

  /// Key rising in / dropping away. Exits are quicker than entrances.
  static const Duration _presentIn = Duration(milliseconds: 560);
  static const Duration _presentOut = Duration(milliseconds: 320);

  /// On-screen height of the closed lock (body bottom to shackle top).
  static const double _lockSlotHeight = 286;

  static final SpringDescription _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 420,
    ratio: 1,
  );

  /// Made in [_load], where a phone (or a test) without Flutter GPU fails
  /// gracefully into "the lock could not be drawn" instead of throwing.
  Scene? _scene;
  late final HomePresentationClient _effects =
      widget.effects ?? PlatformHomePresentationClient.instance;
  bool _soundAvailable = false;
  bool _effectsPrepared = false;
  bool _preparingEffects = false;
  Future<void> _effectsStopTask = Future.value();
  int _effectsEpoch = 0;
  bool _effectsStopping = false;
  // Keep the scene mounted under Settings while its ticker sleeps. Remove
  // it entirely when the app loses the foreground.
  bool get _shown =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool _active = false;
  bool _arrivalFinished = false;
  bool _scanOpening = false;
  bool _relocking = false;
  int _scanEpoch = 0;
  Timer? _scanTimer;

  /// Gyroscope-driven camera orbit (a few degrees at most).
  final TiltParallax _tilt = TiltParallax();
  StreamSubscription<HomeRotation>? _gyroscope;

  /// Whether the tilt is read at all (not after the sensor failed).
  bool _tiltWanted = false;
  bool _tiltTicking = false;
  bool _gyroSamplesSinceTick = false;
  double _idleTiltSeconds = 0;
  double? _lastGyroSample;
  Duration? _lastFrame;
  bool _reduceMotion = false;

  Node? _key;
  KeyDisintegration? _keyDisintegration;
  Node? _shackle;
  vm.Vector3 _keyRestPosition = vm.Vector3.zero();
  vm.Quaternion _keyRestRotation = vm.Quaternion.identity();
  vm.Vector3 _shackleRestPosition = vm.Vector3.zero();

  /// The home layout cascading in.
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: _entranceTotal,
  );
  bool _entranceStarted = false;

  /// Whether this first Home is playing its arrival.
  bool _intro = false;
  Timer? _introTimer;

  /// The first home's timeline ([HomeIntroMotion]), from the lock appearing.
  late final AnimationController _arrival = AnimationController(
    vsync: this,
    duration: HomeIntroMotion.total,
  )..addListener(_onArrivalTick);
  Duration get _arrivalTime => HomeIntroMotion.total * _arrival.value;
  bool _landed = false;

  /// Keeps home's layout (and everything in it) when the ring that reveals
  /// it is taken away.
  final GlobalKey _layoutKey = GlobalKey();

  late final AnimationController _lockFade = AnimationController(vsync: this);
  late final Animation<double> _lockOpacity = _lockFade.drive(
    CurveTween(curve: VaultMotion.easeOut),
  );

  /// 0 = home, 1 = key presented and ready to drag.
  late final AnimationController _present = AnimationController(vsync: this)
    ..addListener(_applyPose);

  late final AnimationController _keyExit = AnimationController(vsync: this)
    ..addListener(_applyPose);

  late final CurvedAnimation _keyArrive = CurvedAnimation(
    parent: _present,
    curve: const Interval(0.45, 1, curve: VaultMotion.easeOut),
  );

  /// 0..1, how far the key is in. Unbounded so the spring can run freely;
  /// the pose clamps it.
  late final AnimationController _insert = AnimationController.unbounded(
    vsync: this,
  )..addListener(_applyPose);

  /// 0..1, the key turn and shackle pop, played once the key is seated.
  late final AnimationController _unlock = AnimationController(
    vsync: this,
    duration: UnlockMotion.unlockDuration,
  )..addListener(_onUnlockTick);

  late final _SceneRepaintSignal _poseRepaint = _SceneRepaintSignal();
  late final Listenable _sceneRepaint = Listenable.merge([
    _homeScroll,
    _arrival,
    _present,
    _keyExit,
    _insert,
    _unlock,
    _poseRepaint,
  ]);

  bool get _shouldTickScene =>
      _active &&
      !_reduceMotion &&
      (_tiltTicking || (_intro && !_arrival.isCompleted));

  void _setTiltTicking(bool active) {
    if (_tiltTicking == active) return;
    _tiltTicking = active;
    _lastFrame = null;
    if (!active) {
      _gyroSamplesSinceTick = false;
      _idleTiltSeconds = 0;
    }
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      SchedulerBinding.instance.ensureVisualUpdate();
    } else {
      setState(() {});
    }
  }

  _Stage _stage = _Stage.home;

  /// The lock is loaded.
  bool _loaded = false;

  /// The lock is on screen (it fades in from here).
  bool _ready = false;

  /// The lock's outline is standing in for it, and whether it is showing
  /// (it fades out before the lock fades in: never both at once).
  bool _skeletonDue = false;
  bool _skeletonShown = false;
  final Stopwatch _skeletonFor = Stopwatch();
  Timer? _skeletonTimer;
  Timer? _arriveTimer;

  /// Lighting levels and materials from the look file.
  PadlockLook? _look;
  Object? _loadError;
  bool _soundFired = false;
  bool _shackleHapticFired = false;

  /// The empty slot in the home layout the lock is framed into.
  final GlobalKey _lockSlot = GlobalKey();
  final GlobalKey _viewportKey = GlobalKey();
  final ScrollController _homeScroll = ScrollController();
  Size _viewport = Size.zero;
  Rect? _slotRect;
  Rect? _keySlot;

  double _dragStartValue = 0;
  double _dragUpward = 0;

  @override
  void initState() {
    super.initState();
    _intro = widget.firstRun;
    _homeScroll.addListener(_applyPose);
    WidgetsBinding.instance.addObserver(this);
    _entrance.addStatusListener(_onEntranceStatus);
    _arrival.addStatusListener(_onArrivalStatus);
    if (_intro) {
      _entrance.duration = HomeIntroMotion.total;
    }
    if (widget.preview) {
      _entrance.value = 1;
      return;
    }
    _load();
    if (_intro) {
      // The first home waits for its lock: it is what arrives first.
      _introTimer = Timer(_introWaitMax, _lockLate);
    } else {
      _beginEntrance();
    }
  }

  /// The first home's lock did not come in time: home arrives as it does
  /// every other time, and the lock comes when it can.
  void _lockLate() {
    if (!mounted || !_active || _entranceStarted) return;
    _intro = false;
    _entrance.duration = _entranceTotal;
    setState(_beginEntrance);
  }

  /// Starts the layout arriving. While the lock is still loading, its
  /// outline is put up in its place if the wait drags on.
  void _beginEntrance() {
    if (_entranceStarted || !mounted) return;
    _entranceStarted = true;
    _introTimer?.cancel();
    if (_active) _entrance.forward();
    if (!_loaded && _loadError == null) {
      _skeletonTimer = Timer(_skeletonDelay, _showSkeleton);
    }
  }

  void _showSkeleton() {
    if (!mounted || _loaded || _loadError != null) return;
    _skeletonFor.start();
    setState(() {
      _skeletonDue = true;
      _skeletonShown = true;
    });
  }

  /// The lock is loaded: put it on screen, after its outline has gone if
  /// one was up. On the first home it comes in its turn in the arrival.
  void _onLoaded() {
    _loaded = true;
    _skeletonTimer?.cancel();
    if (!_entranceStarted) {
      // The first home, with its lock in time. With Reduce Motion it
      // arrives as every other home does: there is no turn or drop to see.
      if (VaultMotion.reduced(context)) {
        _intro = false;
        _entrance.duration = _entranceTotal;
      }
      _beginEntrance();
      _showLock();
      return;
    }
    if (!_skeletonDue) {
      _showLock();
      return;
    }
    // Leave the outline up for its least time, fade it out, then the lock.
    final left = _skeletonLeast - _skeletonFor.elapsed;
    _arriveTimer = Timer(left.isNegative ? Duration.zero : left, () {
      if (!mounted) return;
      setState(() => _skeletonShown = false);
      _arriveTimer = Timer(VaultMotion.quick, _showLock);
    });
  }

  void _showLock() {
    if (!mounted) return;
    setState(() {
      _skeletonDue = false;
      _ready = true;
    });
    _lockFade.duration = _reduceMotion
        ? VaultMotion.quick
        : _intro
        ? HomeIntroMotion.fade
        : HomeMotion.page;
    _lockFade.value = 0;
    if (_active) {
      _lockFade.forward();
      if (_intro) _arrival.forward(from: 0);
    }
  }

  /// The lock lands: felt, once.
  void _onArrivalTick() {
    if (!_active ||
        _reduceMotion ||
        _landed ||
        _arrivalTime < HomeIntroMotion.land) {
      return;
    }
    _landed = true;
    Haptics.thud();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility();
  }

  @override
  void didUpdateWidget(covariant HomeContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onScan == null && _stage == _Stage.locked) _resetToHome();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(_syncVisibility);
  }

  void _syncVisibility() {
    final visible =
        !widget.preview &&
        mounted &&
        HomeVisibility.activeOf(context) &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        TickerMode.valuesOf(context).enabled &&
        _shown;
    final reduced = VaultMotion.reduced(context);
    final wasShown = _active;
    _active = visible;
    _reduceMotion = reduced;
    if (!visible) {
      _introTimer?.cancel();
      _entrance.stop();
      _arrival.stop();
      _lockFade.stop();
      _scanTimer?.cancel();
      _tiltTicking = false;
      _gyroSamplesSinceTick = false;
      _idleTiltSeconds = 0;
      _lastFrame = null;
      _stopEffects();
      if (!_scanOpening && (_stage != _Stage.home || _relocking)) {
        _resetToHome();
      }
      return;
    }
    if (!wasShown && _scanOpening) {
      _scanOpening = false;
      _returnToHome();
    }
    if (reduced && _relocking) _resetToHome();
    if (!_effectsPrepared && !_preparingEffects) unawaited(_prepareEffects());
    if (_ready && !_lockFade.isCompleted) _lockFade.forward();
    if (reduced) {
      _gyroscope?.cancel();
      _gyroscope = null;
      _lastGyroSample = null;
      _tiltTicking = false;
      _gyroSamplesSinceTick = false;
      _idleTiltSeconds = 0;
      _lastFrame = null;
      _tilt.reset();
      if (_entranceStarted) {
        _intro = false;
        _entrance.value = 1;
        _arrival.value = 1;
        _completeArrivalAfterPaint();
      }
    } else {
      _listenToTilt();
      if (_entranceStarted && !_entrance.isCompleted) _entrance.forward();
      if (_intro && _ready && !_arrival.isCompleted) _arrival.forward();
    }
    if (!_entranceStarted && _intro) {
      _introTimer?.cancel();
      _introTimer = Timer(_introWaitMax, _lockLate);
    }
  }

  void _onEntranceStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_intro) {
      _completeArrivalAfterPaint();
    }
  }

  void _onArrivalStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _lastFrame = null;
      if (mounted) setState(() {});
      _completeArrivalAfterPaint();
    }
  }

  void _completeArrivalAfterPaint() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_active ||
          _arrivalFinished ||
          (!_entrance.isCompleted && !_reduceMotion)) {
        return;
      }
      if (_intro && !_arrival.isCompleted) return;
      setState(() => _arrivalFinished = true);
      if (widget.firstRun) widget.onArrivalComplete?.call();
    });
  }

  @override
  void dispose() {
    _introTimer?.cancel();
    _skeletonTimer?.cancel();
    _arriveTimer?.cancel();
    _scanTimer?.cancel();
    if (PadlockPreload.onReload == _bindParts) PadlockPreload.onReload = null;
    _stopEffects();
    _entrance.dispose();
    _arrival.dispose();
    _lockFade.dispose();
    _keyArrive.dispose();
    _present.dispose();
    _keyExit.dispose();
    _insert.dispose();
    _unlock.dispose();
    _poseRepaint.dispose();
    _homeScroll.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _scene?.dispose();
    super.dispose();
  }

  // ---- Loading ---------------------------------------------------------------

  /// Takes the lock the screen before started loading ([PadlockPreload]),
  /// or loads it now.
  Future<void> _load() async {
    PadlockPreload.onReload = _bindParts;
    try {
      final padlock = await PadlockPreload.take();
      if (!mounted) {
        padlock.dispose();
        return;
      }
      _scene = padlock.sceneOrNull;
      _keyDisintegration = padlock.keyDisintegration;
      setState(() => _look = padlock.look);
      _bindParts(padlock.model);
      _onLoaded();
    } catch (error) {
      debugPrint('Home padlock could not be drawn: $error');
      _skeletonTimer?.cancel();
      if (mounted) {
        setState(() {
          _loadError = error;
          _skeletonDue = false;
        });
      }
    }
  }

  /// Loads the unlock sound up front so it starts without a delay. Ambient
  /// on iOS: it respects the silent switch and doesn't stop the user's music.
  Future<void> _prepareEffects() async {
    if (!_active || _preparingEffects || _effectsPrepared) return;
    _preparingEffects = true;
    try {
      final gyro = await _effects.prepare();
      if (!mounted) return;
      _tiltWanted = gyro;
      _soundAvailable = true;
      _effectsPrepared = true;
      _syncVisibility();
    } catch (_) {
      _tiltWanted = false;
      _soundAvailable = false;
    } finally {
      _preparingEffects = false;
    }
  }

  void _listenToTilt() {
    if (_gyroscope != null ||
        _effectsStopping ||
        !_active ||
        _reduceMotion ||
        !_tiltWanted) {
      return;
    }
    _gyroscope = _effects.rotations.listen(
      (event) {
        if (event.isReset) {
          _lastGyroSample = null;
          _tilt.reset();
          _setTiltTicking(false);
          return;
        }
        final last = _lastGyroSample;
        _lastGyroSample = event.timestamp;
        _tilt.addRotationRate(
          x: event.x,
          y: event.y,
          dt: last == null ? 0 : event.timestamp - last,
        );
        if (!_tilt.isAtRest) {
          _gyroSamplesSinceTick = true;
          _idleTiltSeconds = 0;
          _setTiltTicking(true);
        }
      },
      onError: (Object _) {
        _tiltWanted = false;
        _gyroscope = null;
        _lastGyroSample = null;
        _tilt.reset();
        _setTiltTicking(false);
      },
      cancelOnError: true,
    );
  }

  void _stopEffects() {
    final epoch = ++_effectsEpoch;
    final subscription = _gyroscope;
    _gyroscope = null;
    _lastGyroSample = null;
    _tiltTicking = false;
    _gyroSamplesSinceTick = false;
    _idleTiltSeconds = 0;
    _lastFrame = null;
    _effectsStopping = true;
    // Serialize stop acknowledgements before a new stream, including rapid
    // conceal/resume and scanner admission that returns without opening.
    _effectsStopTask = _effectsStopTask
        .then((_) async {
          await subscription?.cancel();
          try {
            await _effects.stop();
          } catch (_) {
            // Optional presentation hardware cannot block the existing actions.
          }
        })
        .whenComplete(() {
          if (epoch != _effectsEpoch) return;
          _effectsStopping = false;
          if (mounted && _active) _listenToTilt();
        });
  }

  (Size, TextScaler, _Stage, EdgeInsets)? _slotLayout;

  void _measureSlot() {
    if (!mounted) return;
    final slot = _renderedSlot();
    if (slot == null) return;
    final keySlot = _keySlotFor(slot);
    if (slot == _slotRect && keySlot == _keySlot) return;
    setState(() {
      _slotRect = slot;
      _keySlot = keySlot;
    });
    _applyPose();
  }

  // ---- Stage 0: home ⇄ key presented ----------------------------------------

  void _presentKey() {
    if (_stage != _Stage.home ||
        widget.onScan == null ||
        !_active ||
        (_intro && _arrivalTime < HomeIntroMotion.land)) {
      return;
    }
    if (_loadError != null) {
      _openScanner();
      return;
    }
    // Fit the key to the current scrolled slot before its first moving frame.
    if (_relocking) {
      _relocking = false;
      _scanEpoch++;
      _insert.stop();
    }
    UnlockMotion.restoreKey(insert: _insert, keyExit: _keyExit);
    _measureSlot();
    unawaited(Haptics.knock());
    setState(() {
      _stage = _Stage.locked;
    });
    // The key rises like a sheet: quick start, long soft settle.
    if (_reduceMotion) {
      _present.value = 1;
    } else {
      _present.animateTo(1, duration: _presentIn, curve: HomeMotion.drawer);
    }
  }

  void _dismissKey() {
    if (_stage != _Stage.locked) return;
    _insert.stop();
    _insert.value = 0;
    setState(() => _stage = _Stage.home);
    if (_reduceMotion) {
      _present.value = 0;
    } else {
      _present.animateBack(
        0,
        duration: _presentOut,
        curve: VaultMotion.easeOut,
      );
    }
  }

  // ---- Stage 1: drag the key in ---------------------------------------------

  void _onDragStart(DragStartDetails details) {
    if (_relocking) _presentKey();
    if (_stage != _Stage.locked) return;
    _insert.stop();
    _dragStartValue = _insert.value.clamp(0.0, 1.0);
    _dragUpward = 0;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_stage != _Stage.locked) return;
    _dragUpward -= details.delta.dy;
    final value = (_dragStartValue + _dragUpward / _insertTravel).clamp(
      0.0,
      1.0,
    );
    _insert.value = value;
    if (value >= 1) _startUnlock();
  }

  void _onDragEnd(DragEndDetails details) {
    if (_stage != _Stage.locked) return;
    final upwardVelocity = -details.velocity.pixelsPerSecond.dy;
    final complete = UnlockMotion.shouldCompleteInsertion(
      progress: _insert.value,
      upwardVelocity: upwardVelocity,
    );
    _settleInsert(
      to: complete ? 1 : 0,
      velocity: upwardVelocity / _insertTravel,
    );
  }

  /// The system took the gesture away (a call, a system swipe): drop the key
  /// back rather than leaving it stuck part way in.
  void _onDragCancel() {
    if (_stage == _Stage.locked) _settleInsert(to: 0);
  }

  void _settleInsert({required double to, double velocity = 0}) {
    if (_reduceMotion) {
      _insert.value = to;
      if (to == 1) _startUnlock();
      return;
    }
    final simulation = SpringSimulation(_spring, _insert.value, to, velocity);
    _insert.animateWith(simulation).then((_) {
      if (!mounted || !_active || _stage != _Stage.locked) return;
      _insert.value = to;
      if (to == 1) _startUnlock();
    });
  }

  // ---- Stage 2: turn and pop ------------------------------------------------

  void _startUnlock() {
    if (_stage != _Stage.locked || !_active || widget.onScan == null) return;
    _insert.stop();
    _insert.value = 1;
    // The key seating: a full-power knock.
    unawaited(Haptics.knock());
    setState(() => _stage = _Stage.unlocking);
    if (_reduceMotion) {
      _unlock.value = 1;
      setState(() => _stage = _Stage.unlocked);
      _openScanner();
      return;
    }
    _soundFired = false;
    _shackleHapticFired = false;
    _unlock.forward().then((_) {
      if (!mounted || !_active || _stage != _Stage.unlocking) return;
      setState(() => _stage = _Stage.unlocked);
      _scanTimer = Timer(UnlockMotion.scanDelay, _openScanner);
    });
  }

  void _onUnlockTick() {
    final t = _unlock.value;
    if (_stage == _Stage.unlocking &&
        !_soundFired &&
        t >= UnlockMotion.soundCuePoint) {
      _soundFired = true;
      if (_active && _soundAvailable) {
        unawaited(
          _effects.playUnlock().catchError((Object _) {
            _soundAvailable = false;
          }),
        );
      }
    }
    if (_stage == _Stage.unlocking &&
        !_shackleHapticFired &&
        t >= UnlockMotion.shackleReleasePoint) {
      _shackleHapticFired = true;
      // Full-power clunk + rumble + landing hit, on the shackle popping.
      unawaited(Haptics.unlock());
    }
    _applyPose();
  }

  // ---- Stage 3: into the scanner, and back home ------------------------------

  /// Fades the scanner up over the open lock. When it's dismissed, home is
  /// already back underneath, so its fade-out reveals home.
  Future<void> _openScanner() async {
    if (!mounted || !_active || widget.onScan == null || _scanOpening) return;
    _scanOpening = true;
    final epoch = ++_scanEpoch;
    try {
      await widget.onScan!.call();
    } finally {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && _active && epoch == _scanEpoch) {
        _scanOpening = false;
        _returnToHome();
      }
    }
  }

  void _resetToHome() {
    _relocking = false;
    _scanEpoch++;
    _scanTimer?.cancel();
    UnlockMotion.retire(
      unlock: _unlock,
      insert: _insert,
      present: _present,
      keyExit: _keyExit,
    );
    _soundFired = false;
    _shackleHapticFired = false;
    _stopEffects();
    setState(() => _stage = _Stage.home);
  }

  void _returnToHome() {
    if (!_active || _reduceMotion) {
      _resetToHome();
      return;
    }
    final epoch = ++_scanEpoch;
    _scanTimer?.cancel();
    _unlock.stop();
    _insert.stop();
    _present.stop();
    _keyExit.stop();
    _stopEffects();
    _relocking = true;
    setState(() => _stage = _Stage.home);
    unawaited(
      UnlockMotion.relock(
        unlock: _unlock,
        insert: _insert,
        present: _present,
        keyExit: _keyExit,
        duration: _presentOut,
        isCurrent: () =>
            mounted && _active && _relocking && epoch == _scanEpoch,
      ).then((_) {
        if (mounted && epoch == _scanEpoch) _relocking = false;
      }),
    );
  }

  void _onAccessibilityUnlock() {
    if (_stage == _Stage.locked) _settleInsert(to: 1);
  }

  // ---- Build -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    // The lock is lit for the look file's light grey; in dark mode the page
    // follows the app instead.
    final background = c.isDark ? c.canvas : (_look?.background ?? c.canvas);

    return PopScope(
      // Back from the presented key returns home instead of leaving the app.
      canPop: _stage == _Stage.home,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_active && _stage == _Stage.home && !_scanOpening && !_relocking) {
          widget.onHomeBack?.call();
        } else {
          _dismissKey();
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: c.isDark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: Scaffold(
          backgroundColor: background,
          body: LayoutBuilder(
            builder: (context, constraints) {
              _viewport = constraints.biggest;
              final layout = (
                _viewport,
                MediaQuery.textScalerOf(context),
                _stage,
                MediaQuery.paddingOf(context),
              );
              if (_slotLayout != layout) {
                _slotLayout = layout;
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _measureSlot(),
                );
              }
              final locked = _stage == _Stage.locked;
              return Semantics(
                container: locked,
                explicitChildNodes: locked,
                identifier: locked ? VaultSemanticIds.homeUnlock : null,
                button: locked,
                label: locked ? 'Unlock Vizor Vault' : null,
                onTap: locked ? _onAccessibilityUnlock : null,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragStart: _onDragStart,
                  onVerticalDragUpdate: _onDragUpdate,
                  onVerticalDragEnd: _onDragEnd,
                  onVerticalDragCancel: _onDragCancel,
                  // Full screen explicitly: the Scaffold body's constraints
                  // are loose.
                  child: SizedBox.expand(
                    key: _viewportKey,
                    child: Stack(
                      children: [
                        // Behind everything: the characters across the top.
                        if (!widget.preview)
                          Positioned.fill(child: _revealed(_asciiTop())),
                        // Behind the key, so the scene draws over it.
                        if (_ready) _keyLane(),
                        // Fades in once loaded and warmed up, rather than
                        // popping in. The scene clears to transparent.
                        if (_ready && _shown)
                          Positioned.fill(
                            child: FadeTransition(
                              opacity: _lockOpacity,
                              // Drawn every frame: on a layer of its own, so
                              // home's cards and words are not drawn again
                              // with it.
                              child: RepaintBoundary(
                                child: TickerMode(
                                  enabled: _active && !_reduceMotion,
                                  // Repaint on scroll, pose, or intro progress
                                  // while keeping the 3D ticker asleep at rest.
                                  child: AnimatedBuilder(
                                    animation: _sceneRepaint,
                                    builder: (context, _) => _scene != null
                                        ? SceneView(
                                            _scene!,
                                            autoTick: _shouldTickScene,
                                            onTick: _onSceneTick,
                                            cameraBuilder: _cameraAt,
                                          )
                                        : HomeContent.debugSceneViewBuilder!(
                                            autoTick: _shouldTickScene,
                                            onTick: _onSceneTick,
                                            cameraBuilder: _cameraAt,
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (_intro) Positioned.fill(child: _shockRing()),
                        Positioned.fill(
                          child: _revealed(
                            KeyedSubtree(key: _layoutKey, child: _homeLayout()),
                          ),
                        ),
                        if (_ready) _hint(),
                        _backButton(),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

final class _SceneRepaintSignal extends ChangeNotifier {
  bool _pending = false;

  void notify() {
    if (!hasListeners) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_pending) return;
      _pending = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _pending = false;
        if (hasListeners) notifyListeners();
      });
      SchedulerBinding.instance.ensureVisualUpdate();
      return;
    }
    notifyListeners();
  }
}
