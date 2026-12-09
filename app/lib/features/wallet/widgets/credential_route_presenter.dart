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
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _presentation = GlobalKey<_CredentialPresentationState>();
  late final _transition =
      AnimationController(vsync: this, duration: CredentialPageMotion.duration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed && _outgoing != null) {
            setState(() => _outgoing = null);
          }
        });
  Animation<double> _opacity = const AlwaysStoppedAnimation(1);
  Animation<double> _offset = const AlwaysStoppedAnimation(0);
  Object? _consumedLockEntry;
  CredentialFormState? _previous;
  bool _previousCovered = false;
  CredentialMethodShape? _outgoing;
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
    if (state != AppLifecycleState.resumed) setState(_finish);
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted && VaultMotion.reduced(context)) setState(_finish);
  }

  void _finish() {
    _transition.stop();
    _opacity = const AlwaysStoppedAnimation(1);
    _offset = const AlwaysStoppedAnimation(0);
    _outgoing = null;
  }

  void _fade(
    double from,
    double to, {
    required double fromOffset,
    required double toOffset,
  }) {
    _transition.stop();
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
      final concealed =
          _concealment != null &&
          _concealment != credentials.concealmentGeneration;
      final retired = _previous != null && frame == null;
      final ordinaryReturn = retired && !_previousCovered;
      final destination = widget.destinationIdentity ?? widget.child.key;
      final destinationChanged = _destination != destination;
      final interruptedDestination =
          _transition.isAnimating && destinationChanged;
      if (!_allowed || covered || concealed || interruptedDestination) {
        _finish();
      } else if (frame != null && _previous == null) {
        _outgoing = null;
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
        // The controller has already retired and cleared all live input. Only
        // geometry and static copy can outlive this frame; never retain a form.
        final shape = _presentation.currentState?._shape?.call();
        _outgoing = shape?.hasContent == true ? shape : null;
        if (_outgoing != null) {
          _fade(
            _opacity.value,
            0,
            fromOffset: _offset.value,
            toOffset: CredentialPageMotion.travel,
          );
        }
      } else if (frame != null && _outgoing != null) {
        _finish();
      }
      _previous = frame;
      _previousCovered = covered;
      _destination = destination;
      _concealment = credentials.concealmentGeneration;
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: frame != null || covered,
            child: IgnorePointer(
              ignoring: frame != null || covered,
              child: ExcludeFocus(
                excluding: frame != null || covered,
                child: VaultRevealScope(
                  enabled:
                      !((frame != null && !covered) ||
                          ordinaryReturn ||
                          _outgoing != null ||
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
          if (covered)
            freshLockEntry
                ? PendingUnlockScreen(entryProgress: lockEntry.progress)
                : const WalletEntryPublicScreen(
                    state: WalletEntryPublicState.waiting,
                  )
          else if (frame != null)
            _entry(
              child: BlockSemantics(
                child: ExcludeSemantics(
                  excluding: checking,
                  child: IgnorePointer(
                    ignoring: checking,
                    child: ExcludeFocus(
                      excluding: checking,
                      child: _CredentialPresentation(
                        key: _presentation,
                        controller: credentials,
                        frame: frame,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (_outgoing case final shape?)
            ExcludeSemantics(
              child: ExcludeFocus(
                child: IgnorePointer(
                  child: CredentialPagePose(
                    opacity: _opacity,
                    offset: _offset,
                    child: shape.page(context),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _entry({required Widget child}) {
    return CredentialPagePose(opacity: _opacity, offset: _offset, child: child);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _privacy?.removeListener(_privacyChanged);
    _transition.dispose();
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
  });
  final CredentialRouteController controller;
  final CredentialFormState frame;
  @override
  State<_CredentialPresentation> createState() =>
      _CredentialPresentationState();
}

class _CredentialPresentationState extends State<_CredentialPresentation>
    with SingleTickerProviderStateMixin {
  final _mark = GlobalKey();
  final _title = GlobalKey();
  late final _transition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
    value: 1,
  );
  Animation<double> _incomingOpacity = const AlwaysStoppedAnimation(1);
  Animation<double> _outgoingOpacity = const AlwaysStoppedAnimation(0);
  CredentialMethodShape Function()? _shape;
  CredentialMethodShape? _outgoing;
  CredentialMethodShape? _methodOrigin;

  @override
  void initState() {
    super.initState();
    _transition.addListener(() {
      if (_transition.value >= .5 && _outgoing != null) {
        setState(() => _outgoing = null);
      }
    });
  }

  VoidCallback _registerShape(CredentialMethodShape Function() shape) {
    _shape = shape;
    return () {
      if (identical(_shape, shape)) _shape = null;
    };
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _outgoing != null) {
      _outgoing = null;
      _finishTransition();
    }
  }

  @override
  void didUpdateWidget(_CredentialPresentation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame.identity != widget.frame.identity) {
      final incomingFrom = _outgoingOpacity.value;
      final outgoingFrom = _incomingOpacity.value;
      final shape =
          oldWidget.frame.flow == CredentialFlow.unlock &&
              oldWidget.frame.method != widget.frame.method &&
              !MediaQuery.disableAnimationsOf(context)
          ? _shape?.call()
          : null;
      _shape = null;
      _methodOrigin = shape;
      _outgoing = shape?.hasContent == true ? shape : null;
      if (_outgoing == null) {
        _finishTransition();
      } else {
        _transition.stop();
        _transition.value = 0;
        _incomingOpacity = Tween(
          begin: incomingFrom,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOut)).animate(_transition);
        _outgoingOpacity = Tween(begin: outgoingFrom, end: 0.0)
            .chain(
              CurveTween(curve: const Interval(0, .5, curve: Curves.easeOut)),
            )
            .animate(_transition);
        _transition.forward();
      }
    }
  }

  void _finishTransition() {
    _transition.stop();
    _transition.value = 1;
    _incomingOpacity = const AlwaysStoppedAnimation(1);
    _outgoingOpacity = const AlwaysStoppedAnimation(0);
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      CredentialRouteForm(
        key: ValueKey(widget.frame.identity),
        controller: widget.controller,
        frame: widget.frame,
        markKey: _mark,
        titleKey: _title,
        entryOpacity: _incomingOpacity,
        registerShape: _registerShape,
        methodOrigin: _methodOrigin,
      ),
      if (_outgoing case final shape?)
        ExcludeSemantics(
          child: ExcludeFocus(
            child: IgnorePointer(
              child: FadeTransition(
                opacity: _outgoingOpacity,
                child: Material(type: MaterialType.transparency, child: shape),
              ),
            ),
          ),
        ),
    ],
  );

  @override
  void dispose() {
    _shape = null;
    _outgoing = null;
    _transition.dispose();
    super.dispose();
  }
}
