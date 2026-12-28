import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';
import '../theme/tokens.dart';
import 'vault_logo.dart';

enum VaultWindowMode { compact, centered, sideBySide, stacked }

/// Read once at the full window, before SafeArea or Scaffold consumes insets.
/// Frames are in window coordinates and include the existing page gutters.
/// Keep one task subtree. A missing companion frame means single-column flow.
class VaultWindowLayout {
  const VaultWindowLayout._(
    this.mode,
    this.primary, {
    this.companion,
    this.unusedPane,
  });

  final VaultWindowMode mode;
  final Rect primary;
  final Rect? companion;
  final Rect? unusedPane;

  /// Minima are measured content widths and full heights including controls
  /// at the current text scale. Omit [companionMinimum] for single-owner tasks.
  static VaultWindowLayout of(
    BuildContext context, {
    required Size primaryMinimum,
    double maxWidth = VaultSizing.contentWidth,
    Size? companionMinimum,
  }) {
    final size = MediaQuery.sizeOf(context);
    final edges = MediaQuery.viewPaddingOf(context);
    final ime = MediaQuery.viewInsetsOf(context);
    final padding = MediaQuery.paddingOf(context);
    double inset(double safe, double covered, double remaining) =>
        math.max(math.max(safe, covered), remaining);
    final window = Rect.fromLTRB(
      inset(edges.left, ime.left, padding.left),
      inset(edges.top, ime.top, padding.top),
      size.width - inset(edges.right, ime.right, padding.right),
      size.height - inset(edges.bottom, ime.bottom, padding.bottom),
    );
    var areas = <Rect>[if (!window.isEmpty) window];
    var regions = areas;
    var separated = false;
    final cutouts = <Rect>[];
    final features = MediaQuery.displayFeaturesOf(context).toList()
      ..sort(_compareFeatures);
    for (final feature in features) {
      if (feature.type == ui.DisplayFeatureType.fold &&
          feature.state == ui.DisplayFeatureState.postureFlat &&
          feature.bounds.isEmpty) {
        continue;
      }
      final vertical = _vertical(window, feature);
      areas = [
        for (final area in areas) ..._partition(area, feature.bounds, vertical),
      ];
      if (feature.type == ui.DisplayFeatureType.cutout) {
        cutouts.add(feature.bounds);
      } else {
        final bounds = feature.bounds;
        final spansWindow = vertical
            ? bounds.top <= window.top && bounds.bottom >= window.bottom
            : bounds.left <= window.left && bounds.right >= window.right;
        if (regions.length == 1 &&
            areas.length == 2 &&
            spansWindow &&
            (feature.type == ui.DisplayFeatureType.hinge ||
                (feature.type == ui.DisplayFeatureType.fold &&
                    feature.state ==
                        ui.DisplayFeatureState.postureHalfOpened))) {
          separated = true;
        }
        regions = areas;
      }
    }

    if (companionMinimum != null && areas.isNotEmpty && areas.length <= 2) {
      final first = areas.first;
      final last = areas.last;
      final stacked = first.bottom <= last.top;
      final width = stacked
          ? math.min(first.width, last.width)
          : areas.length == 1
          ? first.width
          : first.width + last.width;
      if (width >= 840) {
        final (a, b) = _pair(first, last, stacked);
        if (_fits(a, primaryMinimum) && _fits(b, companionMinimum)) {
          return VaultWindowLayout._(
            stacked ? VaultWindowMode.stacked : VaultWindowMode.sideBySide,
            a,
            companion: b,
          );
        }
      }
    }

    bool fitsTask(Rect r) => _fits(r, primaryMinimum, split: false);
    Rect constrain(Rect area) => _center(area, maxWidth);
    var frames = areas.map(constrain);
    if (cutouts.isNotEmpty && !frames.any(fitsTask)) {
      // These alternatives can overlap. Only the single task may use one.
      frames = _clearAlternatives(regions, cutouts).map(constrain);
    }
    if (frames.isEmpty) {
      return const VaultWindowLayout._(VaultWindowMode.compact, Rect.zero);
    }
    final fitting = frames.where(fitsTask);
    final best = (fitting.isEmpty ? frames : fitting).reduce(_prefer);
    // Only physical regions count. Cutout slices and wide gutters are not panes.
    Rect? unused;
    if (separated && regions.length == 2) {
      final other = regions.first.overlaps(best) ? regions.last : regions.first;
      final mark = Rect.fromCenter(
        center: other.center,
        width: LogoSize.xl.points,
        height: LogoSize.xl.points,
      );
      if (other.shortestSide >= mark.width + 2 * VaultSpace.md &&
          !cutouts.any(mark.overlaps)) {
        unused = other;
      }
    }
    return VaultWindowLayout._(
      best.width < 600 ? VaultWindowMode.compact : VaultWindowMode.centered,
      best,
      unusedPane: unused,
    );
  }

