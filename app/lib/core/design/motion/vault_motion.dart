import 'dart:async';

import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import '../widgets/secret_text_field.dart';
import 'reveal.dart';

const double _iosBackEdgeWidth = 20;
const double _iosBackDistance = 64;
const double _iosBackVelocity = 500;
const double _iosBackFlickDistance = 16;

/// Only explicitly pushed full pages expose the route below. Sheets, local QR
/// history and the wallet root retain their own dismissal policies.
class VaultBackPageRoute extends PageRouteBuilder<void> {
  VaultBackPageRoute({required super.pageBuilder})
    : super(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        allowSnapshotting: false,
        transitionsBuilder: (context, animation, _, child) =>
            _slide(context, 1 - animation.value, child),
      );

  // A partial route animation makes the previous OverlayEntry paint again.
  // Keep the route alive until its original, guarded Back action actually pops.
  void preview(double progress) {
    if (isActive) controller!.value = (1 - progress).clamp(.0001, 1.0);
  }
}

Widget _slide(BuildContext context, double progress, Widget child) =>
    FractionalTranslation(
      translation: Offset(
        Directionality.of(context) == TextDirection.rtl ? -progress : progress,
        0,
      ),
      child: AbsorbPointer(
        absorbing: progress > 0,
        child: DecoratedBox(
          decoration: BoxDecoration(
            boxShadow: progress > 0
                ? const [BoxShadow(color: Color(0x24000000), blurRadius: 16)]
                : null,
          ),
          child: child,
        ),
      ),
    );

/// Predictive back arrives outside hit testing. Honor covers above a Navigator.
class VaultBackGate extends InheritedWidget {
  const VaultBackGate({required this.blocked, required super.child, super.key});

  final bool blocked;
  static bool blockedOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultBackGate>()?.blocked ??
      false;

  @override
  bool updateShouldNotify(VaultBackGate oldWidget) =>
      blocked != oldWidget.blocked;
}

/// The shell supplies only public return surfaces. Pushed pages instead move
/// the entire route, including its frame, without capturing any pixels.
class VaultIosEdgeBack extends StatefulWidget {
  const VaultIosEdgeBack({
    super.key,
    required this.enabled,
    required this.onBack,
    required this.child,
    this.onSystemBack,
    this.canPop = false,
    this.identity,
    this.backdrop,
    this.sectionBack = false,
    this.dismissImmediately = false,
    this.canPreview,
  });

  final bool enabled;
  final VoidCallback onBack;
  final VoidCallback? onSystemBack;
  final bool canPop;
  final Object? identity;
  final WidgetBuilder? backdrop;
  final bool sectionBack;
  final bool dismissImmediately;
  final bool Function()? canPreview;
  final Widget child;

  @override
  State<VaultIosEdgeBack> createState() => _VaultIosEdgeBackState();
}

