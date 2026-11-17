import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'design_tokens.dart';
import 'vault_icon.dart';

const double _iosBackEdgeWidth = 20;
const double _iosBackVelocity = 700;

/// Adds iOS-style edge-back admission to state-based pages.
///
/// The recognizer joins the arena only for pointers inside the leading 20 px,
/// so controls and horizontal drags elsewhere keep their normal ownership.
/// The state-based pager has no interactive previous-route surface. Committing
/// on release reuses its transition without retaining an extra subtree.
class VaultIosEdgeBack extends StatefulWidget {
  const VaultIosEdgeBack({
    super.key,
    required this.enabled,
    required this.onBack,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onBack;
  final Widget child;

  @override
  State<VaultIosEdgeBack> createState() => _VaultIosEdgeBackState();
}

class _VaultIosEdgeBackState extends State<VaultIosEdgeBack> {
  double _distance = 0;
  double _width = 0;

  bool _canStart() {
    if (!widget.enabled || Theme.of(context).platform != TargetPlatform.iOS) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    return focusContext == null ||
        (focusContext.widget is! EditableText &&
            focusContext.findAncestorWidgetOfExactType<EditableText>() == null);
  }

  void _start(DragStartDetails _) => _distance = 0;

  void _update(DragUpdateDetails details) {
    _distance += details.primaryDelta ?? 0;
  }

  void _end(DragEndDetails details) {
    final commit =
        _distance >= _width / 3 ||
        (details.primaryVelocity ?? 0) >= _iosBackVelocity;
    _distance = 0;
    if (commit && _canStart()) widget.onBack();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _width = constraints.maxWidth;
      return RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          _EdgeHorizontalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                _EdgeHorizontalDragGestureRecognizer
              >(
                () => _EdgeHorizontalDragGestureRecognizer(
                  debugOwner: this,
                  canStart: _canStart,
                ),
                (recognizer) => recognizer
                  ..canStart = _canStart
                  ..onStart = _start
                  ..onUpdate = _update
                  ..onEnd = _end
                  ..onCancel = () => _distance = 0,
              ),
        },
        child: widget.child,
      );
    },
  );
}

class _EdgeHorizontalDragGestureRecognizer
    extends HorizontalDragGestureRecognizer {
  _EdgeHorizontalDragGestureRecognizer({
    required this.canStart,
    super.debugOwner,
  }) {
    dragStartBehavior = DragStartBehavior.down;
  }

  bool Function() canStart;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.localPosition.dx <= _iosBackEdgeWidth &&
      canStart() &&
      super.isPointerAllowed(event);
}

/// Only ordinary pages may survive as a disabled, fading outgoing subtree.
/// Private pages and cameras keep no outgoing copy or raster snapshot.
class VaultPageTransition extends StatefulWidget {
  const VaultPageTransition({
    super.key,
    required this.identity,
    required this.child,
    required this.retainOutgoing,
    this.animate = true,
    this.reverse = false,
    this.entryOffset,
    this.animateFrom,
    this.instant = false,
  });

  final Object identity;
  final Widget child;
  final bool retainOutgoing;
  final bool animate, reverse;
  final Offset? entryOffset;
  final Object? animateFrom;

  /// A card over the ordinary page owns its own motion; switching either to or
  /// from that page must not animate a duplicate backdrop or a platform view.
  final bool instant;

  /// A camera may mount after its incoming frame has settled in the foreground.
  static bool entryCompleteOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PageEntryScope>()?.complete ??
      true;

  @override
  State<VaultPageTransition> createState() => _VaultPageTransitionState();
}

