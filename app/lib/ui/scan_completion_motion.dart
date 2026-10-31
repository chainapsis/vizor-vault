import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'design_tokens.dart';
import 'request_controller.dart' show RequestPhase;

/// Ephemeral presentation of one selected scan, never native admission state.
class ScanCompletionVisual {
  const ScanCompletionVisual({
    required this.owner,
    required this.received,
    required this.verifyingOverlay,
    required this.checkVisible,
    required this.checkScale,
    required this.checkStrokeProgress,
    required this.backdropProgress,
    required this.strokeWidth,
    required this.onProgressComplete,
  });
  final (String, String)? owner;
  final bool received, verifyingOverlay, checkVisible;
  final double checkScale, checkStrokeProgress, backdropProgress, strokeWidth;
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
  late final AnimationController _circle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  )..addStatusListener(_circleStatus);
  late final AnimationController _check = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  )..addStatusListener(_checkStatus);
  late final AnimationController _exit = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  )..addStatusListener(_exitStatus);
  late final AnimationController _entry = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addStatusListener(_entryStatus);
  Timer? _verificationTimer, _holdTimer;
  (String, String)? _owner;
  Object? _verifiedIdentity;
  int _epoch = 0;
  bool _reduced = false;
  bool _background = false;
  bool _received = false, _ringComplete = false, _pulseComplete = false;
  bool _verified = false, _checkVisible = false, _showReview = false;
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
    _reduced = HazeMotion.reduced(context);
    if (_reduced && !wasReduced && _owner != null) {
      _pulse.stop();
      _circle.stop();
      _check.stop();
      _backdrop.stop();
      if (_ringComplete) _pulseComplete = true;
      if (_exiting) {
        _exit.stop();
        _mountReview();
      } else if (_showReview) {
        _entry.value = 1;
      } else if (_checkVisible) {
        _holdTimer?.cancel();
        _afterCheckPaint();
      }
    }
    _tryShowCheck();
  }

  @override
  void didUpdateWidget(covariant RequestScanCompletion oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _reset() {
    _epoch++;
    _verificationTimer?.cancel();
    _holdTimer?.cancel();
    _verificationTimer = _holdTimer = null;
    _pulse.stop();
    _circle.stop();
    _check.stop();
    _backdrop.stop();
    _exit.stop();
    _entry.stop();
    _pulse.value = _circle.value = _check.value = _backdrop.value =
        _exit.value = _entry.value = 0;
    _successNotified = false;
    _owner = null;
    _verifiedIdentity = null;
    _received = _ringComplete = _pulseComplete = _verified = false;
    _checkVisible = _showReview = _exiting = _verifyingOverlay = false;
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
      _tryShowCheck();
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
        _tryShowCheck();
      } else {
        _pulse.forward(from: 0);
      }
    });
  }

  void _pulseStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    setState(() {
      _pulseComplete = true;
      _tryShowCheck();
    });
  }

  void _tryShowCheck() {
    if (_background ||
        !_verified ||
        !_pulseComplete ||
        _checkVisible ||
        _showReview ||
        widget.phase != RequestPhase.reviewing) {
      return;
    }
    _checkVisible = true;
    _verifyingOverlay = false;
    if (_reduced) {
      _afterCheckPaint();
    } else {
      _backdrop.forward();
      _circle.forward(from: 0);
    }
  }

  void _circleStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed ||
        !mounted ||
        _background ||
        _reduced ||
        !_checkVisible ||
        !_verified ||
        widget.phase != RequestPhase.reviewing) {
      return;
    }
    _notifySuccess();
    _check.forward(from: 0);
  }

  void _notifySuccess() {
    if (_successNotified ||
        !mounted ||
        _background ||
        _owner == null ||
        !_verified ||
        !_checkVisible ||
        widget.phase != RequestPhase.reviewing) {
      return;
    }
    _successNotified = true;
    unawaited(HapticFeedback.successNotification());
  }

  void _checkStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted || _reduced) return;
    final epoch = _epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          epoch != _epoch ||
          _background ||
          _reduced ||
          _exiting ||
          !_checkVisible ||
          !_verified ||
          _showReview) {
        return;
      }
      // Hold the fully painted check; a delayed frame cannot skip it.
      _holdTimer = Timer(const Duration(milliseconds: 300), () {
        if (mounted &&
            epoch == _epoch &&
            !_background &&
            _verified &&
            widget.phase == RequestPhase.reviewing) {
          setState(_finishCheck);
        }
      });
    });
  }

  void _afterCheckPaint() {
    final epoch = _epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          epoch == _epoch &&
          !_background &&
          _checkVisible &&
          _verified) {
        _notifySuccess();
        setState(_finishCheck);
      }
    });
  }

  void _finishCheck() {
    if (_showReview || _exiting) return;
    if (_reduced) {
      _mountReview();
    } else {
      _exiting = true;
      _exit.forward(from: 0);
    }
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
    checkVisible: _checkVisible,
    checkScale: _reduced
        ? 1
        : .6 + .4 * Curves.easeOutBack.transform(_circle.value),
    checkStrokeProgress: _reduced ? 1 : _check.value,
    backdropProgress: _reduced
        ? (_verifyingOverlay || _checkVisible ? 1 : 0)
        : _backdrop.value,
    strokeWidth: _reduced ? 5 : 5 + 2 * math.sin(math.pi * _pulse.value),
    onProgressComplete: _progressComplete,
  );

  Widget _scan() => AnimatedBuilder(
    animation: Listenable.merge([_pulse, _circle, _check, _backdrop]),
    builder: (context, _) => widget.scanBuilder(_visual()),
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
        child: _showReview ? widget.contentBuilder(approvalReady) : null,
        builder: (context, review) {
          final incoming = Curves.easeOutCubic.transform(_entry.value);
          return Stack(
            fit: StackFit.expand,
            children: [
              // Keep this exact scan ancestry through hold and exit. Reparenting
              // the completed ring would restart its own progress animation.
              if (!_showReview)
                Transform.scale(
                  scale: 1 - .03 * _exit.value,
                  child: Opacity(opacity: 1 - _exit.value, child: _scan()),
                ),
              if (_showReview)
                ExcludeSemantics(
                  excluding: _entry.value == 0,
                  child: Transform.translate(
                    offset: Offset(0, 24 * (1 - incoming)),
                    child: Opacity(opacity: incoming, child: review),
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
    _holdTimer?.cancel();
    _pulse.dispose();
    _circle.dispose();
    _check.dispose();
    _backdrop.dispose();
    _exit.dispose();
    _entry.dispose();
    super.dispose();
  }
}
