import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../signing/state/request_phase.dart' show RequestPhase;

/// Ephemeral presentation of one selected scan, never native admission state.
class ScanCompletionVisual {
  const ScanCompletionVisual({
    required this.owner,
    required this.received,
    required this.verifyingOverlay,
    required this._backdropProgress,
    required this._strokeWidth,
    this.pulse,
    this.backdrop,
    required this.onProgressComplete,
  });
  final (String, String)? owner;
  final bool received, verifyingOverlay;
  final double _backdropProgress, _strokeWidth;
  final Animation<double>? pulse, backdrop;
  double get backdropProgress => backdrop?.value ?? _backdropProgress;
  double get strokeWidth => pulse == null
      ? _strokeWidth
      : _strokeWidth + 2 * math.sin(math.pi * pulse!.value);
  final VoidCallback onProgressComplete;
}

/// Builds a review only after real verification and scan completion feedback.
/// It owns no camera, request handle, lease, or authentication operation.
class RequestScanCompletion extends StatefulWidget {
  const RequestScanCompletion({
    super.key,
    required this.operationId,
    required this.scanHandle,
    required this.phase,
    required this.reviewIdentity,
    required this.scanBuilder,
    required this.contentBuilder,
  });
  final String? operationId, scanHandle;
  final RequestPhase phase;
  final Object? reviewIdentity;
  final Widget Function(ScanCompletionVisual visual) scanBuilder;
  final Widget Function(bool presentationReady) contentBuilder;

  @override
  State<RequestScanCompletion> createState() => RequestScanCompletionState();
}

