import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'design_tokens.dart';

class HoldToApprove extends StatefulWidget {
  const HoldToApprove({
    super.key,
    required this.binding,
    required this.onCompleted,
    this.duration = const Duration(milliseconds: 1200),
  });

  final String binding;
  final VoidCallback onCompleted;
  final Duration duration;

  @override
  State<HoldToApprove> createState() => _HoldToApproveState();
}

class _HoldToApproveState extends State<HoldToApprove>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _progress;
  final _focusNode = FocusNode(debugLabel: 'Hold to sign');
  Timer? _completionTimer;
  int? _pointer;
  Offset? _pointerOrigin;
  LogicalKeyboardKey? _heldKey;
  bool _holding = false;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _progress = AnimationController(
      vsync: this,
      duration: widget.duration,
      animationBehavior: AnimationBehavior.preserve,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_holding &&
        (!(ModalRoute.isCurrentOf(context) ?? true) ||
            !TickerMode.valuesOf(context).enabled)) {
      _cancelIntent(notify: false);
    }
  }

  @override
  void didUpdateWidget(HoldToApprove oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.binding != widget.binding) {
      _cancelIntent(resetProgress: false, notify: false);
      _completed = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_completed) _progress.value = 0;
      });
    }
    if (oldWidget.duration != widget.duration) {
      _progress.duration = widget.duration;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancelIntent();
  }

  @override
  void deactivate() {
    _cancelIntent(resetProgress: false, notify: false);
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _completionTimer?.cancel();
    _progress.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _completeIntent() {
    if (_completed || !mounted) return;
    if (!(ModalRoute.isCurrentOf(context) ?? true) ||
        !TickerMode.valuesOf(context).enabled) {
      _cancelIntent();
      return;
    }
    _completionTimer?.cancel();
    _completed = true;
    _pointer = null;
    _pointerOrigin = null;
    _heldKey = null;
    _holding = false;
    _progress
      ..stop()
      ..value = 1;
    setState(() {});
    widget.onCompleted();
  }

  void _startIntent() {
    if (_completed || _holding) return;
    _holding = true;
    setState(() {});
    _progress.forward(from: 0);
    _completionTimer = Timer(widget.duration, _completeIntent);
  }

  void _cancelIntent({bool resetProgress = true, bool notify = true}) {
    final hadIntent =
        _holding ||
        _pointer != null ||
        _pointerOrigin != null ||
        _heldKey != null ||
        _completionTimer != null;
    _completionTimer?.cancel();
    _completionTimer = null;
    _pointer = null;
    _pointerOrigin = null;
    _heldKey = null;
    _holding = false;
    if (!mounted) return;
    if (!_completed) {
      _progress.stop();
      if (resetProgress && _progress.value != 0) _progress.value = 0;
    }
    if (notify && mounted && hadIntent) setState(() {});
  }

  void _completeAccessibleIntent() {
    if (_completed) return;
    _completeIntent();
  }

  bool _isActivationKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.space ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter;

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      if (_heldKey != null && event.logicalKey != _heldKey) {
        _cancelIntent();
        return KeyEventResult.handled;
      }
      if (!_isActivationKey(event.logicalKey)) return KeyEventResult.ignored;
      if (_heldKey == null) {
        _heldKey = event.logicalKey;
        _startIntent();
      }
    } else if (event is KeyUpEvent) {
      if (event.logicalKey == _heldKey && !_completed) _cancelIntent();
    } else if (!_isActivationKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_completed || event.buttons != kPrimaryButton) return;
    if (_pointer != null) {
      _cancelIntent();
      return;
    }
    _focusNode.requestFocus();
    _pointer = event.pointer;
    _pointerOrigin = event.position;
    _startIntent();
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_pointer != event.pointer || _completed) return;
    final origin = _pointerOrigin;
    if (origin == null || (event.position - origin).distance >= kTouchSlop) {
      _cancelIntent();
      return;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      _cancelIntent();
      return;
    }
    final local = box.globalToLocal(event.position);
    if (!(Offset.zero & box.size).contains(local)) _cancelIntent();
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (_pointer != event.pointer) return;
    if (!_completed) _cancelIntent();
  }

  /// Mirrors how [Text] resolves its style so both copies share one layout;
  /// a [RichText] keeps the visible label a single findable [Text].
  Widget _overlayLabel(BuildContext context, String labelText) {
    final defaults = DefaultTextStyle.of(context);
    var style = defaults.style.merge(
      HazeType.action.copyWith(color: context.onSeal),
    );
    if (MediaQuery.boldTextOf(context)) {
      style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    return RichText(
      key: const ValueKey('hold-to-approve-progress-label'),
      text: TextSpan(text: labelText, style: style),
      textAlign: TextAlign.center,
      textDirection: Directionality.of(context),
      softWrap: defaults.softWrap,
      overflow: defaults.overflow,
      maxLines: defaults.maxLines,
      textScaler: MediaQuery.textScalerOf(context),
      textWidthBasis: defaults.textWidthBasis,
      textHeightBehavior:
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    );
  }

  Widget _label(Widget text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    child: Center(heightFactor: 1, child: text),
  );

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Hold to sign',
    hint: 'Hold for 1.2 seconds. Assistive technology can activate directly.',
    onTap: _completeAccessibleIntent,
    child: ExcludeSemantics(
      child: Focus(
        focusNode: _focusNode,
        onFocusChange: (focused) {
          if (!focused) _cancelIntent();
          if (mounted) setState(() {});
        },
        onKeyEvent: _handleKey,
        child: MouseRegion(
          onExit: (_) => _cancelIntent(),
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _handlePointerDown,
            onPointerMove: _handlePointerMove,
            onPointerUp: _handlePointerUp,
            onPointerCancel: (_) => _cancelIntent(),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final label = TextPainter(
                  text: const TextSpan(
                    text: 'Release to cancel',
                    style: HazeType.action,
                  ),
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout(maxWidth: math.max(0, constraints.maxWidth - 40));
                final height = math.max(HazeSizing.action, label.height + 32);
                label.dispose();
                final labelText = _holding
                    ? 'Release to cancel'
                    : 'Hold to sign';
                return AnimatedBuilder(
                  animation: _progress,
                  builder: (context, _) => Container(
                    key: const ValueKey('hold-to-approve-control'),
                    constraints: BoxConstraints(minHeight: height),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: BorderRadius.circular(HazeRadii.control),
                      boxShadow:
                          _focusNode.hasFocus &&
                              FocusManager.instance.highlightMode ==
                                  FocusHighlightMode.traditional
                          ? [
                              BoxShadow(
                                color: Theme.of(context).colorScheme.onSurface,
                                spreadRadius: 4,
                              ),
                              BoxShadow(
                                color: Theme.of(context)
                                    .scaffoldBackgroundColor,
                                spreadRadius: 2,
                              ),
                            ]
                          : const [],
                    ),
                    padding: const EdgeInsets.all(4),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        HazeRadii.control - 4,
                      ),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                key: const ValueKey('hold-to-approve-progress'),
                                widthFactor: _progress.value,
                                heightFactor: 1,
                                child: ColoredBox(color: context.seal),
                              ),
                            ),
                          ),
                          _label(
                            Text(
                              labelText,
                              textAlign: TextAlign.center,
                              style: HazeType.action.copyWith(
                                color: Theme.of(context).colorScheme.onPrimary,
                              ),
                            ),
                          ),
                          // The same label again, laid out identically and
                          // clipped to the seal fill so it stays legible on it.
                          ClipRect(
                            key: const ValueKey(
                              'hold-to-approve-progress-label-clip',
                            ),
                            clipper: _ProgressClipper(_progress.value),
                            child: _label(_overlayLabel(context, labelText)),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}

/// Clips from the leading physical edge to the current progress, matching the
/// fill, which always grows from the left.
class _ProgressClipper extends CustomClipper<Rect> {
  const _ProgressClipper(this.progress);
  final double progress;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * progress.clamp(0.0, 1.0), size.height);

  @override
  bool shouldReclip(_ProgressClipper oldClipper) =>
      oldClipper.progress != progress;
}