class _VaultIosEdgeBackState extends State<VaultIosEdgeBack>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _progress = AnimationController(vsync: this)
    ..addListener(_moveRoute);
  VaultBackPageRoute? _route;
  double _distance = 0;
  double _width = 0;
  bool _tracking = false;
  bool _landing = false;
  bool _blocked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _blocked =
        VaultBackGate.blockedOf(context) ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false;
    if ((_tracking || _committing || _progress.value > 0) &&
        (_blocked || VaultMotion.reduced(context))) {
      _detachRoute();
      _reset();
    }
  }

  bool _foreground = true;
  bool _committing = false;
  double get _direction =>
      Directionality.of(context) == TextDirection.rtl ? -1 : 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(VaultIosEdgeBack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        widget.identity != oldWidget.identity ||
        widget.sectionBack != oldWidget.sectionBack ||
        (widget.backdrop == null) != (oldWidget.backdrop == null)) {
      _detachRoute();
      _reset();
    }
  }

  // A fence can close while StepScaffold is building. Restore the ancestor
  // route after layout, without notifying its overlay during descendant build.
  void _detachRoute() {
    final route = _route;
    if (route == null) return;
    _route = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => route.preview(0));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _reset();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tracking = false;
    _detachRoute();
    _progress.dispose();
    super.dispose();
  }

  void _moveRoute() => _route?.preview(_progress.value);

  void _reset() {
    _tracking = _committing = false;
    _distance = 0;
    _progress.reset();
    _route = null;
  }

  bool get _current =>
      mounted &&
      _foreground &&
      !_blocked &&
      widget.enabled &&
      (ModalRoute.isCurrentOf(context) ?? true);

  bool get _editing {
    final focus = FocusManager.instance.primaryFocus?.context;
    return focus != null &&
        (focus.widget is VaultSecretTextField ||
            focus.findAncestorWidgetOfExactType<VaultSecretTextField>() !=
                null ||
            focus.widget is EditableText ||
            focus.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  bool _canStart() =>
      _current &&
      !_committing &&
      Theme.of(context).platform == TargetPlatform.iOS &&
      !_editing;

  bool get _canSlide {
    if (!_current ||
        widget.onSystemBack == null ||
        widget.canPreview?.call() == false ||
        VaultMotion.reduced(context)) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route == null || route.willHandlePopInternally) return false;
    return widget.backdrop != null ||
        widget.sectionBack ||
        route is VaultBackPageRoute;
  }

  void _begin(double progress) {
    _tracking = true;
    final route = ModalRoute.of(context);
    if (route is VaultBackPageRoute) _route = route;
    _progress.value = progress;
  }

  void _start(DragStartDetails _) {
    _distance = 0;
    if (_canStart() && _canSlide) _begin(0);
  }

  void _update(DragUpdateDetails details) {
    _distance += (details.primaryDelta ?? 0) * _direction;
    if (_tracking) _progress.value = (_distance / _width).clamp(0, 1);
  }

  void _end(DragEndDetails details) {
    final velocity = (details.primaryVelocity ?? 0) * _direction;
    final commit =
        velocity >= -100 &&
        (_distance >= _iosBackDistance ||
            (_distance >= _iosBackFlickDistance &&
                velocity >= _iosBackVelocity));
    _distance = 0;
    if (_tracking) {
      _settle(commit && _canStart());
    } else if (commit && _canStart()) {
      widget.onBack();
    }
  }

  void _cancel() {
    _distance = 0;
    if (_tracking) _settle(false);
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    if (!_canSlide ||
        _committing ||
        _tracking ||
        _editing ||
        Theme.of(context).platform != TargetPlatform.android ||
        View.of(context).viewInsets.bottom > 0) {
      return false;
    }
    _begin(event.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) {
    if (_tracking) _progress.value = event.progress;
  }

  @override
  void handleCancelBackGesture() => _cancel();

  @override
  void handleCommitBackGesture() {
    if (!_tracking || !_current) return;
    // Dispatch through the same root and nested PopScopes as system Back.
    unawaited(Navigator.of(context, rootNavigator: true).maybePop());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tracking) _cancel();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _systemBack() {
    if (_committing) return;
    if (_tracking) {
      if (Theme.of(context).platform == TargetPlatform.android) {
        _settle(true, system: true);
      }
      return;
    }
    if (_canSlide &&
        Theme.of(context).platform == TargetPlatform.android &&
        !_editing &&
        View.of(context).viewInsets.bottom == 0) {
      _begin(0);
      _settle(true, system: true);
    } else {
      widget.onSystemBack!();
    }
  }

  void _settle(bool commit, {bool system = false}) {
    _tracking = false;
    _committing = commit;
    // Private operations must conceal and release on commit, without waiting
    // for the remaining travel. Drag and cancellation are still interactive.
    if (commit && widget.dismissImmediately) {
      _finish(commit, system);
      return;
    }
    final remaining = commit ? 1 - _progress.value : _progress.value;
    _progress
        .animateTo(
          commit ? 1 : 0,
          duration: (commit ? VaultMotion.base : VaultMotion.quick) * remaining,
          curve: Curves.easeOutCubic,
        )
        .then((_) => _finish(commit, system));
  }

  void _finish(bool commit, bool system) {
    if (!mounted) return;
    _reset();
    if (!commit || !_current || (!system && !_canStart())) return;
    if (widget.identity != null) {
      // The destination is already visible. Skip its entry fade.
      setState(() => _landing = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _landing = false);
      });
    }
    (system ? widget.onSystemBack! : widget.onBack)();
  }

  bool _fromLeading(PointerEvent event) {
    final x = event.localPosition.dx;
    return (_direction > 0 ? x : _width - x) <= _iosBackEdgeWidth;
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.backdrop == null
        ? null
        : Builder(builder: widget.backdrop!);
    final child = LayoutBuilder(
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
                    ..gestureSettings = MediaQuery.gestureSettingsOf(context)
                    ..canStart = _canStart
                    ..fromLeading = _fromLeading
                    ..onStart = _start
                    ..onUpdate = _update
                    ..onEnd = _end
                    ..onCancel = _cancel,
                ),
          },
          child: widget.identity == null
              ? widget.child
              : _SectionBack(
                  progress: widget.sectionBack ? _progress : null,
                  child: AnimatedBuilder(
                    animation: _progress,
                    child: VaultRevealScope(
                      enabled: !_landing && VaultRevealScope.enabledOf(context),
                      child: widget.child,
                    ),
                    builder: (context, page) {
                      final value = widget.backdrop == null
                          ? 0.0
                          : _progress.value;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          if (value > 0)
                            ExcludeSemantics(
                              child: ExcludeFocus(
                                child: IgnorePointer(
                                  child: TickerMode(
                                    enabled: false,
                                    child: VaultRevealScope(
                                      enabled: false,
                                      child: preview!,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          _slide(context, value, page!),
                        ],
                      );
                    },
                  ),
                ),
        );
      },
    );
    if (widget.onSystemBack == null) return child;
    return PopScope(
      canPop: widget.canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _systemBack();
      },
      child: child,
    );
  }
}