class _VaultPageTransitionState extends State<VaultPageTransition>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(
    vsync: this,
    duration: VaultMotion.page,
    value: 1,
  )..addStatusListener(_status);
  Object? _outgoingIdentity;
  Widget? _outgoing;
  double _outgoingStart = 1, _incomingStart = 0;
  Offset _offsetStart = Offset.zero;
  bool _reduced = false;
  bool _active = true;
  bool _specificEntry = false;
  bool get _animateIncoming => widget.animate || _specificEntry;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _active = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = VaultMotion.reduced(context);
    if (_reduced) _finish();
  }

  @override
  void didUpdateWidget(covariant VaultPageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity == widget.identity) return;
    if (oldWidget.instant || widget.instant) {
      _specificEntry = false;
      _finish();
      return;
    }
    final p = VaultMotion.enter.transform(_animation.value);
    final reusingOutgoing = widget.identity == _outgoingIdentity;
    final previousOutgoingOpacity = _outgoingStart * (1 - p);
    final previousIncomingOpacity = oldWidget.animate || _specificEntry
        ? _incomingStart + (1 - _incomingStart) * p
        : 1.0;
    _outgoing = oldWidget.retainOutgoing && !_reduced && _active
        ? oldWidget.child
        : null;
    _outgoingIdentity = _outgoing == null ? null : oldWidget.identity;
    _outgoingStart = previousIncomingOpacity;
    _incomingStart = reusingOutgoing ? previousOutgoingOpacity : 0;
    _specificEntry =
        widget.animateFrom != null && oldWidget.identity == widget.animateFrom;
    _offsetStart = reusingOutgoing
        ? Offset.zero
        : _specificEntry
        ? widget.entryOffset ?? Offset.zero
        : Offset(widget.reverse ? -24 : 24, 0);
    if (!_reduced && _active && (_animateIncoming || _outgoing != null)) {
      _animation.forward(from: 0);
    } else {
      _finish();
    }
  }

  void _status(AnimationStatus status) {
    if (status == AnimationStatus.completed && _outgoing != null && mounted) {
      setState(() {
        _outgoing = null;
        _outgoingIdentity = null;
      });
    }
  }

  void _finish() {
    _outgoing = null;
    _outgoingIdentity = null;
    _animation.stop();
    _animation.value = 1;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _active = state == AppLifecycleState.resumed;
      if (!_active) _finish();
    });
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (!mounted) return;
    _reduced = VaultMotion.reduced(context);
    if (_reduced) setState(_finish);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _animation
      ..removeStatusListener(_status)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _animation,
    builder: (context, _) {
      final p = VaultMotion.enter.transform(_animation.value);
      return Stack(
        fit: StackFit.expand,
        children: [
          if (_outgoing case final outgoing?)
            _PageFrame(
              key: ValueKey<Object>(_outgoingIdentity!),
              active: false,
              opacity: _outgoingStart * (1 - p),
              child: _PageEntryScope(complete: false, child: outgoing),
            ),
          _PageFrame(
            key: ValueKey(widget.identity),
            active: true,
            opacity: _animateIncoming
                ? _incomingStart + (1 - _incomingStart) * p
                : 1,
            offset: _animateIncoming ? _offsetStart * (1 - p) : Offset.zero,
            child: _PageEntryScope(
              complete:
                  (!_animateIncoming ||
                      _animation.value == _animation.upperBound) &&
                  _active,
              child: widget.child,
            ),
          ),
        ],
      );
    },
  );
}

class _PageEntryScope extends InheritedWidget {
  const _PageEntryScope({required this.complete, required super.child});

  final bool complete;

  @override
  bool updateShouldNotify(_PageEntryScope oldWidget) =>
      complete != oldWidget.complete;
}

class _PageFrame extends StatelessWidget {
  const _PageFrame({
    super.key,
    required this.active,
    required this.opacity,
    required this.child,
    this.offset = Offset.zero,
  });

  final bool active;
  final double opacity;
  final Offset offset;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !active,
    child: ExcludeSemantics(
      excluding: !active,
      child: ExcludeFocus(
        excluding: !active,
        child: Opacity(
          opacity: opacity.clamp(0, 1),
          alwaysIncludeSemantics: true,
          child: Transform.translate(offset: offset, child: child),
        ),
      ),
    ),
  );
}

