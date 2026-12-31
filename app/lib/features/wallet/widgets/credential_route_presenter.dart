import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/native/credential_operation_contract.dart';
import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/motion/credential_page_motion.dart';
import '../screens/pending_unlock_screen.dart';
import '../../../core/design/motion/vault_motion.dart';
import '../../../core/design/theme/design_tokens.dart';

import '../state/credential_route_controller.dart';
import '../state/credential_form_state.dart';
import 'credential_route_form.dart';
import 'biometric_backdrop.dart';
import 'vault_keyboard.dart';
import 'vault_keyboard_presence.dart';
import '../screens/wallet_entry_public_screen.dart';

/// Local credential form above the Navigator, retained cleared until adoption.
class CredentialRoutePresenter extends StatefulWidget {
  const CredentialRoutePresenter({
    super.key,
    required this.credentials,
    required this.child,
    this.destinationIdentity,
  });
  final CredentialRouteController credentials;
  final Widget child;

  /// Identity of the currently mounted destination, never its preceding paint.
  final Object? destinationIdentity;

  @override
  State<CredentialRoutePresenter> createState() =>
      _CredentialRoutePresenterState();
}

class _CredentialRoutePresenterState extends State<CredentialRoutePresenter>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  VaultKeyboardPresence? _localKeyboard;
  VaultKeyboardPresence? _hostedKeyboard;
  VaultKeyboardPresence? get _keyboard => _hostedKeyboard ?? _localKeyboard;
  final _presentation = GlobalKey<_CredentialPresentationState>();
  late final _transition =
      AnimationController(vsync: this, duration: CredentialPageMotion.duration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed && _returning) {
            setState(() => _returning = false);
          }
        });
  Animation<double> _opacity = const AlwaysStoppedAnimation(1);
  Animation<double> _offset = const AlwaysStoppedAnimation(0);
  Object? _consumedLockEntry;
  CredentialFormState? _previous;
  bool _previousCovered = false;
  bool _returning = false;
  Animation<double> _drag = kAlwaysDismissedAnimation;
  VaultBackRelease? _swipeExit;

  /// A concealed page comes back as it was. Only a new request enters.
  bool _restoring = false;
  Object? _destination;
  int? _concealment;
  PrivacyCoverController? _privacy;
  bool get _active =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _allowed =>
      _active && !(_privacy?.covered ?? false) && !VaultMotion.reduced(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hostedKeyboard = VaultKeyboardScope.maybeOf(context);
    if (_hostedKeyboard == null) {
      _localKeyboard ??= VaultKeyboardPresence(this);
    }
    final privacy = AppPrivacyScope.maybeOf(context);
    if (!identical(privacy, _privacy)) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      _privacy?.addListener(_privacyChanged);
    }
    if (!_allowed) _finish();
  }

  void _privacyChanged() {
    if (_privacy?.covered ?? false) setState(_finish);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      if (state != AppLifecycleState.resumed) _finish();
    });
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted && VaultMotion.reduced(context)) setState(_finish);
  }

  void _finish() {
    // A form retired in this frame asks the keyboard to leave after the build.
    WidgetsBinding.instance.addPostFrameCallback((_) => _keyboard?.settle());
    _transition.stop();
    _drag = kAlwaysDismissedAnimation;
    _swipeExit = null;
    _opacity = const AlwaysStoppedAnimation(1);
    _offset = const AlwaysStoppedAnimation(0);
    _returning = false;
  }

  void _fade(
    double from,
    double to, {
    required double fromOffset,
    required double toOffset,
    Duration duration = CredentialPageMotion.duration,
  }) {
    _transition.stop();
    _transition.duration = duration;
    _transition.value = 0;
    _opacity = Tween(
      begin: from,
      end: to,
    ).chain(CurveTween(curve: CredentialPageMotion.curve)).animate(_transition);
    _offset = Tween(
      begin: fromOffset,
      end: toOffset,
    ).chain(CurveTween(curve: CredentialPageMotion.curve)).animate(_transition);
    _transition.forward();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.credentials,
    builder: (context, _) {
      final credentials = widget.credentials;
      final lockEntry = CredentialLockEntryScope.maybeOf(context);
      final freshLockEntry =
          lockEntry?.identity != null &&
          lockEntry!.identity != _consumedLockEntry;
      final frame = credentials.frame;
      final checking = credentials.phase == CredentialRoutePhase.checking;
      final covered = credentials.showsCheckingCover;
      final back = frame?.backAction;
      bool canGoBack() =>
          back != null &&
          identical(credentials.frame, frame) &&
          credentials.phase == CredentialRoutePhase.active &&
          credentials.canPerform(back) &&
          _active &&
          !(_privacy?.covered ?? false);
      void goBack([VaultBackRelease? release]) {
        if (!canGoBack()) return;
        _swipeExit = release;
        unawaited(credentials.perform(back!));
      }

      final concealed =
          _concealment != null &&
          _concealment != credentials.concealmentGeneration;
      final retired = _previous != null && frame == null;
      if (retired && concealed) _restoring = true;
      if (credentials.phase == CredentialRoutePhase.absent) _restoring = false;
      final ordinaryReturn = retired && !_previousCovered;
      final destination = widget.destinationIdentity ?? widget.child.key;
      final destinationChanged = _destination != destination;
      // Native cancellation may publish its destination after return begins.
      // Public ground carries no preceding page, so that publication must not
      // cut the fade short. Active entry still settles on destination changes.
      final interruptedDestination =
          _transition.isAnimating &&
          destinationChanged &&
          !ordinaryReturn &&
          !_returning;
      if (!_allowed ||
          covered ||
          concealed ||
          interruptedDestination ||
          (frame != null && _restoring)) {
        _finish();
      } else if (frame != null && _previous == null) {
        _returning = false;
        if (frame.flow == CredentialFlow.unlock && freshLockEntry) {
          _consumedLockEntry = lockEntry.identity;
          _opacity = lockEntry.progress!;
          _offset = Tween(
            begin: CredentialPageMotion.travel,
            end: 0.0,
          ).animate(_opacity);
        } else {
          _fade(0, 1, fromOffset: CredentialPageMotion.travel, toOffset: 0);
        }
      } else if (ordinaryReturn) {
        // Native retirement has already cleared input. Match the native return:
        // reveal the destination through public ground, never a rebuilt form.
        _returning = true;
        if (_swipeExit?.progress == 1) {
          _finish();
        } else if (_swipeExit case final release?) {
          _transition.value = release.progress;
          release.animate(_transition);
        } else {
          _fade(
            1,
            0,
            fromOffset: 0,
            toOffset: 0,
            duration: CredentialPageMotion.returnDuration,
          );
        }
      } else if (frame != null && _returning) {
        _finish();
      }
      if (frame != null) {
        _restoring = false;
        _swipeExit = null;
      }
      if (frame != _previous || !canGoBack()) {
        _drag = kAlwaysDismissedAnimation;
      }
      final swipe = _returning && _swipeExit != null ? _transition : _drag;
      _previous = frame;
      _previousCovered = covered;
      _destination = destination;
      _concealment = credentials.concealmentGeneration;
      final page = Stack(
        fit: StackFit.expand,
        children: [
          AnimatedBuilder(
            animation: swipe,
            builder: (context, child) =>
                vaultBackSlide(context, 0, child!, uncover: swipe.value),
            child: ExcludeSemantics(
              excluding: frame != null || covered,
              child: IgnorePointer(
                ignoring: frame != null || covered,
                child: ExcludeFocus(
                  excluding: frame != null || covered,
                  child: VaultRevealScope(
                    enabled:
                        !((frame != null && !covered) ||
                            ordinaryReturn ||
                            _returning ||
                            interruptedDestination),
                    child: VaultBodyReveal(
                      // Preserve the established unlock-to-Home reveal. The
                      // covering credential page suppresses entrance below it.
                      identity: covered,
                      child: widget.child,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (covered && credentials.biometricName != null)
            BiometricBackdrop(
              name: credentials.biometricName!,
              feedback: _active && !(_privacy?.covered ?? false)
                  ? credentials.biometricRetry
                  : null,
              onRetry: credentials.retryBiometric,
              onCancel: credentials.activeFlow == CredentialFlow.unlock
                  ? null
                  : () => credentials.perform(CredentialAction.cancel),
            )
          else if (covered)
            freshLockEntry
                ? PendingUnlockScreen(entryProgress: lockEntry.progress)
                : const WalletEntryPublicScreen(
                    state: WalletEntryPublicState.waiting,
                  )
          else if (frame != null)
            VaultIosEdgeBack(
              // Only a direct cancellation returns to the mounted child.
              enabled:
                  canGoBack() &&
                  back == CredentialAction.cancel &&
                  !frame.isSetup &&
                  frame.purpose != CredentialPurpose.confirm,
              identity: frame.identity,
              onBack: goBack,
              onSlideStart: (progress) => setState(() => _drag = progress),
              onOverlayCommit: goBack,
              child: _entry(
                child: BlockSemantics(
                  child: ExcludeSemantics(
                    excluding: checking,
                    child: IgnorePointer(
                      ignoring: checking,
                      child: ExcludeFocus(
                        excluding: checking,
                        child: _CredentialPresentation(
                          key: _presentation,
                          allowSwitch: _allowed && !concealed && !checking,
                          controller: credentials,
                          frame: frame,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (_returning)
            ExcludeSemantics(
              child: ExcludeFocus(
                child: IgnorePointer(child: _returnGround(context)),
              ),
            ),
          // Outside the page pose: when mounted standalone without a hoisted
          // VaultKeyboardHost, render the local panel here.
          if (_hostedKeyboard == null &&
              _localKeyboard != null &&
              _active &&
              !covered &&
              !concealed &&
              !(_privacy?.covered ?? false))
            VaultKeyboardPanel(presence: _localKeyboard!),
        ],
      );
      return _hostedKeyboard != null
          ? page
          : VaultKeyboardScope(presence: _localKeyboard!, child: page);
    },
  );

  Widget _returnGround(BuildContext context) {
    final ground = ColoredBox(
      key: const ValueKey('credential-return-ground'),
      color: Theme.of(context).scaffoldBackgroundColor,
    );
    if (_swipeExit == null) {
      return FadeTransition(opacity: _opacity, child: ground);
    }
    return AnimatedBuilder(
      animation: _transition,
      child: ground,
      builder: (context, child) =>
          vaultBackSlide(context, _transition.value, child!),
    );
  }

  Widget _entry({required Widget child}) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: CredentialPagePose(
        opacity: _opacity,
        offset: _offset,
        child: child,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _privacy?.removeListener(_privacyChanged);
    _transition.dispose();
    _localKeyboard?.dispose();
    super.dispose();
  }
}

/// Retains public heading paint only. Every input still has its own identity,
/// retirement registration, controllers and widget lifetime.
class _CredentialPresentation extends StatefulWidget {
  const _CredentialPresentation({
    super.key,
    required this.controller,
    required this.frame,
    required this.allowSwitch,
  });
  final CredentialRouteController controller;
  final CredentialFormState frame;
  final bool allowSwitch;
  @override
  State<_CredentialPresentation> createState() =>
      _CredentialPresentationState();
}

class _CredentialPresentationState extends State<_CredentialPresentation> {
  final _mark = GlobalKey();
  final _title = GlobalKey();
  CredentialMethodShape Function()? _shape;
  CredentialMethodShape? _methodOrigin;
  bool _settlePinKeypad = false;

  VoidCallback _registerShape(CredentialMethodShape Function() shape) {
    _shape = shape;
    return () {
      if (identical(_shape, shape)) _shape = null;
    };
  }

  @override
  void didUpdateWidget(_CredentialPresentation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame.identity != widget.frame.identity) {
      // Resume and concealment mount a new presentation, so feedback they
      // retain cannot replay this motion.
      _settlePinKeypad =
          oldWidget.frame.method == CredentialMethod.pin &&
          widget.frame.method == CredentialMethod.pin &&
          const {
            CredentialFeedback.mismatch,
            CredentialFeedback.delayed,
          }.contains(widget.frame.feedback);
      // Follow an offered local switch only. A new challenge, restoration or
      // privacy interruption must not replay the incoming control entrance.
      final action = widget.frame.method == CredentialMethod.pin
          ? CredentialAction.switchToPin
          : CredentialAction.switchToPassword;
      _methodOrigin =
          widget.allowSwitch &&
              identical(oldWidget.frame.context, widget.frame.context) &&
              oldWidget.frame.purpose == widget.frame.purpose &&
              oldWidget.frame.method != widget.frame.method &&
              oldWidget.frame.actions.contains(action)
          ? _shape?.call()
          : null;
      _shape = null;
    }
    if (!widget.allowSwitch) _methodOrigin = null;
  }

  @override
  Widget build(BuildContext context) => CredentialRouteForm(
    key: ValueKey(widget.frame.identity),
    controller: widget.controller,
    frame: widget.frame,
    markKey: _mark,
    titleKey: _title,
    registerShape: _registerShape,
    methodOrigin: _methodOrigin,
    settlePinKeypad: _settlePinKeypad,
  );

  @override
  void dispose() {
    _shape = null;
    _methodOrigin = null;
    super.dispose();
  }
}
