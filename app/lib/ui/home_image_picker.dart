import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../data/home_art.dart';
import 'copy/screen_copy.dart';
import 'copy/shell_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'home_art_controller.dart';
import 'scroll_affordance.dart';
import 'task_components.dart';
import 'vault_icon.dart';

/// A draft carousel of the actual read-only Home supplied by its owner.
class HomeImagePicker extends StatefulWidget {
  const HomeImagePicker({
    super.key,
    required this.controller,
    required this.previewBuilder,
  });

  final HomeArtController controller;
  final Widget Function(BuildContext, HomeArt) previewBuilder;

  @override
  State<HomeImagePicker> createState() => _HomeImagePickerState();
}

class _HomeImagePickerState extends State<HomeImagePicker> {
  static const _centreScale = .64, _neighbourScale = .55, _gap = 16.0;
  PageController? _pages;
  double? _pageWidth;
  late HomeArt _draft;
  late int _contextVersion;
  bool _browsed = false,
      _saving = false,
      _saveFailed = false,
      _finished = false;
  bool _loadAttempted = false;
  int? _swipeOrigin;
  bool get _sameContext =>
      widget.controller.allowed &&
      _contextVersion == widget.controller.contextVersion;

  @override
  void initState() {
    super.initState();
    _draft = widget.controller.value;
    _contextVersion = widget.controller.contextVersion;
    widget.controller.addListener(_changed);
    _scheduleLoad();
  }