  // Start inside each true separator region. Every retained rectangle
  // avoids all preceding cuts. Deduplicate equal slices in insertion order.
  static Set<Rect> _clearAlternatives(List<Rect> regions, List<Rect> cuts) {
    var clear = regions.toSet();
    for (final cut in cuts) {
      clear = {
        for (final area in clear)
          for (final vertical in const [false, true])
            ..._partition(area, cut, vertical),
      };
    }
    return clear;
  }

  static Rect _prefer(Rect a, Rect b) {
    final area = (a.width * a.height).compareTo(b.width * b.height);
    if (area != 0) return area > 0 ? a : b;
    if (a.top != b.top) return a.top < b.top ? a : b;
    if (a.left != b.left) return a.left < b.left ? a : b;
    return a.width >= b.width ? a : b;
  }

  static Rect _center(
    Rect area, [
    double maxWidth = VaultSizing.contentWidth,
  ]) => Rect.fromCenter(
    center: area.center,
    width: math.min(area.width, maxWidth),
    height: area.height,
  );

  static bool _fits(Rect frame, Size minimum, {bool split = true}) {
    final width = frame.width - 2 * VaultSpace.page;
    return minimum.width.isFinite &&
        minimum.width > 0 &&
        minimum.height.isFinite &&
        minimum.height > 0 &&
        width >= minimum.width &&
        (!split || width >= 360) &&
        frame.height >= minimum.height;
  }

  static (Rect, Rect) _pair(Rect a, Rect b, bool stacked) {
    // Count an existing physical gap toward the 24-point gutter.
    if (stacked) {
      final pad = math.max(0.0, VaultSpace.lg - (b.top - a.bottom)) / 2;
      return (
        _center(Rect.fromLTRB(a.left, a.top, a.right, a.bottom - pad)),
        _center(Rect.fromLTRB(b.left, b.top + pad, b.right, b.bottom)),
      );
    }
    final edge = a == b ? a.center.dx : a.right;
    final start = a == b ? edge : b.left;
    final pad = math.max(0.0, VaultSpace.lg - (start - edge)) / 2;
    return (
      _center(Rect.fromLTRB(a.left, a.top, edge - pad, a.bottom)),
      _center(Rect.fromLTRB(start + pad, b.top, b.right, b.bottom)),
    );
  }

  // Resolve separators first. Use the same geometric order even if the
  // platform reports multiple obstructions in a different order on resize.
  static int _compareFeatures(ui.DisplayFeature a, ui.DisplayFeature b) {
    final aCutout = a.type == ui.DisplayFeatureType.cutout;
    final bCutout = b.type == ui.DisplayFeatureType.cutout;
    if (aCutout != bCutout) return aCutout ? 1 : -1;
    final x = a.bounds;
    final y = b.bounds;
    for (final (u, v) in [
      (x.top, y.top),
      (x.left, y.left),
      (x.bottom, y.bottom),
      (x.right, y.right),
    ]) {
      if (u != v) return u.compareTo(v);
    }
    return 0;
  }

  // Look at the original window edge, never a fragment clipped by a hinge.
  // Even a narrow, tall notch on the top edge leaves a full-width row below.
  static bool _vertical(Rect window, ui.DisplayFeature feature) {
    final cut = window.intersect(feature.bounds);
    if (feature.type == ui.DisplayFeatureType.cutout) {
      final side = cut.left == window.left || cut.right == window.right;
      final end = cut.top == window.top || cut.bottom == window.bottom;
      if (side != end) return side;
    }
    return feature.bounds.height > feature.bounds.width;
  }

