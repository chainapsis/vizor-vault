import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import 'reveal.dart';
import '../widgets/vault_icon.dart';

const double _iosBackEdgeWidth = 20;
const double _iosBackDistance = 64;
const double _iosBackVelocity = 500;
const double _iosBackFlickDistance = 16;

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
  double get _direction =>
      Directionality.of(context) == TextDirection.rtl ? -1 : 1;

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
    _distance += (details.primaryDelta ?? 0) * _direction;
  }

  void _end(DragEndDetails details) {
    final velocity = (details.primaryVelocity ?? 0) * _direction;
    final commit =
        velocity >= -100 &&
        (_distance >= _iosBackDistance ||
            (_distance >= _iosBackFlickDistance &&
                velocity >= _iosBackVelocity));
    _distance = 0;
    if (commit && _canStart()) widget.onBack();
  }

  bool _fromLeading(PointerEvent event) {
    final x = event.localPosition.dx;
    return (_direction > 0 ? x : _width - x) <= _iosBackEdgeWidth;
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
                  fromLeading: _fromLeading,
                ),
                (recognizer) => recognizer
                  ..canStart = _canStart
                  ..fromLeading = _fromLeading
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
    required this.fromLeading,
    super.debugOwner,
  }) {
    dragStartBehavior = DragStartBehavior.down;
  }

  bool Function() canStart;
  bool Function(PointerEvent) fromLeading;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      fromLeading(event) && canStart() && super.isPointerAllowed(event);

  @override
  void handleEvent(PointerEvent event) {
    // Flutter ends an accepted drag on pointer cancellation too. Clear its
    // intent before that callback can mistake a system interruption for Back.
    if (event is PointerCancelEvent) onCancel?.call();
    super.handleEvent(event);
  }
}

/// Cuts to a new page without keeping the previous subtree alive. The
/// incoming reveal is paint only. It never gates native work or frame ACKs.
class VaultPageTransition extends StatefulWidget {
  const VaultPageTransition({
    super.key,
    required this.identity,
    required this.child,
    this.animate = true,
    this.instant = false,
    this.fadePage = true,
  });

  final Object identity;
  final Widget child;
  final bool animate;
  final bool instant;

  /// Pages with their own content reveal keep their viewport opaque.
  final bool fadePage;

  static bool entryCompleteOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_PageEntryScope>()
          ?.foreground ??
      true;

  @override
  State<VaultPageTransition> createState() => _VaultPageTransitionState();
}

class _VaultPageTransitionState extends State<VaultPageTransition>
    with WidgetsBindingObserver {
  bool _foreground = true;
  bool _reveal = false;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(VaultPageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.identity != oldWidget.identity) {
      _reveal =
          _foreground &&
          widget.animate &&
          !widget.instant &&
          !oldWidget.instant;
    } else if (widget.instant) {
      _reveal = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _foreground = state == AppLifecycleState.resumed;
      if (!_foreground) _reveal = false;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: ValueKey(widget.identity),
    child: _PageEntryScope(
      foreground: _foreground,
      reveal: _reveal,
      child: ColoredBox(
        color: _reveal
            ? Theme.of(context).scaffoldBackgroundColor
            : Colors.transparent,
        // A fade policy change must not remount an otherwise retained page.
        child: Reveal(
          enabled: widget.fadePage && _reveal,
          offset: 0,
          child: widget.child,
        ),
      ),
    ),
  );
}

class _PageEntryScope extends InheritedWidget {
  const _PageEntryScope({
    required this.foreground,
    required this.reveal,
    required super.child,
  });

  final bool foreground;
  final bool reveal;

  @override
  bool updateShouldNotify(_PageEntryScope oldWidget) =>
      foreground != oldWidget.foreground || reveal != oldWidget.reveal;
}

/// Shared layouts stagger their reading regions on an ordinary route entry.
class VaultEntryRegion extends StatelessWidget {
  const VaultEntryRegion({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) => Reveal(
    index: index,
    enabled:
        context.dependOnInheritedWidgetOfExactType<_PageEntryScope>()?.reveal ??
        false,
    child: child,
  );
}

/// Keeps Home and Settings mounted like IndexedStack. Only the selected
/// branch paints, receives input or participates in accessibility.
class VaultSectionStack extends StatefulWidget {
  const VaultSectionStack({
    super.key,
    required this.index,
    required this.children,
    this.fadePage = true,
  });
  final int index;
  final List<Widget> children;

  /// Pages with persistent navigation chrome reveal their own content.
  final bool fadePage;

  @override
  State<VaultSectionStack> createState() => _VaultSectionStackState();
}

class _VaultSectionStackState extends State<VaultSectionStack> {
  bool _changedSection = false;

  @override
  void didUpdateWidget(VaultSectionStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) _changedSection = true;
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      for (final (i, child) in widget.children.indexed)
        Offstage(
          key: ValueKey(i),
          offstage: i != widget.index,
          child: TickerMode(
            enabled: i == widget.index,
            child: ExcludeFocus(
              excluding: i != widget.index,
              // A scanner return remounts the shell over the already visible
              // Home. Only an actual section switch needs an entrance fade.
              child: Reveal(
                enabled:
                    widget.fadePage && _changedSection && i == widget.index,
                offset: 0,
                child: child,
              ),
            ),
          ),
        ),
    ],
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
      VaultRevealScope.enabledOf(context) &&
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
