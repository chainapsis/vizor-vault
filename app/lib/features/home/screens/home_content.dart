import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' hide Animation;
import 'package:vector_math/vector_math.dart' as vm;

import '../../../core/design/haptics.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/ascii_field.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../native/home_presentation_client.dart';
import '../motion/home_motion.dart';
import '../motion/tilt_parallax.dart';
import '../motion/unlock_motion.dart';
import '../widgets/key_lane.dart';
import '../widgets/lock_framing.dart';
import '../widgets/lock_skeleton.dart';
import '../widgets/padlock_look.dart';
import '../widgets/padlock_preload.dart';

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
    this.firstRun = false,
    this.onArrivalComplete,
    this.effects,
    this.isHidden = false,
    this.scrollStorageKey,
    this.passphraseClose,
    this.warning,
    this.admittedWithRisk = false,
    this.unavailable,
  });

  final String name;
  final Widget avatar;
  final VoidCallback? onSettings;
  final FutureOr<void> Function()? onScan;
  final VoidCallback? onConnect;
  final VoidCallback? onAddress;
  final VoidCallback? passphraseClose;
  final bool animateEntrance;
  final PageStorageKey<Object>? scrollStorageKey;
  final VoidCallback? warning;
  final bool admittedWithRisk;
  final Widget? unavailable;

  final bool firstRun, isHidden;
  final VoidCallback? onArrivalComplete;
  final HomePresentationClient? effects;
  static const hintText = 'Slide up\nto unlock Vizor Vault';
  static const _hintVisualText = 'Slide up\nto unlock Vizor\u00A0Vault';
  @override
  State<HomeContent> createState() => _HomeContentState();
}

