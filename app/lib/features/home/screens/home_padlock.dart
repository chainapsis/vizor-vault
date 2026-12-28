part of 'home_content.dart';

extension _HomePadlock on _HomeContentState {
  static const double _fovY = 25 * vm.degrees2Radians;

  /// How far below its resting place the key waits while hidden: two and a
  /// half lock-heights, comfortably off the bottom of the screen.
  static const double _keyHiddenDrop =
      2.5 * (LockFraming.lockTop - LockFraming.lockBottom);

  /// Moves the key in depth so its blade lines up with the keyway (the
  /// export has it 0.207 behind the plug's axis; tilting would show it).
  static const double _keyAlignDepth = 0.207;

  /// Gap between the resting key's bow and the "Slide up" hint.
  static const double _hintGap = 32;

  LockFraming get _framing {
    final viewport = _viewport.isEmpty ? const Size(402, 874) : _viewport;
    final slot =
        _renderedSlot() ??
        _slotRect ??
        Rect.fromCenter(
          center: Offset(viewport.width / 2, viewport.height * 0.4),
          width: 186,
          height: _HomeContentState._lockSlotHeight,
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
        (Theme.of(context).platform == TargetPlatform.android
            ? Dock.restingBottomFor(context)
            : math.max(12, MediaQuery.paddingOf(context).bottom - 8));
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

  static const double _wakeFrameStep = 1 / 60;
  static const double _gyroIdleTimeout = 0.1;

  void _onSceneTick(Duration elapsed, double _) {
    final previous = _lastFrame;
    _lastFrame = elapsed;
    if (!_shown || _reduceMotion) return;
    final dt = previous == null || elapsed < previous
        ? (_tilt.hasPendingMotion ? _wakeFrameStep : 0.0)
        : (elapsed - previous).inMicroseconds / 1e6;
    _tilt.tick(dt);
    if (_tiltTicking) {
      if (_gyroSamplesSinceTick) {
        _gyroSamplesSinceTick = false;
        _idleTiltSeconds = 0;
      } else {
        _idleTiltSeconds += dt;
      }
      if (_tilt.isAtRest ||
          (!_tilt.hasPendingMotion && _idleTiltSeconds >= _gyroIdleTimeout)) {
        _setTiltTicking(false);
      }
    }
  }

  /// The camera for this frame: framed so the lock fills the home slot, then
  /// orbited by the current tilt.
  PerspectiveCamera _cameraAt(Duration _) {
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
    _keyDisintegration?.reset();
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
    _keyDisintegration?.bind(model);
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
    // The key stays seated while it breaks apart, even when Home's framing
    // starts returning. Its old downward reset only runs once it is hidden.
    final hidden = _relocking && _keyExit.value < 1
        ? 0.0
        : (1 - _present.value) * hiddenDrop;
    key.visible = _keyExit.value < 1;
    key.position = _keyRestPosition + vm.Vector3(0, pose.keyLift - hidden, 0);
    key.rotation =
        _keyRestRotation *
        vm.Quaternion.axisAngle(vm.Vector3(0, 1, 0), pose.keyTurn);
    shackle.position =
        _shackleRestPosition + vm.Vector3(0, pose.shackleLift, 0);
    _keyDisintegration?.update(_keyExit.value);
    _poseRepaint.notify();
  }

  /// Scroll offsets change the paint transform without changing layout size.
  /// Read that transform when the scene paints so its camera and the slot use
  /// the same frame, including a restored scroll offset or a moving header.
  Rect? _renderedSlot() =>
      renderedLockSlot(slotKey: _lockSlot, viewportKey: _viewportKey);

  /// The lane behind the resting key, the way it slides: shown and gone
  /// with the hint.
  Widget _keyLane() => AnimatedBuilder(
    animation: Listenable.merge([_insert, _keyArrive, _present]),
    builder: (context, _) {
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
            child: KeyLane(opacity: opacity),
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
        child: IgnorePointer(
          child: Opacity(opacity: opacity, child: child),
        ),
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