class RequestScanCompletionState extends State<RequestScanCompletion>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  )..addStatusListener(_pulseStatus);
  late final AnimationController _backdrop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  );
  late final AnimationController _exit = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  )..addStatusListener(_exitStatus);
  late final AnimationController _entry = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addStatusListener(_entryStatus);
  Timer? _verificationTimer;
  (String, String)? _owner;
  Object? _verifiedIdentity;
  int _epoch = 0;
  bool _reduced = false;
  bool _background = false;
  bool _received = false, _ringComplete = false, _pulseComplete = false;
  bool _verified = false, _showReview = false;
  bool _exiting = false;
  bool _verifyingOverlay = false;
  bool _successNotified = false;

  bool get approvalReady =>
      !_background && (_owner == null || (_showReview && _entry.isCompleted));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wasReduced = _reduced;
    _reduced = VaultMotion.reduced(context);
    if (_reduced && !wasReduced && _owner != null) {
      _pulse.stop();
      _backdrop.stop();
      if (_ringComplete) _pulseComplete = true;
      if (_exiting) {
        _exit.stop();
        _mountReview();
      } else if (_showReview) {
        _entry.value = 1;
      }
    }
    _tryAdvance();
  }

  @override
  void didUpdateWidget(covariant RequestScanCompletion oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _reset() {
    _epoch++;
    _verificationTimer?.cancel();
    _verificationTimer = null;
    _pulse.stop();
    _backdrop.stop();
    _exit.stop();
    _entry.stop();
    _pulse.value = _backdrop.value = _exit.value = _entry.value = 0;
    _successNotified = false;
    _owner = null;
    _verifiedIdentity = null;
    _received = _ringComplete = _pulseComplete = _verified = false;
    _showReview = _exiting = _verifyingOverlay = false;
  }

  void _sync() {
    final phase = widget.phase;
    final active =
        phase == RequestPhase.scanning ||
        phase == RequestPhase.verifying ||
        phase == RequestPhase.reviewing ||
        phase == RequestPhase.authorizing;
    final selected =
        (phase == RequestPhase.scanning || phase == RequestPhase.verifying) &&
        widget.operationId != null &&
        widget.scanHandle != null;
    if (!active ||
        (_owner != null && widget.operationId != _owner!.$1) ||
        (selected && _owner != null && widget.scanHandle != _owner!.$2) ||
        (_verifiedIdentity != null &&
            widget.reviewIdentity != null &&
            !identical(_verifiedIdentity, widget.reviewIdentity))) {
      _reset();
    }
    if (selected && _owner == null) {
      _reset();
      _owner = (widget.operationId!, widget.scanHandle!);
    }
    if (_owner == null) {
      // Existing review/replay routes gain no fake completion or haptic.
      if (phase == RequestPhase.verifying && _verificationTimer == null) {
        _startVerificationDelay();
      } else if (phase != RequestPhase.verifying) {
        _verificationTimer?.cancel();
        _verificationTimer = null;
        _verifyingOverlay = false;
      }
      return;
    }
    if ((phase == RequestPhase.verifying || phase == RequestPhase.reviewing) &&
        !_received) {
      _received = true;
      _startVerificationDelay();
    }
    if (phase == RequestPhase.reviewing && widget.reviewIdentity != null) {
      _verified = true;
      _verifiedIdentity = widget.reviewIdentity;
      _verificationTimer?.cancel();
      _tryAdvance();
    }
  }

  void _startVerificationDelay() {
    final epoch = _epoch;
    _verificationTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted ||
          epoch != _epoch ||
          _background ||
          _verified ||
          widget.phase != RequestPhase.verifying) {
        return;
      }
      setState(() {
        _verifyingOverlay = true;
        if (!_reduced) _backdrop.forward();
      });
    });
  }

  void _progressComplete() {
    if (!mounted ||
        _owner == null ||
        !_received ||
        _ringComplete ||
        (widget.phase != RequestPhase.verifying &&
            widget.phase != RequestPhase.reviewing)) {
      return;
    }
    setState(() {
      _ringComplete = true;
      if (_reduced) {
        _pulseComplete = true;
        _tryAdvance();
      } else {
        _pulse.forward(from: 0);
      }
    });
  }

  void _pulseStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    setState(() {
      _pulseComplete = true;
      _tryAdvance();
    });
  }

  void _tryAdvance() {
    if (_background ||
        !_verified ||
        !_pulseComplete ||
        _showReview ||
        _exiting ||
        widget.phase != RequestPhase.reviewing) {
      return;
    }
    _notifySuccess();
    if (_reduced) {
      _mountReview();
    } else {
      _exiting = true;
      _exit.forward(from: 0);
    }
  }

  void _notifySuccess() {
    if (_successNotified ||
        !mounted ||
        _background ||
        _owner == null ||
        !_verified ||
        widget.phase != RequestPhase.reviewing) {
      return;
    }
    _successNotified = true;
    unawaited(HapticFeedback.successNotification());
  }

  void _exitStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        mounted &&
        !_background &&
        _exiting &&
        _verified &&
        widget.phase == RequestPhase.reviewing) {
      setState(_mountReview);
    }
  }

  void _mountReview() {
    _exiting = false;
    _verifyingOverlay = false;
    _showReview = true;
    if (_reduced) {
      _entry.value = 1;
    } else {
      _entry.forward(from: 0);
    }
  }

  void _entryStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (mounted) {
        setState(() {
          _background = true;
          _reset();
        });
      }
    } else if (state == AppLifecycleState.resumed && mounted) {
      setState(() => _background = false);
    }
  }

  ScanCompletionVisual _visual() => ScanCompletionVisual(
    owner: _owner,
    received: _received,
    verifyingOverlay: _verifyingOverlay,
    backdropProgress: _verifyingOverlay ? 1 : 0,
    strokeWidth: 5,
    pulse: _reduced ? null : _pulse,
    backdrop: _reduced ? null : _backdrop,
    onProgressComplete: _progressComplete,
  );

  late final _exitOpacity = ReverseAnimation(_exit);
  late final _entryOpacity = _entry.drive(
    CurveTween(curve: Curves.easeOutCubic),
  );

  @override
  Widget build(BuildContext context) {
    if (_background) {
      return ColoredBox(color: Theme.of(context).scaffoldBackgroundColor);
    }
    if (_owner == null && widget.phase != RequestPhase.verifying) {
      return widget.contentBuilder(true);
    }
    return ColoredBox(
      key: const ValueKey('scan-completion-ground'),
      color: Theme.of(context).scaffoldBackgroundColor,
      child: AnimatedBuilder(
        animation: Listenable.merge([_exit, _entry]),
        child: _showReview
            ? widget.contentBuilder(approvalReady)
            : widget.scanBuilder(_visual()),
        builder: (context, content) {
          final incoming = Curves.easeOutCubic.transform(_entry.value);
          return Stack(
            fit: StackFit.expand,
            children: [
              // Keep this exact scan ancestry through exit. Reparenting
              // the completed ring would restart its own progress animation.
              if (!_showReview)
                Transform.scale(
                  scale: 1 - .03 * _exit.value,
                  child: FadeTransition(opacity: _exitOpacity, child: content),
                ),
              if (_showReview)
                ExcludeSemantics(
                  excluding: _entry.value == 0,
                  child: Transform.translate(
                    offset: Offset(0, 24 * (1 - incoming)),
                    child: FadeTransition(
                      opacity: _entryOpacity,
                      child: content,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _epoch++;
    _verificationTimer?.cancel();
    _pulse.dispose();
    _backdrop.dispose();
    _exit.dispose();
    _entry.dispose();
    super.dispose();
  }
}