/// Home and Settings keep their existing mounted state like IndexedStack.
/// This ordinary-page component must not contain private routes or cameras.
class VaultSectionStack extends StatefulWidget {
  const VaultSectionStack({
    super.key,
    required this.index,
    required this.children,
  });
  final int index;
  final List<Widget> children;
  @override
  State<VaultSectionStack> createState() => _VaultSectionStackState();
}

class _VaultSectionStackState extends State<VaultSectionStack>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(
    vsync: this,
    duration: VaultMotion.page,
    value: 1,
  );
  int? _from;
  bool _reduced = false;
  bool _active = true;
  double _fromStart = 1, _toStart = 0, _offsetStart = 24;
  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _active = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = VaultMotion.reduced(context);
    if (_reduced) _animation.value = 1;
  }

  @override
  void didUpdateWidget(covariant VaultSectionStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      final p = VaultMotion.enter.transform(_animation.value);
      final returning = widget.index == _from;
      final returnOpacity = returning ? _fromStart * (1 - p) : 0.0;
      _fromStart = _toStart + (1 - _toStart) * p;
      _toStart = returnOpacity;
      _offsetStart = returning
          ? 0
          : (oldWidget.index > widget.index ? -24 : 24);
      _from = oldWidget.index;
      if (_reduced || !_active) {
        _animation.value = 1;
      } else {
        _animation.forward(from: 0);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) {
      _animation.stop();
      _animation.value = 1;
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (!mounted) return;
    _reduced = VaultMotion.reduced(context);
    if (_reduced) {
      _animation.stop();
      _animation.value = 1;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _animation,
    builder: (context, _) {
      final p = VaultMotion.enter.transform(_animation.value);
      return Stack(
        fit: StackFit.expand,
        children: [
          for (final (i, child) in widget.children.indexed)
            Offstage(
              key: ValueKey(i),
              offstage: i != widget.index && (i != _from || p == 1),
              child: _PageFrame(
                active: i == widget.index,
                opacity: i == widget.index
                    ? _toStart + (1 - _toStart) * p
                    : i == _from
                    ? _fromStart * (1 - p)
                    : 0,
                offset: Offset(
                  i == widget.index ? _offsetStart * (1 - p) : 0,
                  0,
                ),
                child: child,
              ),
            ),
        ],
      );
    },
  );
}

/// A changed body enters without retaining its previous content or scroll view.
class VaultBodyReveal extends StatefulWidget {
  const VaultBodyReveal({
    super.key,
    required this.identity,
    required this.child,
  });
  final Object identity;
  final Widget child;
  @override
  State<VaultBodyReveal> createState() => _VaultBodyRevealState();
}

class _VaultBodyRevealState extends State<VaultBodyReveal>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(
    vsync: this,
    duration: VaultMotion.feedback,
    value: 1,
  );
  bool get _allowed =>
      !VaultMotion.reduced(context) &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_allowed) {
      _animation.stop();
      _animation.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant VaultBodyReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity != widget.identity) {
      if (_allowed) {
        _animation.forward(from: 0);
      } else {
        _animation.stop();
        _animation.value = 1;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _animation.stop();
      _animation.value = 1;
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted && VaultMotion.reduced(context)) {
      _animation.stop();
      _animation.value = 1;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _animation.drive(CurveTween(curve: VaultMotion.enter)),
    alwaysIncludeSemantics: true,
    child: widget.child,
  );
}

/// Indicator-only delay: callers reserve geometry and start work immediately.
class VaultDelayedIndicator extends StatefulWidget {
  const VaultDelayedIndicator({
    super.key,
    required this.child,
    this.reducedChild,
  });
  final Widget child;
  final Widget? reducedChild;
  @override
  State<VaultDelayedIndicator> createState() => _VaultDelayedIndicatorState();
}

class _VaultDelayedIndicatorState extends State<VaultDelayedIndicator>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _visible = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer(VaultMotion.loadingDelay, () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => !_visible
      ? const SizedBox.expand()
      : VaultMotion.reduced(context)
      ? widget.reducedChild ?? const VaultIcon(VaultGlyph.hourglass)
      : widget.child;
}