  void _scheduleLoad() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _loadAttempted = true);
      if (!widget.controller.loaded) unawaited(widget.controller.load());
    });
  }

  @override
  void didUpdateWidget(HomeImagePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _browsed = false;
      _loadAttempted = false;
      _draft = widget.controller.value;
      _contextVersion = widget.controller.contextVersion;
      _scheduleLoad();
    }
  }

  void _changed() {
    if (!mounted) return;
    if (!_browsed &&
        widget.controller.loaded &&
        _draft != widget.controller.value) {
      _draft = widget.controller.value;
      if (_pages?.hasClients ?? false) _pages!.jumpToPage(_draft.index);
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _pages?.dispose();
    super.dispose();
  }

  void _goTo(int index) {
    if (widget.controller.busy || _saving || _finished) return;
    _browsed = true;
    if (HazeMotion.reduced(context)) {
      _pages!.jumpToPage(index);
    } else {
      unawaited(
        _pages!.animateToPage(
          index,
          duration: HazeMotion.page,
          curve: HazeMotion.enter,
        ),
      );
    }
  }

  Future<void> _save() async {
    if (!_sameContext || _saving || widget.controller.busy || _finished) return;
    final route = ModalRoute.of(context);
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    final success = await widget.controller.select(_draft);
    if (!mounted) return;
    if (success) {
      setState(() {
        _saving = false;
        _finished = true;
      });
      // PopScope must observe the acknowledged write before the route exits.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && route?.isCurrent == true) Navigator.of(context).pop();
      });
    } else {
      setState(() {
        _saving = false;
        _saveFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final reduced = HazeMotion.reduced(context);
    final theme = Theme.of(context);
    final busy = widget.controller.busy;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: const Text(ScreenCopy.homeImage),
          leading: IconButton(
            key: const ValueKey('home-image-back'),
            tooltip: ScreenCopy.back,
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            icon: const VaultIcon(VaultGlyph.back, size: 22),
          ),
        ),
        body: ScrollAffordance(
          builder: (scroll) => SingleChildScrollView(
            controller: scroll,
            padding: const EdgeInsets.only(top: 8, bottom: 24),
            child: Column(
              children: [
                LayoutBuilder(
                  builder: (context, bounds) {
                    final viewport = media.size;
                    final pageWidth =
                        viewport.width * (_centreScale + _neighbourScale) / 2 +
                        _gap;
                    if (_pages == null || _pageWidth != bounds.maxWidth) {
                      final previous = _pages;
                      _pages = PageController(
                        initialPage: _draft.index,
                        viewportFraction: pageWidth / bounds.maxWidth,
                      );
                      _pageWidth = bounds.maxWidth;
                      if (previous != null) {
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => previous.dispose(),
                        );
                      }
                    }
                    return SizedBox(
                      key: const ValueKey('home-image-carousel'),
                      height: viewport.height * _centreScale,
                      child: NotificationListener<ScrollNotification>(
                        onNotification: (notification) {
                          if (notification.depth == 0 &&
                              notification.metrics.axis == Axis.horizontal) {
                            if (notification is ScrollStartNotification) {
                              _swipeOrigin =
                                  (_pages!.page ?? _draft.index.toDouble())
                                      .round();
                            } else if (notification is ScrollEndNotification) {
                              _swipeOrigin = null;
                            }
                          }
                          return false;
                        },
                        child: PageView.builder(
                          controller: _pages,
                          clipBehavior: Clip.none,
                          allowImplicitScrolling: true,
                          pageSnapping: false,
                          scrollBehavior: const VaultScrollBehavior().copyWith(
                            overscroll: false,
                          ),
                          physics: busy || _finished
                              ? const NeverScrollableScrollPhysics()
                              : _HomePagePhysics(
                                  origin: () => _swipeOrigin,
                                  reduced: reduced,
                                ),
                          itemCount: HomeArt.values.length,
                          onPageChanged: (index) => setState(() {
                            _browsed = true;
                            _draft = HomeArt.values[index];
                            _saveFailed = false;
                          }),
                          itemBuilder: (context, index) {
                            final art = HomeArt.values[index];
                            return AnimatedBuilder(
                              animation: _pages!,
                              child: ExcludeFocus(
                                child: IgnorePointer(
                                  child: ExcludeSemantics(
                                    child: MediaQuery(
                                      data: media,
                                      child: SizedBox(
                                        width: viewport.width,
                                        height: viewport.height,
                                        child: Builder(
                                          builder: (context) => widget
                                              .previewBuilder(context, art),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              builder: (context, preview) {
                                final page =
                                    _pages!.hasClients &&
                                        _pages!.position.hasContentDimensions
                                    ? _pages!.page ?? _draft.index.toDouble()
                                    : _draft.index.toDouble();
                                final distance = (page - index).abs().clamp(
                                  0.0,
                                  1.0,
                                );
                                final proximity = reduced
                                    ? (index == _draft.index ? 0.0 : 1.0)
                                    : distance;
                                final scale =
                                    _centreScale -
                                    (_centreScale - _neighbourScale) *
                                        proximity;
                                return Semantics(
                                  label: ScreenCopy.homeArtPageLabel(
                                    ScreenCopy.homeArtNames[art.name]!,
                                    index + 1,
                                    HomeArt.values.length,
                                  ),
                                  button: true,
                                  selected:
                                      widget.controller.loaded &&
                                      widget.controller.value == art,
                                  enabled: !busy,
                                  onTap: busy ? null : () => _goTo(index),
                                  child: ExcludeSemantics(
                                    child: GestureDetector(
                                      onTap: busy ? null : () => _goTo(index),
                                      child: OverflowBox(
                                        minWidth: 0,
                                        maxWidth: viewport.width * _centreScale,
                                        minHeight: 0,
                                        maxHeight:
                                            viewport.height * _centreScale,
                                        child: Opacity(
                                          opacity: 1 - .45 * proximity,
                                          child: Container(
                                            key: ValueKey(
                                              'home-image-card-${art.name}',
                                            ),
                                            width: viewport.width * scale,
                                            height: viewport.height * scale,
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(24),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: Colors.black
                                                      .withValues(
                                                        alpha:
                                                            .12 +
                                                            .16 *
                                                                (1 - proximity),
                                                      ),
                                                  blurRadius: 28,
                                                  offset: const Offset(0, 10),
                                                ),
                                              ],
                                            ),
                                            child: Stack(
                                              children: [
                                                Positioned.fill(
                                                  child: ClipRRect(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          24,
                                                        ),
                                                    child: FittedBox(
                                                      child: preview,
                                                    ),
                                                  ),
                                                ),
                                                if (widget.controller.loaded &&
                                                    widget.controller.value ==
                                                        art)
                                                  Positioned(
                                                    top: 10,
                                                    right: 10,
                                                    child: Container(
                                                      key: ValueKey(
                                                        'home-image-applied-${art.name}',
                                                      ),
                                                      width: 26,
                                                      height: 26,
                                                      decoration:
                                                          const BoxDecoration(
                                                            color: Colors.white,
                                                            shape:
                                                                BoxShape.circle,
                                                          ),
                                                      alignment:
                                                          Alignment.center,
                                                      child: const VaultIcon(
                                                        VaultGlyph.check,
                                                        size: 16,
                                                        color: Color(
                                                          0xFF141818,
                                                        ),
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
                                );
                              },
                            );
                          },
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: ExcludeSemantics(
                    child: Text(
                      ScreenCopy.homeArtNames[_draft.name]!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 15,
                        height: 20 / 15,
                        fontWeight: FontWeight.w500,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                ExcludeSemantics(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final art in HomeArt.values)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2.5),
                          child: Container(
                            key: ValueKey('home-image-dot-${art.name}'),
                            width: art == _draft ? 18 : 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: art == _draft
                                  ? theme.colorScheme.onSurface
                                  : theme.brightness == Brightness.light
                                  ? const Color(0xFFD5D6D6)
                                  : theme.colorScheme.outline,
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_loadAttempted && !widget.controller.loaded && !busy)
                  TextButton(
                    onPressed: () => unawaited(widget.controller.load()),
                    child: const Text(ShellCopy.couldnTLoadTapToRetry),
                  ),
              ],
            ),
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_saveFailed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        ScreenCopy.homeImageSaveFailed,
                        style: TextStyle(color: theme.colorScheme.error),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: HazeButton(
                    key: const ValueKey('home-image-save'),
                    label: ScreenCopy.save,
                    onPressed:
                        busy || _finished || !_loadAttempted || !_sameContext
                        ? null
                        : () => unawaited(_save()),
                    loading: _saving,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Narrow carousel pages still advance at most one artwork per swipe.
/// Retains Flutter's page spring; only this gesture's reachable range is bounded.
class _HomePagePhysics extends PageScrollPhysics {
  const _HomePagePhysics({
    required this.origin,
    required this.reduced,
    super.parent,
  });
  final int? Function() origin;
  final bool reduced;

  @override
  _HomePagePhysics applyTo(ScrollPhysics? ancestor) => _HomePagePhysics(
    origin: origin,
    reduced: reduced,
    parent: buildParent(ancestor),
  );

  (double, double)? _bounds(ScrollMetrics metrics) {
    final start = origin();
    if (start == null || metrics is! PageMetrics) return null;
    final extent = metrics.viewportDimension * metrics.viewportFraction;
    return (
      ((start - 1) * extent).clamp(
        metrics.minScrollExtent,
        metrics.maxScrollExtent,
      ),
      ((start + 1) * extent).clamp(
        metrics.minScrollExtent,
        metrics.maxScrollExtent,
      ),
    );
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    final bounds = _bounds(position);
    if (bounds != null) {
      if (value < bounds.$1) return value - bounds.$1;
      if (value > bounds.$2) return value - bounds.$2;
    }
    return super.applyBoundaryConditions(position, value);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final simulation = super.createBallisticSimulation(position, velocity);
    final bounds = _bounds(position);
    if (reduced && position is PageMetrics && position.page != null) {
      var page = position.page!;
      final tolerance = toleranceFor(position);
      if (velocity < -tolerance.velocity) page -= .5;
      if (velocity > tolerance.velocity) page += .5;
      final target =
          (page.round() *
                  position.viewportDimension *
                  position.viewportFraction)
              .clamp(
                bounds?.$1 ?? position.minScrollExtent,
                bounds?.$2 ?? position.maxScrollExtent,
              );
      return (target - position.pixels).abs() < tolerance.distance
          ? null
          : _ImmediatePageSimulation(target);
    }
    return simulation == null || bounds == null
        ? simulation
        : ClampedSimulation(simulation, xMin: bounds.$1, xMax: bounds.$2);
  }
}

class _ImmediatePageSimulation extends Simulation {
  _ImmediatePageSimulation(this.target);
  final double target;
  @override
  double x(double time) => target;
  @override
  double dx(double time) => 0;
  @override
  bool isDone(double time) => true;
}
