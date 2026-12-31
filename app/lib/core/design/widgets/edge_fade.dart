import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Fades scrolling content out where it meets something that stays put: under
/// a top bar or header, and above a dock of actions. Without it, content is
/// cut along a hard line as it scrolls away.
///
/// The content itself is masked, so nothing is painted over what lies behind.
/// The optional mode leaves content untouched when it fits its viewport.
class EdgeFade extends StatefulWidget {
  /// Always fades. For areas that are expected to scroll.
  const EdgeFade({
    super.key,
    this.top = true,
    this.bottom = true,
    this.topExtent = topHeight,
    this.bottomExtent = bottomHeight,
    required this.child,
  }) : whenScrollable = false;

  /// Fades only while the content is longer than its space. For screens that
  /// fit on most phones and scroll only on a short one or with large text:
  /// while they fit, nothing is masked and nothing is paid for.
  const EdgeFade.whenScrollable({
    super.key,
    this.top = true,
    this.bottom = true,
    this.topExtent = topHeight,
    this.bottomExtent = bottomHeight,
    required this.child,
  }) : whenScrollable = true;

  /// Fade under whatever sits above (a top bar, a header).
  final bool top;

  /// Fade above whatever sits below (a dock of actions).
  final bool bottom;

  /// How deep the top fade runs. Content at rest starts below it: give the
  /// scrolling area at least this much padding at the top. A screen whose
  /// content scrolls up under a bar passes the bar's whole depth, so the
  /// fade runs from the very top of the screen.
  final double topExtent;

  /// How deep the bottom fade runs.
  final double bottomExtent;

  final bool whenScrollable;
  final Widget child;

  /// The usual depths, where nothing sits over the scrolling area.
  static const double topHeight = 16;
  static const double bottomHeight = 32;

  @override
  State<EdgeFade> createState() => _EdgeFadeState();
}

class _EdgeFadeState extends State<EdgeFade> {
  // A restored scroll position is already visible on the first paint.
  // Metrics arrive after layout, one frame too late to mask that edge.
  late bool _scrolls = switch (PageStorage.maybeOf(context)
      ?.readState(context)) {
    final double offset => offset > 0,
    _ => false,
  };

  bool _onMetrics(ScrollMetricsNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    final scrolls = notification.metrics.maxScrollExtent > 0;
    if (scrolls != _scrolls) setState(() => _scrolls = scrolls);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final top = widget.top;
    final bottom = widget.bottom;
    if (!top && !bottom) return widget.child;
    if (widget.whenScrollable) {
      final watched = NotificationListener<ScrollMetricsNotification>(
        onNotification: _onMetrics,
        child: widget.child,
      );
      // The same place in the tree either way, so the content keeps its
      // state when the mask comes and goes.
      return _Mask(
        top: top && _scrolls ? widget.topExtent : 0,
        bottom: bottom && _scrolls ? widget.bottomExtent : 0,
        child: watched,
      );
    }
    return _Mask(
      top: top ? widget.topExtent : 0,
      bottom: bottom ? widget.bottomExtent : 0,
      child: widget.child,
    );
  }
}

class _Mask extends StatelessWidget {
  const _Mask({required this.top, required this.bottom, required this.child});

  /// How deep each fade runs; 0 for none.
  final double top;
  final double bottom;
  final Widget child;

  static const Color _solid = Color(0xFFFFFFFF);

  /// How many steps each fade is drawn in. A straight ramp shows a line
  /// where it starts and where it ends; an eased one, drawn in steps, has
  /// no edge to see.
  static const int _steps = 12;

  /// A fade deeper than this runs under a bar, and is weighted (below).
  static const double _deep = 48;

  /// How much shows, [t] of the way in from the edge: nothing at the edge,
  /// everything at the far end, level at both.
  ///
  /// A deep fade is weighted towards its far end: what scrolls up under a
  /// bar is half gone as it reaches the bar's buttons and all but gone by
  /// the status bar, so it never sits readable behind either.
  static double _shown(double t, {required bool deep}) {
    if (t <= 0) return 0;
    final weighted = deep ? math.pow(t, 2.2).toDouble() : t;
    return weighted * weighted * (3 - 2 * weighted);
  }

  @override
  Widget build(BuildContext context) {
    final on = top > 0 || bottom > 0;
    return ShaderMask(
      // Off, it draws the child untouched and makes no layer of its own.
      blendMode: on ? BlendMode.dstIn : BlendMode.dst,
      shaderCallback: (rect) {
        // Too short to hold both fades: leave it alone.
        if (!on || rect.height <= top + bottom) {
          return const LinearGradient(colors: [_solid, _solid])
              .createShader(rect);
        }
        final colors = <Color>[];
        final stops = <double>[];
        if (top > 0) {
          for (var i = 0; i <= _steps; i++) {
            final t = i / _steps;
            colors.add(_solid.withValues(alpha: _shown(t, deep: top > _deep)));
            stops.add(t * top / rect.height);
          }
        } else {
          colors.add(_solid);
          stops.add(0);
        }
        if (bottom > 0) {
          for (var i = 0; i <= _steps; i++) {
            final t = i / _steps;
            colors.add(
              _solid.withValues(alpha: _shown(1 - t, deep: bottom > _deep)),
            );
            stops.add(1 - (1 - t) * bottom / rect.height);
          }
        } else {
          colors.add(_solid);
          stops.add(1);
        }
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
          stops: stops,
        ).createShader(rect);
      },
      child: child,
    );
  }
}