  // A half-open crease may have zero thickness.
  static Iterable<Rect> _partition(
    Rect area,
    Rect bounds,
    bool vertical,
  ) sync* {
    final cut = area.intersect(bounds);
    if (cut.width < 0 ||
        cut.height < 0 ||
        (cut.width == 0 && cut.height == 0) ||
        (cut.width == 0 && (cut.left == area.left || cut.left == area.right)) ||
        (cut.height == 0 && (cut.top == area.top || cut.top == area.bottom))) {
      yield area;
      return;
    }
    final before = vertical
        ? Rect.fromLTRB(area.left, area.top, cut.left, area.bottom)
        : Rect.fromLTRB(area.left, area.top, area.right, cut.top);
    final after = vertical
        ? Rect.fromLTRB(cut.right, area.top, area.right, area.bottom)
        : Rect.fromLTRB(area.left, cut.bottom, area.right, area.bottom);
    if (!before.isEmpty) yield before;
    if (!after.isEmpty) yield after;
  }
}

/// Minimum space for a compact task before the window is split into panes.
abstract final class VaultTaskMinimum {
  static const width = 272.0;
  static const bar = 52.0;
  static const dock = 74.0;
  static const barAndDock = bar + dock;
  static const barAndTwoActions =
      barAndDock + VaultSizing.primaryAction + VaultSpace.sm;
  static const extraAction = VaultSizing.primaryAction + VaultSpace.sm;

  static Size withoutDock(BuildContext context, double contentHeight) =>
      withContent(context, contentHeight, fixedHeight: bar);

  /// Scale the visible content as a single unit, leaving controls and gaps fixed.
  static Size withContent(
    BuildContext context,
    double contentHeight, {
    double fixedHeight = barAndDock,
  }) => Size(
    width,
    fixedHeight + MediaQuery.textScalerOf(context).scale(contentHeight),
  );
}

/// Confine a single scaffold to one clear region without replacing its state.
/// Place inside the route so window-wide overlays retain the full MediaQuery.
class VaultTaskFrame extends StatelessWidget {
  const VaultTaskFrame({
    super.key,
    required this.minimum,
    required this.backgroundColor,
    required this.child,
  });

  final Size minimum;
  final Color backgroundColor;
  final Widget child;

  // The scanner keeps a dark canvas even in the light theme.
  Color get _markColor {
    final colors = backgroundColor.computeLuminance() < .5
        ? VaultColors.dark
        : VaultColors.light;
    return colors.inkSecondary.withValues(alpha: .28);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final window = media.size;
    final layout = VaultWindowLayout.of(context, primaryMinimum: minimum);
    final frame = layout.primary;
    // Return the vertical system strips to StepScaffold only where this
    // segment touches them. Its bar, IME resize and platform-specific dock
    // then apply the original insets exactly once. Side insets are consumed.
    final bottom = math.max(
      media.viewInsets.bottom,
      math.max(media.padding.bottom, media.viewPadding.bottom),
    );
    final atTop = (frame.top - media.padding.top).abs() < 1e-6;
    final atBottom = (frame.bottom - (window.height - bottom)).abs() < 1e-6;
    final rect = Rect.fromLTRB(
      frame.left,
      atTop ? 0 : frame.top,
      frame.right,
      atBottom ? window.height : frame.bottom,
    );
    EdgeInsets local(EdgeInsets edges) => EdgeInsets.only(
      top: atTop ? edges.top : 0,
      bottom: atBottom ? edges.bottom : 0,
    );

    // A fully occluded window has no interactive or semantic target. Keep
    // the existing element offstage with finite layout constraints.
    final hidden = frame.isEmpty;
    final bounds = hidden ? const Rect.fromLTWH(0, 0, 320, 568) : rect;
    final pane = media.copyWith(
      size: bounds.size,
      padding: hidden ? EdgeInsets.zero : local(media.padding),
      viewPadding: hidden ? EdgeInsets.zero : local(media.viewPadding),
      viewInsets: hidden ? EdgeInsets.zero : local(media.viewInsets),
      displayFeatures: const [],
    );
    return ColoredBox(
      color: backgroundColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fromRect(
            rect: bounds,
            child: ClipRect(
              child: ExcludeFocus(
                excluding: hidden,
                child: Offstage(
                  offstage: hidden,
                  child: MediaQuery(data: pane, child: child),
                ),
              ),
            ),
          ),
          if (layout.unusedPane case final unused?)
            Positioned.fromRect(
              rect: unused,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: Center(
                    child: VaultMark.solid(
                      size: LogoSize.xl,
                      color: _markColor,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
