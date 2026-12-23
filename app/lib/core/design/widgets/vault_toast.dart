import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../native/native_client.dart';
import '../../native/toast_timing_client.dart';
import '../theme/design_tokens.dart' show VaultMotion;
import '../theme/theme.dart';
import '../theme/vault_icons.dart';
import '../accessibility/vault_semantic_ids.dart';
import 'vault_toast_notice.dart';

part 'vault_toast_anchor.dart';
part 'vault_toast_navigation.dart';

/// Publishes fixed catalog copy in the current wallet's single toast host.
VoidCallback? showVaultToast(BuildContext context, Enum code) =>
    context.mounted && (ModalRoute.isCurrentOf(context) ?? true)
    ? _ToastScope.maybeOf(context)?.show(code)
    : null;

class VaultToastHost extends StatefulWidget {
  const VaultToastHost({
    super.key,
    required this.child,
    this.enabled = true,
    this.nativeCovered = false,
    this.contextToken,
    this.timingClient = const PlatformToastTimingClient(),
  });

  final Widget child;
  final bool enabled;
  final bool nativeCovered;
  final Object? contextToken;
  final ToastTimingClient timingClient;

  static NavigatorObserver? observerOf(BuildContext context) =>
      _ToastScope.maybeOf(context)?._navigation;

  @override
  State<VaultToastHost> createState() => _VaultToastHostState();
}

class _ToastEntry {
  _ToastEntry(this.notice, this.route, this.contextToken);
  final VaultToastNotice notice;
  final Route<dynamic>? route;
  final Object? contextToken;
}