class _SectionBack extends InheritedNotifier<Animation<double>> {
  const _SectionBack({
    required Animation<double>? progress,
    required super.child,
  }) : super(notifier: progress);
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
    this.animateInitial = false,
  });

  final Object identity;
  final Widget child;
  final bool animate;
  final bool instant;

  /// Pages with their own content reveal keep their viewport opaque.
  final bool fadePage;
  final bool animateInitial;

  /// A pushed settings body enters inside the stationary navigation bar.
  static bool? pushedBodyOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PageEntryScope>()?.pushedBody;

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
    _reveal =
        widget.animateInitial &&
        widget.animate &&
        !widget.instant &&
        _foreground;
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
      pushedBody: widget.animateInitial && !widget.fadePage
          ? _reveal && !VaultMotion.reduced(context)
          : null,
      child: ColoredBox(
        color: _reveal
            ? Theme.of(context).scaffoldBackgroundColor
            : Colors.transparent,
        // A fade policy change must not remount an otherwise retained page.
        child: Reveal(
          enabled:
              widget.fadePage &&
              _reveal &&
              !(widget.animateInitial && VaultMotion.reduced(context)),
          duration: widget.animateInitial
              ? VaultMotion.page
              : VaultMotion.entrance,
          offset: widget.animateInitial && widget.fadePage ? 12 : 0,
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
    required this.pushedBody,
    required super.child,
  });

  final bool foreground;
  final bool reveal;
  final bool? pushedBody;

  @override
  bool updateShouldNotify(_PageEntryScope oldWidget) =>
      foreground != oldWidget.foreground ||
      reveal != oldWidget.reveal ||
      pushedBody != oldWidget.pushedBody;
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
  Widget build(BuildContext context) {
    final progress =
        context
            .dependOnInheritedWidgetOfExactType<_SectionBack>()
            ?.notifier
            ?.value ??
        0;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final (i, child) in widget.children.indexed)
          Offstage(
            key: ValueKey(i),
            offstage: i != widget.index && !(i == 0 && progress > 0),
            child: IgnorePointer(
              ignoring: i != widget.index,
              child: TickerMode(
                enabled: i == widget.index,
                child: ExcludeFocus(
                  excluding: i != widget.index,
                  child: ExcludeSemantics(
                    excluding: i != widget.index,
                    child: _slide(
                      context,
                      i == widget.index ? progress : 0,
                      Reveal(
                        enabled:
                            widget.fadePage &&
                            _changedSection &&
                            i == widget.index,
                        offset: 0,
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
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