class _HomeContentState extends State<HomeContent>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const double _fovY = 25 * vm.degrees2Radians;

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

  /// How far each part rises as the ring reaches it: further the lower it
  /// sits.
  static const List<double> _introRise = [12, 18, 24];

  // ---- Loading ---------------------------------------------------------------

  /// How long the lock may take before its outline stands in for it. Under
  /// this, the page simply waits: a skeleton that flashes is worse than none.
  static const Duration _skeletonDelay = Duration(milliseconds: 150);

  /// Once shown, the outline stays at least this long, so it never flickers.
  static const Duration _skeletonLeast = Duration(milliseconds: 400);

  /// Key rising in / dropping away. Exits are quicker than entrances.
  static const Duration _presentIn = Duration(milliseconds: 560);
  static const Duration _presentOut = Duration(milliseconds: 320);

  /// How far below its resting place the key waits while hidden: two and a
  /// half lock-heights, comfortably off the bottom of the screen.
  static const double _keyHiddenDrop =
      2.5 * (LockFraming.lockTop - LockFraming.lockBottom);

  /// Moves the key in depth so its blade lines up with the keyway (the
  /// export has it 0.207 behind the plug's axis; tilting would show it).
  static const double _keyAlignDepth = 0.207;

  /// On-screen height of the closed lock (body bottom to shackle top).
  static const double _lockSlotHeight = 286;

  /// Gap between the resting key's bow and the "Slide up" hint.
  static const double _hintGap = 32;

  static final SpringDescription _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 420,
    ratio: 1,
  );

  /// Made in [_load], where a phone (or a test) without Flutter GPU fails
  /// gracefully into "the lock could not be drawn" instead of throwing.
  late final Scene _scene;
  bool _sceneMade = false;
  late final HomePresentationClient _effects =
      widget.effects ?? PlatformHomePresentationClient.instance;
  bool _soundAvailable = false;
  bool _effectsPrepared = false;
  bool _preparingEffects = false;
  Future<void> _effectsStopTask = Future.value();
  int _effectsEpoch = 0;
  bool _effectsStopping = false;
  bool _shown = false;
  bool _arrivalFinished = false;
  bool _bannerRead = false;
  bool _connectConsumed = true;
  bool _showConnect = false;
  bool _consumeQueued = false;
  bool _scanOpening = false;
  int _scanEpoch = 0;
  Timer? _scanTimer;
  final _connectBannerKey = GlobalKey();

  /// Gyroscope-driven camera orbit (a few degrees at most).
  final TiltParallax _tilt = TiltParallax();
  StreamSubscription<HomeRotation>? _gyroscope;

  /// Whether the tilt is read at all (not after the sensor failed).
  bool _tiltWanted = false;
  double? _lastGyroSample;
  Duration? _lastFrame;
  bool _reduceMotion = false;

  Node? _key;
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
  Size _viewport = Size.zero;
  Rect? _slotRect;
  Rect? _keySlot;

  double _dragStartValue = 0;
  double _dragUpward = 0;

  /// The network warning has been raised for the time the phone has been
  /// online. Put away, it does not come back by itself until the phone has
  /// been offline in between.
  bool _gateOffered = false;

  /// It is due, but another screen or sheet is in front of home.
  bool _gatePending = false;

  LockFraming get _framing {
    final viewport = _viewport.isEmpty ? const Size(402, 874) : _viewport;
    final slot =
        _slotRect ??
        Rect.fromCenter(
          center: Offset(viewport.width / 2, viewport.height * 0.4),
          width: 186,
          height: _lockSlotHeight,
        );
    final framedSlot = Rect.lerp(slot, _keySlot ?? slot, _present.value)!;
    return LockFraming.solve(viewport: viewport, slot: framedSlot, fovY: _fovY);
  }

  Rect _keySlotFor(Rect slot) {
    final hint = TextPainter(
      text: TextSpan(
        text: HomeContent._hintVisualText,
        style: context.type.body.copyWith(fontWeight: FontWeight.w600),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: _viewport.width);
    final keySpan =
        (LockFraming.lockTop - UnlockMotion.keyRestBottom) /
        (LockFraming.lockTop - LockFraming.lockBottom);
    final bottom =
        _viewport.height -
        math.max(12, MediaQuery.paddingOf(context).bottom - 8);
    var top = slot.top;
    var height = (bottom - top - _hintGap - hint.height) / keySpan;
    if (height < 160) {
      top = math.min(top, MediaQuery.paddingOf(context).top + 68);
      height = (bottom - top - _hintGap - hint.height) / keySpan;
    }
    hint.dispose();
    if (height >= slot.height) return slot;
    height = height.clamp(80, slot.height);
    return Rect.fromLTWH(
      slot.center.dx - slot.width * height / slot.height / 2,
      top,
      slot.width * height / slot.height,
      height,
    );
  }

  /// Finger travel (logical px) that slides the key all the way in, so the
  /// key tracks the finger 1:1 on screen.
  double get _insertTravel => UnlockMotion.keyInsertDistance * _framing.scale;

  @override
  void initState() {
    super.initState();
    _intro = widget.firstRun;
    WidgetsBinding.instance.addObserver(this);
    _readBanner();
    _entrance.addStatusListener(_onEntranceStatus);
    _arrival.addStatusListener(_onArrivalStatus);
    if (_intro) {
      _entrance.duration = HomeIntroMotion.total;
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
    if (!mounted || !_shown || _entranceStarted) return;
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
    if (_shown) _entrance.forward();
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
    if (_shown) {
      _lockFade.forward();
      if (_intro) _arrival.forward(from: 0);
    }
  }

  /// The lock lands: felt, once.
  void _onArrivalTick() {
    if (!_shown ||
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
    if (widget.warning == null) {
      _gateOffered = false;
      _gatePending = false;
    } else if (oldWidget.warning == null && _arrivalFinished) {
      _scheduleGate();
    }
    if (widget.onScan == null && _stage == _Stage.locked) _resetToHome();
    _syncBanner();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(_syncVisibility);
  }

  void _syncVisibility() {
    final visible =
        mounted &&
        HomeVisibility.activeOf(context) &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        TickerMode.valuesOf(context).enabled &&
        (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed);
    final reduced = VaultMotion.reduced(context);
    final wasShown = _shown;
    _shown = visible;
    _reduceMotion = reduced;
    if (!visible) {
      _introTimer?.cancel();
      _entrance.stop();
      _arrival.stop();
      _lockFade.stop();
      _scanTimer?.cancel();
      _lastFrame = null;
      _stopEffects();
      _showConnect = false;
      if (!_scanOpening && _stage != _Stage.home) _resetToHome();
      return;
    }
    if (!wasShown) unawaited(_readBanner());
    if (!wasShown && _scanOpening) {
      _scanOpening = false;
      _resetToHome();
    }
    if (!_effectsPrepared && !_preparingEffects) unawaited(_prepareEffects());
    if (_ready && !_lockFade.isCompleted) _lockFade.forward();
    if (reduced) {
      _gyroscope?.cancel();
      _gyroscope = null;
      _lastGyroSample = null;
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
    if (_gatePending || (_arrivalFinished && widget.warning != null)) {
      _scheduleGate();
    }
    _syncBanner();
  }

  void _onEntranceStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_intro) {
      _completeArrivalAfterPaint();
    }
  }

  void _onArrivalStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _completeArrivalAfterPaint();
  }

  void _completeArrivalAfterPaint() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_shown ||
          _arrivalFinished ||
          (!_entrance.isCompleted && !_reduceMotion)) {
        return;
      }
      if (_intro && !_arrival.isCompleted) return;
      setState(() => _arrivalFinished = true);
      if (widget.firstRun) widget.onArrivalComplete?.call();
      _scheduleGate();
      _syncBanner();
    });
  }

  Future<void> _readBanner() async {
    try {
      final consumed = await _effects.connectBannerConsumed();
      if (!mounted) return;
      setState(() {
        _connectConsumed = consumed;
        _bannerRead = true;
      });
      _syncBanner();
    } catch (_) {
      /* Keep Connect available through its tile without guessing persisted state. */
    }
  }

  void _syncBanner() {
    final eligible =
        _shown &&
        _arrivalFinished &&
        _stage == _Stage.home &&
        _present.value == 0 &&
        widget.warning == null &&
        widget.onConnect != null &&
        widget.unavailable == null;
    if (!eligible) {
      _showConnect = false;
      return;
    }
    if (!_bannerRead || _connectConsumed || _showConnect) return;
    _showConnect = true;
  }

  void _consumeConnectAfterPaint() {
    if (_consumeQueued || _connectConsumed) return;
    _consumeQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _consumeQueued = false;
      if (!mounted ||
          !_shown ||
          !_showConnect ||
          _stage != _Stage.home ||
          _present.value != 0 ||
          widget.warning != null ||
          (ModalRoute.isCurrentOf(context) == false)) {
        return;
      }
      final box = _connectBannerKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final bounds = box.localToGlobal(Offset.zero) & box.size;
      var visible = Offset.zero & MediaQuery.sizeOf(context);
      final viewport = RenderAbstractViewport.maybeOf(box);
      final RenderBox? viewportBox = viewport is RenderBox
          ? viewport as RenderBox
          : null;
      if (viewportBox != null && viewportBox.hasSize) {
        visible = visible.intersect(
          viewportBox.localToGlobal(Offset.zero) & viewportBox.size,
        );
      }
      if (bounds.intersect(visible).isEmpty) return;
      _connectConsumed = true;
      unawaited(_effects.consumeConnectBanner().catchError((Object _) {}));
    });
    // Reduce Motion can leave no continuous ticker to flush this callback.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Raises the network warning after this frame: never while building.
  void _scheduleGate() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _offerGate());

  /// Raises the network warning once for each time the phone is found
  /// online, and only over home itself.
  void _offerGate() {
    if (!mounted ||
        !_shown ||
        !_arrivalFinished ||
        _gateOffered ||
        widget.warning == null ||
        widget.admittedWithRisk) {
      return;
    }
    if (!(ModalRoute.isCurrentOf(context) ?? true)) {
      _gatePending = true;
      return;
    }
    _gateOffered = true;
    _gatePending = false;
    // Nobody asked for this sheet: it has to be noticed.
    Haptics.warning();
    widget.warning?.call();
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
    _insert.dispose();
    _unlock.dispose();
    WidgetsBinding.instance.removeObserver(this);
    if (_sceneMade) _scene.dispose();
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
        padlock.scene.dispose();
        return;
      }
      _scene = padlock.scene;
      _sceneMade = true;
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
    if (!_shown || _preparingEffects || _effectsPrepared) return;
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
        !_shown ||
        _reduceMotion ||
        !_tiltWanted) {
      return;
    }
    _gyroscope = _effects.rotations.listen(
      (event) {
        if (event.isReset) {
          _lastGyroSample = null;
          _tilt.reset();
          return;
        }
        final last = _lastGyroSample;
        _lastGyroSample = event.timestamp;
        _tilt.addRotationRate(
          x: event.x,
          y: event.y,
          dt: last == null ? 0 : event.timestamp - last,
        );
      },
      onError: (Object _) {
        _tiltWanted = false;
        _gyroscope = null;
        _tilt.reset();
      },
      cancelOnError: true,
    );
  }

  void _stopEffects() {
    final epoch = ++_effectsEpoch;
    final subscription = _gyroscope;
    _gyroscope = null;
    _lastGyroSample = null;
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
          if (mounted && _shown) _listenToTilt();
        });
  }

  // ---- Camera and pose -------------------------------------------------------

  /// The camera for this frame: framed so the lock fills the home slot, then
  /// orbited by the current tilt.
  PerspectiveCamera _cameraAt(Duration elapsed) {
    final previous = _lastFrame;
    _lastFrame = elapsed;
    if (_shown && !_reduceMotion) {
      _tilt.tick(
        previous == null ? 0 : (elapsed - previous).inMicroseconds / 1e6,
      );
    }
    if (_reduceMotion) return _camera();
    if (!_intro) return _camera(yaw: _tilt.yaw, pitch: _tilt.pitch);
    // The first home: the lock turns in, swells, hangs and drops.
    final t = _arrivalTime;
    return _camera(
      yaw: _tilt.yaw + HomeIntroMotion.yawAt(t),
      pitch: _tilt.pitch,
      zoom: HomeIntroMotion.scaleAt(t),
    );
  }

  /// flutter_scene looks along +Z; the model's front faces the -Z side.
  /// [zoom] draws the lock larger (over 1) or smaller, about its middle, by
  /// bringing the camera closer or taking it away.
  PerspectiveCamera _camera({
    double yaw = 0,
    double pitch = 0,
    double zoom = 1,
  }) {
    final framing = _framing;
    final target = vm.Vector3(framing.lookAtX, framing.lookAtY, 0);
    final d = framing.distance / zoom;
    return PerspectiveCamera(
      fovRadiansY: _fovY,
      target: target,
      position:
          target +
          vm.Vector3(
            d * math.sin(yaw) * math.cos(pitch),
            d * math.sin(pitch),
            -d * math.cos(yaw) * math.cos(pitch),
          ),
    );
  }

  /// Finds the moving parts by their Blender object names, remembers where
  /// they rest, and gives each part its finish from the look file.
  void _bindParts(Node model) {
    _look?.applyToModel(model);
    final key = model.getChildByName('KEY');
    final shackle = model.getChildByName('SHACKLE');
    if (key == null || shackle == null) {
      throw StateError('padlock.glb needs nodes named KEY and SHACKLE.');
    }
    _key = key;
    _shackle = shackle;
    // flutter_scene mirrors glTF's Z (front) into its own -Z on import.
    _keyRestPosition =
        key.position - vm.Vector3(0, UnlockMotion.keyStartDrop, _keyAlignDepth);
    _keyRestRotation = key.rotation;
    _shackleRestPosition = shackle.position;
    _applyPose();
  }

  void _applyPose() {
    final key = _key;
    final shackle = _shackle;
    if (key == null || shackle == null) return;
    final pose = UnlockMotion.pose(
      insert: _insert.value,
      unlock: _unlock.value,
    );
    // While hidden the key waits off the bottom of the screen.
    final framing = _framing;
    final hiddenDrop = _viewport.isEmpty
        ? _keyHiddenDrop
        : math.max(
            _keyHiddenDrop,
            (_viewport.height +
                    32 -
                    framing.screenY(UnlockMotion.keyRestTop, _viewport)) /
                framing.scale,
          );
    final hidden = (1 - _present.value) * hiddenDrop;
    key.position = _keyRestPosition + vm.Vector3(0, pose.keyLift - hidden, 0);
    key.rotation =
        _keyRestRotation *
        vm.Quaternion.axisAngle(vm.Vector3(0, 1, 0), pose.keyTurn);
    shackle.position =
        _shackleRestPosition + vm.Vector3(0, pose.shackleLift, 0);
  }

  void _measureSlot() {
    final box = _lockSlot.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    if (!mounted) return;
    final slot = box.localToGlobal(Offset.zero) & box.size;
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
        !_shown ||
        (_intro && _arrivalTime < HomeIntroMotion.land)) {
      return;
    }
    if (_loadError != null) {
      _openScanner();
      return;
    }
    unawaited(Haptics.knock());
    setState(() {
      _stage = _Stage.locked;
      _showConnect = false;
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
      _syncBanner();
    } else {
      _present
          .animateBack(0, duration: _presentOut, curve: VaultMotion.easeOut)
          .then((_) {
            if (mounted && _shown && _stage == _Stage.home) {
              setState(_syncBanner);
            }
          });
    }
  }

  // ---- Stage 1: drag the key in ---------------------------------------------

  void _onDragStart(DragStartDetails details) {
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
      if (!mounted || !_shown || _stage != _Stage.locked) return;
      _insert.value = to;
      if (to == 1) _startUnlock();
    });
  }

  // ---- Stage 2: turn and pop ------------------------------------------------

  void _startUnlock() {
    if (_stage != _Stage.locked || !_shown || widget.onScan == null) return;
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
    _unlock.forward(from: 0).then((_) {
      if (!mounted || !_shown || _stage != _Stage.unlocking) return;
      setState(() => _stage = _Stage.unlocked);
      _scanTimer = Timer(UnlockMotion.scanDelay, _openScanner);
    });
  }

  void _onUnlockTick() {
    final t = _unlock.value;
    if (!_soundFired && t >= UnlockMotion.soundCuePoint) {
      _soundFired = true;
      if (_shown && _soundAvailable) {
        unawaited(
          _effects.playUnlock().catchError((Object _) {
            _soundAvailable = false;
          }),
        );
      }
    }
    if (!_shackleHapticFired && t >= UnlockMotion.shackleReleasePoint) {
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
    if (!mounted || !_shown || widget.onScan == null || _scanOpening) return;
    _scanOpening = true;
    final epoch = ++_scanEpoch;
    try {
      await widget.onScan!.call();
    } finally {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && _shown && epoch == _scanEpoch) {
        _scanOpening = false;
        _resetToHome();
      }
    }
  }

  void _resetToHome() {
    _scanEpoch++;
    _scanTimer?.cancel();
    _unlock.stop();
    _insert.stop();
    _present.stop();
    _unlock.value = 0;
    _insert.value = 0;
    _present.value = 0;
    _soundFired = false;
    _shackleHapticFired = false;
    _stopEffects();
    setState(() => _stage = _Stage.home);
  }

  void _onAccessibilityUnlock() {
    if (_stage == _Stage.locked) _settleInsert(to: 1);
  }

  // ---- Build -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureSlot());
    // The lock is lit for the look file's light grey; in dark mode the page
    // follows the app instead.
    final background = c.isDark ? c.canvas : (_look?.background ?? c.canvas);

    return PopScope(
      // Back from the presented key returns home instead of leaving the app.
      canPop: _stage == _Stage.home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _dismissKey();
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
                    child: Stack(
                      children: [
                        // Behind everything: the characters across the top.
                        Positioned.fill(child: _revealed(_asciiTop())),
                        // Behind the key, so the scene draws over it.
                        if (_ready) _keyLane(),
                        // Fades in once loaded and warmed up, rather than
                        // popping in. The scene clears to transparent.
                        if (_ready && widget.unavailable == null)
                          Positioned.fill(
                            child: FadeTransition(
                              opacity: _lockOpacity,
                              // Drawn every frame: on a layer of its own, so
                              // home's cards and words are not drawn again
                              // with it.
                              child: RepaintBoundary(
                                child: SceneView(
                                  _scene,
                                  cameraBuilder: _cameraAt,
                                  autoTick: _shown && !_reduceMotion,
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

  /// How far down the field of characters reaches, as a share of the screen,
  /// and how strong it is (a share of the ink): faint, a texture behind the
  /// wallet, thinned out before the lock.
  static const double _asciiShare = 0.36;
  static const double _asciiStrength = 0.14;

  /// The field of characters across the top of home, as on Welcome. It
  /// arrives with the rest of home: on the first home, where the ring passes.
  Widget _asciiTop() {
    final c = context.colors;
    return IgnorePointer(
      child: TickerMode(
        enabled: _shown,
        child: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: double.infinity,
            height: MediaQuery.sizeOf(context).height * _asciiShare,
            child: AsciiField(
              color: c.ink.withValues(alpha: _asciiStrength),
              // Quieter behind the clock and the status icons.
              quietTop: MediaQuery.paddingOf(context).top + VaultSpace.md,
            ),
          ),
        ),
      ),
    );
  }

  /// Where the lock is on screen: where the first home's ring starts.
  Offset get _lockCentre =>
      _slotRect?.center ?? Offset(_viewport.width / 2, _viewport.height * 0.4);

  /// How far the ring must run to have passed every corner of the screen.
  double get _waveReach {
    final o = _lockCentre;
    final far = math.max(
      math.max(o.distance, (o - Offset(_viewport.width, 0)).distance),
      math.max(
        (o - Offset(0, _viewport.height)).distance,
        (o - _viewport.bottomRight(Offset.zero)).distance,
      ),
    );
    return far + HomeIntroMotion.waveEdge;
  }

  /// On the first home, home is shown only where the ring has passed: out
  /// from the lock, with a soft edge. Nothing of it can be touched before
  /// the lock lands.
  Widget _revealed(Widget layout) {
    if (!_intro || widget.unavailable != null) return layout;
    return AnimatedBuilder(
      animation: _arrival,
      child: layout,
      builder: (context, child) {
        final wave = _ready ? HomeIntroMotion.waveAt(_arrivalTime) : null;
        if (wave != null && wave >= 1) return child!;
        final radius = (wave ?? 0) * _waveReach;
        return IgnorePointer(
          ignoring: wave == null,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => radius < 1
                ? const LinearGradient(
                    colors: [Colors.transparent, Colors.transparent],
                  ).createShader(bounds)
                : RadialGradient(
                    center: Alignment(
                      (_lockCentre.dx / bounds.width) * 2 - 1,
                      (_lockCentre.dy / bounds.height) * 2 - 1,
                    ),
                    radius: radius / bounds.shortestSide,
                    colors: const [
                      Colors.white,
                      Colors.white,
                      Colors.transparent,
                    ],
                    stops: [
                      0,
                      math.max(0, 1 - HomeIntroMotion.waveEdge / radius),
                      1,
                    ],
                  ).createShader(bounds),
            child: child,
          ),
        );
      },
    );
  }

  /// The ring itself: a soft band in the ink running out from the lock as
  /// it lands, fading as it goes.
  Widget _shockRing() {
    final c = context.colors;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _arrival,
        builder: (context, _) {
          final wave = _ready ? HomeIntroMotion.waveAt(_arrivalTime) : null;
          if (wave == null || wave >= 1) return const SizedBox.shrink();
          return CustomPaint(
            painter: _ShockRing(
              centre: _lockCentre,
              radius: wave * _waveReach - HomeIntroMotion.waveEdge / 2,
              color: c.ink.withValues(alpha: 0.12 * (1 - wave)),
            ),
          );
        },
      ),
    );
  }

  /// The wallet, an empty slot the 3D lock is framed into, Scan request and
  /// the two shortcuts. Clears out of the way when the key rises.
  Widget _homeLayout() {
    final c = context.colors;
    final t = context.type;
    final online = widget.warning != null;
    final blocked = online && !widget.admittedWithRisk;
    final passphrase = widget.isHidden || widget.passphraseClose != null;

    Widget enter(int index, Widget child, {double leaveDy = 0}) => _LeaveWith(
      animation: _present,
      dy: leaveDy,
      still: _reduceMotion,
      child: widget.unavailable != null || !widget.animateEntrance
          ? child
          : _intro
          ? EntranceFade(
              animation: _entrance,
              total: HomeIntroMotion.total,
              delay: HomeIntroMotion.uiDelays[index],
              length: HomeIntroMotion.uiLength,
              offsetY: _introRise[index],
              child: child,
            )
          : EntranceFade(
              animation: _entrance,
              total: _entranceTotal,
              delay: HomeMotion.stagger * index,
              child: child,
            ),
    );

    return IgnorePointer(
      ignoring: _stage != _Stage.home,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => NotificationListener<ScrollNotification>(
            onNotification: (_) {
              if (_showConnect) _consumeConnectAfterPaint();
              return false;
            },
            child: EdgeFade.whenScrollable(
              child: SingleChildScrollView(
                key: widget.scrollStorageKey,
                physics: const ClampingScrollPhysics(),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: IntrinsicHeight(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 39, 24, 16),
                      child: Column(
                        children: [
                          // The header and its notices can change height while
                          // home is showing (the phone coming online, the
                          // passphrase wallet closing). The lock is framed to
                          // the slot below, so re-measure it on every frame of
                          // that change and the lock moves with the layout.
                          NotificationListener<SizeChangedLayoutNotification>(
                            onNotification: (_) {
                              WidgetsBinding.instance.addPostFrameCallback(
                                (_) => _measureSlot(),
                              );
                              return true;
                            },
                            child: SizeChangedLayoutNotifier(
                              child: Column(
                                children: [
                                  enter(
                                    0,
                                    _header(passphrase: passphrase),
                                    leaveDy: -8,
                                  ),
                                  const SizedBox(height: 36),
                                ],
                              ),
                            ),
                          ),
                          // The lock is drawn by the 3D scene behind, framed to
                          // exactly this box: its height sets the lock's size
                          // (and the key's, which shares the camera).
                          if (widget.unavailable != null)
                            SizedBox(height: 320, child: widget.unavailable)
                          else
                            KeyedSubtree(
                              key: const ValueKey('home-lock-artwork'),
                              child: SizedBox(
                                key: _lockSlot,
                                width: 186,
                                height: _lockSlotHeight,
                                child: _loadError != null
                                    ? Center(
                                        child: Text(
                                          'The lock could not be drawn.',
                                          textAlign: TextAlign.center,
                                          style: t.footnote.copyWith(
                                            color: c.inkSecondary,
                                          ),
                                        ),
                                      )
                                    : _skeletonDue
                                    // In quickly, out quicker; gone before the
                                    // lock fades in.
                                    ? TweenAnimationBuilder<double>(
                                        tween: Tween(
                                          begin: 0,
                                          end: _skeletonShown ? 1 : 0,
                                        ),
                                        duration: _skeletonShown
                                            ? VaultMotion.base
                                            : VaultMotion.quick,
                                        curve: VaultMotion.easeOut,
                                        builder: (context, shown, child) =>
                                            Opacity(
                                              opacity: shown,
                                              child: child,
                                            ),
                                        child: TickerMode(
                                          enabled: _shown,
                                          child: const LockSkeleton(),
                                        ),
                                      )
                                    : null,
                              ),
                            ),
                          if (widget.unavailable == null) ...[
                            const SizedBox(height: 71),
                            enter(
                              1,
                              _scanOrOnline(online: online, blocked: blocked),
                              leaveDy: 16,
                            ),
                          ],
                          const Spacer(),
                          enter(2, _tiles()),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tiles() {
    final width =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal -
        48;
    final stack =
        width < 312 || MediaQuery.textScalerOf(context).scale(17) > 20.4;
    final cardWidth = stack ? width : (width - 11) / 2;
    final connect = _ActionCard(
      icon: VaultIcons.qrCode,
      label: 'Connect Vizor Wallet',
      identifier: VaultSemanticIds.homeConnectWallet,
      width: cardWidth,
      onPressed: widget.onConnect,
    );
    final address = _ActionCard(
      icon: VaultIcons.download,
      label: 'My address',
      identifier: VaultSemanticIds.homeShowMyAddress,
      width: cardWidth,
      onPressed: widget.onAddress,
    );
    return stack
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [connect, const SizedBox(height: 11), address],
          )
        : Row(
            children: [
              Expanded(child: connect),
              const SizedBox(width: 11),
              Expanded(child: address),
            ],
          );
  }

  /// The wallet's picture and name, with settings beside them. The
  /// passphrase wallet stands in for the wallet while it's open, with a way
  /// to close it.
  Widget _header({required bool passphrase}) {
    final c = context.colors;
    final t = context.type;
    final name = widget.name;
    // Level with the picture: the two round things on the top line.
    const gearTop = -4.0;

    final header = SizedBox(
      width: double.infinity,
      child: Stack(
        alignment: Alignment.topCenter,
        clipBehavior: Clip.none,
        children: [
          Padding(
            // Room for the settings button on both sides, so the name stays
            // centred and never runs under it.
            padding: const EdgeInsets.symmetric(
              horizontal: _GearButton.size + 12,
            ),
            child: Column(
              children: [
                SizedBox.square(
                  dimension: _avatarSize,
                  child: Swap(child: widget.avatar),
                ),
                const SizedBox(height: _nameGap),
                Swap(
                  child: Semantics(
                    key: ValueKey(name),
                    identifier: VaultSemanticIds.homeWalletName,
                    header: true,
                    child: Text(
                      name,
                      textAlign: TextAlign.center,
                      style: t.headline.copyWith(color: c.ink),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            top: gearTop,
            right: -4,
            child: _GearButton(onPressed: widget.onSettings),
          ),
        ],
      ),
    );

    // Below the settings button, so it can use the full width.
    return Column(
      children: [
        header,
        _Collapse(
          open: passphrase,
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Closes when Vizor Vault locks.',
                style: t.callout.copyWith(color: c.inkSecondary),
              ),
              Pressable(
                semanticLabel: 'Close hidden vault now',
                scale: 0.94,
                onPressed: widget.passphraseClose == null
                    ? null
                    : () {
                        Haptics.tap();
                        widget.passphraseClose!.call();
                      },
                builder: (context, pressed) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 8,
                  ),
                  child: Text(
                    'Close now',
                    style: t.callout.copyWith(
                      color: pressed ? c.inkSecondary : c.ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static const double _avatarSize = 40;
  static const double _nameGap = 12;

  /// Scan request, or while the phone is online, a slim strip saying so for
  /// as long as it lasts. The warning itself is the network sheet, which
  /// home raises by itself; the strip is what stays when the sheet is put
  /// away, and opens it again.
  ///
  /// The strip stands where Scan request does, in its place: while the phone is
  /// online signing waits, so there is nothing to press, only what to do
  /// about it. Once the person chooses to carry on, Scan request comes back
  /// and the strip stays under it, as a reminder.
  Widget _scanOrOnline({required bool online, required bool blocked}) {
    void openGate() => widget.warning?.call();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The button's height either way, so nothing under it moves.
        SizedBox(
          height: _actionHeight,
          child: Swap(
            child: blocked
                ? Center(
                    key: const ValueKey('online'),
                    child: widget.firstRun && !_arrivalFinished
                        ? const SizedBox.shrink()
                        : _NetworkStrip(held: true, onPressed: openGate),
                  )
                : SizedBox(
                    key: const ValueKey('scan'),
                    width: 243,
                    child: VaultButton(
                      label: 'Scan request',
                      identifier: VaultSemanticIds.actionScanRequest,
                      onPressed: widget.onScan == null ? null : _presentKey,
                    ),
                  ),
          ),
        ),
        _Collapse(
          open: _showConnect,
          onVisible: _consumeConnectAfterPaint,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Pressable(
              key: _connectBannerKey,
              identifier: 'vault.home.connect_banner',
              semanticLabel: 'Connect Vizor Wallet',
              onPressed: widget.onConnect,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                decoration: ShapeDecoration(
                  color: context.colors.surfaceSunken,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      VaultIcons.qrCode,
                      size: 16,
                      color: context.colors.ink,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Connect Vizor\u00A0Wallet',
                        style: context.type.callout.copyWith(
                          color: context.colors.ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      VaultIcons.chevronRight,
                      size: 16,
                      color: context.colors.inkSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        _Collapse(
          open: online && !blocked,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _NetworkStrip(held: false, onPressed: openGate),
          ),
        ),
      ],
    );
  }

  /// A main button's height.
  static const double _actionHeight = 54;

  /// The lane behind the resting key, the way it slides: shown and gone
  /// with the hint.
  Widget _keyLane() => AnimatedBuilder(
    animation: Listenable.merge([_insert, _keyArrive, _present]),
    child: const KeyLane(),
    builder: (context, child) {
      final framing = _framing;
      final top =
          framing.screenY(UnlockMotion.keyRestTop, _viewport) - _laneOver;
      final bottom =
          framing.screenY(UnlockMotion.keyRestBottom, _viewport) + _laneUnder;
      final centre = _slotRect?.center.dx ?? _viewport.width / 2;
      final opacity = _stage == _Stage.locked
          ? _keyArrive.value * UnlockMotion.hintOpacity(_insert.value)
          : 0.0;
      return Positioned(
        left: centre - KeyLane.width / 2,
        top: top,
        width: KeyLane.width,
        height: bottom - top,
        child: IgnorePointer(
          child: TickerMode(
            enabled: _shown && opacity > 0,
            child: Opacity(opacity: opacity, child: child),
          ),
        ),
      );
    },
  );

  /// How far the lane reaches past the key's tip, and past its bow.
  static const double _laneOver = 28;
  static const double _laneUnder = 20;

  Widget _hint() => AnimatedBuilder(
    animation: Listenable.merge([_insert, _keyArrive, _present]),
    child: Text(
      HomeContent._hintVisualText,
      semanticsLabel: HomeContent.hintText,
      textAlign: TextAlign.center,
      style: context.type.body.copyWith(
        fontWeight: FontWeight.w600,
        color: context.colors.inkSecondary,
      ),
    ),
    builder: (context, child) {
      final keyBottom = _framing.screenY(UnlockMotion.keyRestBottom, _viewport);
      final opacity = _stage == _Stage.locked
          ? _keyArrive.value * UnlockMotion.hintOpacity(_insert.value)
          : 0.0;
      return Positioned(
        left: 0,
        right: 0,
        top: keyBottom + _hintGap,
        child: Opacity(opacity: opacity, child: child),
      );
    },
  );

  Widget _backButton() {
    final visible = _stage == _Stage.locked;
    return SafeArea(
      child: Padding(
        // Keep the prototype's 40 pt circle at x12 / safeTop+4 while the
        // surrounding 48 pt hit region extends four points on each side.
        padding: const EdgeInsets.only(left: 8),
        child: AnimatedOpacity(
          // Gone the moment the unlock starts; there's nothing to go back to.
          opacity: visible ? 1 : 0,
          duration: VaultMotion.quick,
          curve: VaultMotion.easeOut,
          child: FadeTransition(
            opacity: _keyArrive,
            child: IgnorePointer(
              ignoring: !visible,
              child: BackChevron(onPressed: _dismissKey),
            ),
          ),
        ),
      ),
    );
  }
}

/// A shortcut card: symbol top-right, label bottom-left.
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.label,
    this.identifier,
    required this.width,
    this.onPressed,
  });

  final IconData icon;
  final double width;
  final String label;
  final String? identifier;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final text = TextPainter(
      text: TextSpan(
        text: label.replaceAll('Vizor Wallet', 'Vizor\u00A0Wallet'),
        style: t.body.copyWith(fontWeight: FontWeight.w500),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: math.max(1, width - 32));
    final height = math.max(134.0, 14 + 24 + 12 + text.height + 17);
    text.dispose();
    return Pressable(
      identifier: identifier,
      semanticLabel: label,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
        height: height,
        decoration: ShapeDecoration(
          color: onPressed == null
              ? c.surfaceSunken
              : c.isDark
              ? (pressed ? c.surfacePressed : c.surface)
              : (pressed ? c.canvas : c.surface),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          shadows: c.isDark ? null : _surfaceShadow,
        ),
        child: Stack(
          children: [
            Positioned(
              top: 14,
              right: 14,
              child: Icon(
                icon,
                size: 24,
                color: onPressed == null ? c.inkSecondary : c.ink,
              ),
            ),
            Positioned(
              left: 16,
              // Held inside the card, so a longer label wraps to a second
              // line and never runs off its edge.
              right: 16,
              bottom: 17,
              child: BalancedText(
                label,
                style: t.body.copyWith(
                  color: onPressed == null ? c.inkSecondary : c.ink,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _surfaceShadow = VaultShadows.surface;
}

/// The round settings button in the header, in the shortcut cards' finish.
class _GearButton extends StatelessWidget {
  const _GearButton({required this.onPressed});

  final VoidCallback? onPressed;

  static const double size = 40;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      identifier: VaultSemanticIds.settingsEntry,
      semanticLabel: 'Settings',
      scale: 0.92,
      onPressed: onPressed,
      builder: (context, pressed) => SizedBox.square(
        dimension: 48,
        child: Center(
          child: AnimatedContainer(
            duration: VaultMotion.press,
            curve: VaultMotion.easeOut,
            width: size,
            height: size,
            decoration: ShapeDecoration(
              color: c.isDark
                  ? (pressed ? c.surfacePressed : c.surface)
                  : (pressed ? c.canvas : c.surface),
              shape: const CircleBorder(),
              shadows: c.isDark ? null : _ActionCard._surfaceShadow,
            ),
            child: Icon(
              VaultIcons.settings,
              size: 22,
              color: onPressed == null ? c.inkSecondary : c.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _WarnDot extends StatelessWidget {
  const _WarnDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// The reminder that this phone is online. Opens the network sheet.
///
/// While signing is [held] back it says what to do. Once the person has
/// chosen to carry on, it says how long that lasts.
class _NetworkStrip extends StatelessWidget {
  const _NetworkStrip({required this.held, required this.onPressed});

  /// Signing is held back: the person has not chosen to carry on.
  final bool held;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      identifier: held
          ? VaultSemanticIds.homeConnectionWarning
          : VaultSemanticIds.homeConnectionNotice,
      semanticLabel: held
          ? 'This phone is online. Turn on Airplane mode before you sign.'
          : 'This phone is online until Vizor Vault locks.',
      scale: 0.97,
      onPressed: onPressed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: ShapeDecoration(
          color: c.warnSoft,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _WarnDot(color: c.warn),
            const SizedBox(width: 8),
            Flexible(
              child: Text.rich(
                TextSpan(
                  children: [
                    // Short, so the strip stays one line: the sheet it
                    // opens says the rest.
                    TextSpan(
                      text: 'Online',
                      style: TextStyle(
                        color: c.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextSpan(
                      text: held
                          ? '\u00A0· Turn on Airplane mode'
                          : '\u00A0· Until Vizor Vault locks',
                    ),
                  ],
                ),
                textAlign: TextAlign.center,
                style: context.type.callout.copyWith(color: c.inkSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens and closes a line of the header in place: the space grows or
/// shrinks while the content fades. Closing, the content is gone within the
/// first third; opening, it waits for that third. So when one notice gives
/// way to another, the two are never seen together. Reduce Motion snaps.
class _Collapse extends StatefulWidget {
  const _Collapse({required this.open, required this.child, this.onVisible});

  final bool open;
  final Widget child;
  final VoidCallback? onVisible;

  @override
  State<_Collapse> createState() => _CollapseState();
}

class _CollapseState extends State<_Collapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: VaultMotion.base,
    value: widget.open ? 1 : 0,
  );
  late final Animation<double> _size = CurvedAnimation(
    parent: _controller,
    curve: VaultMotion.easeOut,
    reverseCurve: VaultMotion.easeOut.flipped,
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.34, 1, curve: VaultMotion.easeOut),
    reverseCurve: const Interval(0.66, 1),
  );

  /// The content to show; kept while closing, so it leaves as it was.
  late Widget _shown = widget.child;

  bool _reportedVisible = false;
  @override
  void initState() {
    super.initState();
    _controller.addListener(_reportVisible);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reportVisible());
  }

  void _reportVisible() {
    if (!mounted || !widget.open || _reportedVisible || _fade.value <= 0) {
      return;
    }
    _reportedVisible = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.open && _fade.value > 0) widget.onVisible?.call();
    });
  }

  @override
  void didUpdateWidget(_Collapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open) _shown = widget.child;
    if (!widget.open) _reportedVisible = false;
    if (widget.open == oldWidget.open) return;
    if (VaultMotion.reduced(context)) {
      _controller.value = widget.open ? 1 : 0;
    } else if (widget.open) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final value = _controller.value;
        if (value == 0) return const SizedBox.shrink();
        final settled = value == 1;
        // Clipped only while it moves, so a card's shadow isn't cut off at
        // rest.
        return ClipRect(
          clipBehavior: settled ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: settled ? 1 : _size.value,
            child: Opacity(opacity: settled ? 1 : _fade.value, child: _shown),
          ),
        );
      },
    );
  }
}

/// Fades and nudges a home element out of the way as [animation] runs
/// 0 → 1 (the key arriving), and back as it reverses.
class _LeaveWith extends StatelessWidget {
  const _LeaveWith({
    required this.animation,
    required this.dy,
    required this.still,
    required this.child,
  });

  final Animation<double> animation;
  final double dy;
  final bool still;
  final Widget child;

  static const Curve _curve = Interval(0, 0.55, curve: VaultMotion.easeOut);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final t = _curve.transform(animation.value);
        return Opacity(
          opacity: 1 - t,
          child: Transform.translate(
            offset: Offset(0, still ? 0 : dy * t),
            child: child,
          ),
        );
      },
    );
  }
}

/// A soft ring of [color] at [radius] around [centre]: the first home's
/// wave, as it runs out from the lock.
class _ShockRing extends CustomPainter {
  const _ShockRing({
    required this.centre,
    required this.radius,
    required this.color,
  });

  final Offset centre;
  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (radius <= 0) return;
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = HomeIntroMotion.ringWidth
        ..color = color
        ..maskFilter = const MaskFilter.blur(
          BlurStyle.normal,
          HomeIntroMotion.ringSoftness,
        ),
    );
  }

  @override
  bool shouldRepaint(_ShockRing old) =>
      old.centre != centre || old.radius != radius || old.color != color;
}

/// Fades its child in once, when first built.
class PassphraseWalletAvatar extends StatelessWidget {
  const PassphraseWalletAvatar({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: context.colors.darkCard,
      shape: BoxShape.circle,
    ),
    child: Icon(
      VaultIcons.password,
      size: 22,
      color: context.colors.onDarkCard,
    ),
  );
}