class _VaultToastHostState extends State<VaultToastHost>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _ToastNavigation _navigation = _ToastNavigation(_routeChanged);
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: VaultMotion.toastEnter,
    reverseDuration: VaultMotion.disclosure,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _motion,
    curve: VaultMotion.easeOut,
    reverseCurve: VaultMotion.easeOut.flipped,
  );
  final _anchors =
      <
        Object,
        ({
          Route<dynamic>? route,
          VaultToastEdge edge,
          RenderBox box,
          Rect bounds,
        })
      >{};
  _ToastEntry? _pending;
  _ToastEntry? _visible;
  Timer? _timer;
  bool _leaving = false;
  bool _scheduled = false;
  bool _resumed = true;
  bool _parentCurrent = true;
  Route<dynamic>? _parentRoute;

  Route<dynamic>? get _route => _navigation.current ?? _parentRoute;
  bool get _modal =>
      !_parentCurrent || (_route != null && _route is! PageRoute);
  bool get _canPaint =>
      widget.enabled && !widget.nativeCovered && _resumed && !_modal;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _resumed =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _parentRoute = ModalRoute.of(context);
    _parentCurrent = ModalRoute.isCurrentOf(context) ?? true;
    if (!_parentCurrent) _clear();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant VaultToastHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.contextToken != oldWidget.contextToken ||
        (!widget.enabled && !widget.nativeCovered) ||
        (widget.nativeCovered && !oldWidget.nativeCovered)) {
      _clear();
    }
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed) {
      _retireVisible();
      if (!widget.nativeCovered) _pending = null;
    }
    _changed();
    _schedule();
  }

  void _routeChanged() {
    _clear();
    _changed();
  }

  VoidCallback? show(Enum code) {
    final notice = VaultToastNotice.fromCode(code);
    if (notice == null || _modal || (!_resumed && !widget.nativeCovered)) {
      return null;
    }
    if (!widget.enabled && !widget.nativeCovered) return null;
    final entry = _ToastEntry(notice, _route, widget.contextToken);
    _pending = entry;
    _schedule();
    return () {
      if (identical(_pending, entry)) _pending = null;
      if (identical(_visible, entry)) _hide(entry);
    };
  }

  void _schedule() {
    if (_scheduled || !mounted) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final next = _pending;
      if (next == null) return;
      if (next.route != _route ||
          next.contextToken != widget.contextToken ||
          _modal) {
        _pending = null;
        return;
      }
      if (!_canPaint) {
        if (!widget.nativeCovered) _pending = null;
        return;
      }
      _pending = null;
      _timer?.cancel();
      _visible = next;
      _leaving = false;
      final reduced = VaultMotion.reduced(context);
      _motion.duration = reduced ? VaultMotion.quick : VaultMotion.toastEnter;
      _motion.reverseDuration = reduced
          ? VaultMotion.quick
          : VaultMotion.disclosure;
      setState(() {});
      unawaited(_enter(next));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _enter(_ToastEntry entry) async {
    try {
      await _motion.forward().orCancel;
      Duration duration;
      try {
        duration = await widget.timingClient.recommendedDuration();
      } on NativeFailure {
        duration = vaultToastDuration;
      }
      if (!mounted || !identical(_visible, entry) || _leaving || !_canPaint) {
        return;
      }
      _timer = Timer(
        duration < vaultToastDuration ? vaultToastDuration : duration,
        () => _hide(entry),
      );
    } on TickerCanceled {
      // Replaced, dismissed or retired with its presentation context.
    }
  }

  void _hide(_ToastEntry entry) {
    if (!mounted || !identical(_visible, entry) || _leaving) return;
    _timer?.cancel();
    _leaving = true;
    unawaited(() async {
      try {
        await _motion.reverse().orCancel;
        if (mounted && identical(_visible, entry) && _leaving) {
          setState(() => _visible = null);
        }
      } on TickerCanceled {
        // A replacement resumes from the current animation progress.
      }
    }());
  }

  void _retireVisible() {
    _timer?.cancel();
    _visible = null;
    _leaving = false;
    _motion.stop(canceled: true);
    _motion.value = 0;
  }

  void _clear() {
    _pending = null;
    _retireVisible();
  }

  void _changed() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void setAnchor(
    Object token,
    Route<dynamic>? route,
    VaultToastEdge edge,
    RenderBox box,
  ) {
    final host = context.findRenderObject();
    if (host is! RenderBox || !host.attached) return;
    final bounds = MatrixUtils.transformRect(
      box.getTransformTo(host),
      Offset.zero & box.size,
    );
    final previous = _anchors[token];
    _anchors[token] = (route: route, edge: edge, box: box, bounds: bounds);
    if (_visible != null &&
        (previous?.route != route ||
            previous?.edge != edge ||
            previous?.bounds != bounds)) {
      _changed();
    }
  }

  void removeAnchor(Object token) {
    if (_anchors.remove(token) != null && _visible != null) _changed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _curve.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ToastScope(
    state: this,
    child: LayoutBuilder(
      builder: (context, bounds) {
        final media = MediaQuery.of(context);
        var top = math.max(32.0, media.padding.top + 8);
        var bottom = bounds.maxHeight - media.padding.bottom;
        var rightInset = 16.0;
        final host = this.context.findRenderObject();
        if (host is RenderBox && host.attached) {
          for (final anchor in _anchors.values) {
            final box = anchor.box;
            if (anchor.route != _route || !box.attached || !box.hasSize) {
              continue;
            }
            final rect = MatrixUtils.transformRect(
              box.getTransformTo(host),
              Offset.zero & box.size,
            );
            switch (anchor.edge) {
              case VaultToastEdge.header:
                top = math.max(top, rect.bottom + 8);
              case VaultToastEdge.dock:
                bottom = math.min(bottom, rect.top - 8);
              case VaultToastEdge.topRight:
                // Float over the avatar while keeping Settings tappable.
                if (rect.bottom > top) {
                  top = math.max(top, rect.top - 12);
                  rightInset = math.max(
                    rightInset,
                    bounds.maxWidth - media.padding.right - rect.left + 8,
                  );
                }
            }
          }
        }
        // Use the free space on the left when centering beside Settings
        // would leave too little room for enlarged words.
        final fontSize = media.textScaler.scale(16);
        final centeredWidth =
            bounds.maxWidth - media.padding.horizontal - 2 * rightInset;
        const iconAndPadding = 20.0 + 8 + 2 * 12;
        final leftInset = centeredWidth - iconAndPadding >= 11 * fontSize
            ? rightInset
            : 16.0;
        final lineHeight = fontSize * 22 / 16;
        final availableLines = ((bottom - top - 16) / lineHeight).floor();
        final lines = rightInset > 16
            ? availableLines
            : math.min(2, availableLines);
        final entry = _canPaint && lines > 0 && bottom - top >= 44
            ? _visible
            : null;
        return Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (entry != null)
              Positioned(
                top: top,
                left: media.padding.left + leftInset,
                right: media.padding.right + rightInset,
                child: ClipRect(
                  child: SlideTransition(
                    position: _curve.drive(
                      Tween(
                        begin: VaultMotion.reduced(context)
                            ? Offset.zero
                            : const Offset(0, -1),
                        end: Offset.zero,
                      ),
                    ),
                    child: FadeTransition(
                      opacity: _curve,
                      alwaysIncludeSemantics: true,
                      child: Center(
                        heightFactor: 1,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: 420,
                            minHeight: 44,
                          ),
                          child: Semantics(
                            key: ValueKey(entry),
                            identifier: VaultSemanticIds.toast,
                            liveRegion: true,
                            container: true,
                            excludeSemantics: true,
                            label: entry.notice.text,
                            onDismiss: () => _hide(entry),
                            child: GestureDetector(
                              excludeFromSemantics: true,
                              onTap: () => _hide(entry),
                              child: Material(
                                key: const ValueKey('vault-toast-card'),
                                color: entry.notice.tone == VaultToastTone.error
                                    ? context.colors.danger
                                    : context.colors.ink,
                                borderRadius: BorderRadius.circular(12),
                                clipBehavior: Clip.antiAlias,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        entry.notice.tone ==
                                                VaultToastTone.error
                                            ? VaultIcons.warnFill
                                            : VaultIcons.okFill,
                                        size: 20,
                                        color: context.colors.canvas,
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          entry.notice.text,
                                          maxLines: lines,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.type.callout.copyWith(
                                            color: context.colors.canvas,
                                            fontWeight:
                                                entry.notice.tone ==
                                                    VaultToastTone.error
                                                ? FontWeight.w400
                                                : FontWeight.w500,
                                          ),
                                        ),
                                      ),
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
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _ToastScope extends InheritedWidget {
  const _ToastScope({required this.state, required super.child});
  final _VaultToastHostState state;
  static _VaultToastHostState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ToastScope>()?.state;
  @override
  bool updateShouldNotify(_ToastScope oldWidget) => state != oldWidget.state;
}
