import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'action_dock.dart';
import '../theme/app_theme.dart';
import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import '../haptics.dart';
import '../motion/swap.dart';
import '../theme/theme.dart';
import 'vault_icon.dart';
import 'metal_knob.dart';
import 'step_scaffold.dart' show Dock;

enum ApprovalTone { signing, neutral, destructive }

/// A one-use approval control bound to the review identified by [binding].
///
/// Pointer approval must begin on the knob and finish at the far end of the
/// track. Keyboard and assistive-technology activation use the same current
/// binding and exactly-once completion path.
class SlideToApprove extends StatefulWidget {
  @visibleForTesting
  static bool debugDisableShimmer = false;

  const SlideToApprove({
    super.key,
    required this.binding,
    required this.onCompleted,
    this.enabled = true,
    this.onProgressChanged,
    this.label = ScreenCopy.slideToSign,
    this.compactLabel,
    this.presentationLabel,
    this.tone = ApprovalTone.signing,
    this.semanticsIdentifier,
    this.foundationAppearance = false,
    this.currentReviewAppearance = false,
  });

  final String binding;
  final VoidCallback onCompleted;
  final bool enabled;
  final String label;

  /// Optional compact visual caption; [label] always remains the semantic intent.
  final String? compactLabel;
  final String? presentationLabel;
  final ApprovalTone tone;
  final ValueChanged<double>? onProgressChanged;
  final String? semanticsIdentifier;

  /// Uses the shared review palette with the same approval admission.
  final bool foundationAppearance;

  /// Retains the current native-review paint within the shared review palette.
  final bool currentReviewAppearance;

  @override
  State<SlideToApprove> createState() => _SlideToApproveState();
}

class _SlideToApproveState extends State<SlideToApprove>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _completionThreshold = 0.95;
  bool get _designedFoundation =>
      widget.foundationAppearance && !widget.currentReviewAppearance;
  double get _knobDiameter => _designedFoundation
      ? 64
      : widget.foundationAppearance
      ? 56
      : VaultSizing.slider - 8;
  double get _knobInset => _designedFoundation ? 0 : 4;
  static const _knobHitSlop = 8.0;
  static const _verticalToleranceInTrackHeights = 1.5;

  final _focusNode = FocusNode(debugLabel: 'Slide to sign');
  final _trackKey = GlobalKey();
  final Set<int> _downPointers = <int>{};
  late final AnimationController _position;
  late final AnimationController _settlement;
  int? _activePointer;
  double _dragStartX = 0;
  double _dragStartPosition = 0;
  bool _dragging = false;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _position = AnimationController(
      vsync: this,
      duration: VaultMotion.feedback,
      animationBehavior: AnimationBehavior.preserve,
    )..addListener(_reportProgress);
    _settlement = AnimationController(
      vsync: this,
      animationBehavior: AnimationBehavior.preserve,
    );
  }

  void _reportProgress() => widget.onProgressChanged?.call(_position.value);

  void _resetForFreshIntent() {
    _settlement.stop();
    _activePointer = null;
    _dragging = false;
    _completed = false;
    _position
      ..removeListener(_reportProgress)
      ..stop()
      ..value = 0
      ..addListener(_reportProgress);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onProgressChanged?.call(0);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dragging && !_routeAllowsCompletion) {
      _cancelIntent(animate: false, notify: false);
    }
  }

  @override
  void didUpdateWidget(SlideToApprove oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.binding != widget.binding) {
      _resetForFreshIntent();
    } else if (!oldWidget.enabled && widget.enabled && _completed) {
      // Closing the native passcode keypad can restore the exact immutable
      // review. That is a fresh approval intent even though its binding stays
      // unchanged, so the one-use control must return to its start position.
      _resetForFreshIntent();
    } else if ((oldWidget.enabled && !widget.enabled) ||
        oldWidget.label != widget.label ||
        oldWidget.tone != widget.tone) {
      _cancelIntent(animate: false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cancelIntent(animate: false);
    }
  }

  @override
  void deactivate() {
    _cancelIntent(resetPosition: false, notify: false);
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _position.dispose();
    _settlement.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool get _routeAllowsCompletion =>
      (ModalRoute.isCurrentOf(context) ?? true) &&
      TickerMode.valuesOf(context).enabled;

  RenderBox? get _trackBox {
    final renderObject = _trackKey.currentContext?.findRenderObject();
    return renderObject is RenderBox && renderObject.hasSize
        ? renderObject
        : null;
  }

  String _visibleLabel(BuildContext context) => _approvalVisibleLabel(
    context,
    widget.presentationLabel ?? widget.label,
    widget.compactLabel,
  );

  double _trackHeight(BuildContext context, double availableWidth) {
    if (_designedFoundation) {
      double measure(String label) {
        final width = math.max(1.0, availableWidth - 136);
        final caption = _approvalCaption(
          context,
          width,
          label,
          textStyle: context.type.headline,
        );
        final painter = TextPainter(
          text: caption.span,
          textDirection: Directionality.of(context),
          textAlign: TextAlign.center,
          textScaler: MediaQuery.textScalerOf(context),
        )..setPlaceholderDimensions(caption.dimensions);
        painter.layout(maxWidth: width);
        final textHeight = painter.height;
        final boxes = painter.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: painter.plainText.length),
        );
        final textLeft = 68 + (width - painter.width) / 2;
        painter.dispose();
        bool fits(double height) {
          final clip = RRect.fromRectAndRadius(
            Rect.fromLTWH(0, 0, availableWidth, height),
            Radius.circular(height / 2),
          ).scaleRadii();
          final offset = Offset(textLeft, (height - textHeight) / 2);
          return boxes.every((box) {
            final rect = box.toRect().shift(offset);
            return [
              rect.topLeft,
              rect.topRight,
              rect.bottomLeft,
              rect.bottomRight,
            ].every(clip.contains);
          });
        }

        var low = math.max(64.0, textHeight + 16);
        if (fits(low)) return low;
        var high = math.max(low, textHeight + availableWidth);
        for (var step = 0; step < 12; step++) {
          final middle = (low + high) / 2;
          if (fits(middle)) {
            high = middle;
          } else {
            low = middle;
          }
        }
        return high.ceilToDouble();
      }

      return math.max(
        measure(_visibleLabel(context)),
        measure('Release to confirm'),
      );
    }
    final fitted = _approvalTrackHeight(
      context,
      availableWidth,
      _visibleLabel(context),
      _knobDiameter,
    );
    return widget.foundationAppearance ? math.max(64.0, fitted) : fitted;
  }

  void _completeIntent() {
    if (!mounted || !widget.enabled || _completed) return;
    if (!_routeAllowsCompletion) {
      _cancelIntent(animate: false);
      return;
    }
    final visualStart = _position.value;
    _activePointer = null;
    _dragging = false;
    _completed = true;
    _position
      ..stop()
      ..value = 1;
    if (_designedFoundation) {
      _settlement.value = visualStart;
      _settleFoundation(_settlement, 1, response: .22);
    }
    setState(() {});
    widget.onCompleted();
    Haptics.success();
  }

  void _cancelIntent({
    bool animate = true,
    bool resetPosition = true,
    bool notify = true,
  }) {
    final hadIntent = _activePointer != null || _dragging;
    _activePointer = null;
    _dragging = false;
    if (!mounted || _completed) return;
    _position.stop();
    if (resetPosition && _position.value != 0) {
      if (!animate || VaultMotion.reduced(context)) {
        _position.value = 0;
      } else if (_designedFoundation) {
        _settleFoundation(_position, 0, response: .34);
      } else {
        _position.animateBack(
          0,
          duration: VaultMotion.feedback,
          curve: VaultMotion.exit,
        );
      }
    }
    if (notify && hadIntent) setState(() {});
  }

  void _settleFoundation(
    AnimationController controller,
    double target, {
    required double response,
  }) {
    if (VaultMotion.reduced(context)) {
      controller.animateTo(
        target,
        duration: VaultMotion.quick,
        curve: VaultMotion.easeOut,
      );
      return;
    }
    // Paint settlement never decides whether to approve, and never projects
    // release velocity into an approval. The immutable intent already ended.
    controller
        .animateWith(
          SpringSimulation(
            VaultMotion.spring(damping: 1, response: response),
            controller.value,
            target,
            0,
            tolerance: const Tolerance(distance: .001, velocity: .01),
          ),
        )
        .then((_) {
          if (mounted) controller.value = target;
        });
  }

  void _activate() => _completeIntent();

  bool _isActivationKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.space ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter;

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!widget.enabled || _completed || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (!_isActivationKey(event.logicalKey)) return KeyEventResult.ignored;
    _completeIntent();
    return KeyEventResult.handled;
  }

  bool _startsOnKnob(PointerDownEvent event) {
    final box = _trackBox;
    if (box == null) return false;
    final local = box.globalToLocal(event.position);
    final travel = math.max(
      0.0,
      box.size.width - _knobDiameter - _knobInset * 2,
    );
    final center = Offset(
      _knobInset + _knobDiameter / 2 + travel * _position.value,
      box.size.height / 2,
    );
    return Rect.fromCenter(
      center: center,
      width: _knobDiameter,
      height: _knobDiameter,
    ).inflate(_knobHitSlop).contains(local);
  }

  void _handlePointerDown(PointerDownEvent event) {
    _downPointers.add(event.pointer);
    if (_downPointers.length != 1) {
      _cancelIntent();
      return;
    }
    if (!widget.enabled ||
        _completed ||
        event.buttons != kPrimaryButton ||
        !_startsOnKnob(event)) {
      return;
    }
    _focusNode.requestFocus();
    _position.stop();
    _activePointer = event.pointer;
    _dragStartX = _trackBox!.globalToLocal(event.position).dx;
    _dragStartPosition = _position.value;
    _dragging = true;
    setState(() {});
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_activePointer != event.pointer || _completed) return;
    final position = _positionAt(event.position);
    if (position == null) {
      _cancelIntent();
      return;
    }
    final armed = _position.value >= _completionThreshold;
    _position.value = position;
    if (!armed && position >= _completionThreshold) Haptics.select();
  }

  double? _positionAt(Offset globalPosition) {
    final box = _trackBox;
    if (box == null) return null;
    final local = box.globalToLocal(globalPosition);
    if (!local.dx.isFinite ||
        !local.dy.isFinite ||
        (local.dy - box.size.height / 2).abs() >
            box.size.height * _verticalToleranceInTrackHeights) {
      return null;
    }
    final travel = box.size.width - _knobDiameter - _knobInset * 2;
    if (travel <= 0) return null;
    if (local.dx >= box.size.width) return 1;
    return (_dragStartPosition + (local.dx - _dragStartX) / travel).clamp(
      0.0,
      1.0,
    );
  }

  void _handlePointerUp(PointerUpEvent event) {
    final wasActive = _activePointer == event.pointer;
    _downPointers.remove(event.pointer);
    if (!wasActive) return;
    final releasePosition = _positionAt(event.position);
    if (releasePosition == null) {
      _cancelIntent();
      return;
    }
    _position.value = releasePosition;
    if (releasePosition >= _completionThreshold) {
      _completeIntent();
    } else {
      _cancelIntent();
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    _downPointers.remove(event.pointer);
    if (_activePointer == event.pointer) _cancelIntent();
  }

  Widget _label(
    BuildContext context,
    Color color,
    double knobDiameter, {
    Key? key,
  }) => Opacity(
    // Fade before the handle reaches the lettering; the control owns semantics.
    opacity: _completed ? 0 : (1 - _position.value / .6).clamp(0.0, 1.0),
    child: Padding(
      padding: EdgeInsets.fromLTRB(knobDiameter + 8, 8, 12, 8),
      child: Center(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final label = _visibleLabel(context);
            final caption = _approvalCaption(
              context,
              bounds.maxWidth,
              label,
              color: color,
            );
            return Text.rich(
              caption.span,
              key: key,
              textAlign: TextAlign.center,
              semanticsLabel: label,
              style: caption.span.style,
            );
          },
        ),
      ),
    ),
  );

  Widget _foundationLabel(
    BuildContext context,
    Color color, {
    bool shimmer = false,
  }) {
    final c = context.colors;
    final destructive = widget.tone == ApprovalTone.destructive;
    final armed = _dragging && _position.value >= _completionThreshold;
    final words = _completed
        ? ''
        : armed
        ? 'Release to confirm'
        : _visibleLabel(context);
    final moreContrast = MediaQuery.highContrastOf(context);
    return Positioned.fill(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 68, vertical: 8),
        child: Center(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final caption = _approvalCaption(
                context,
                bounds.maxWidth,
                words,
                color: shimmer && !armed && !_completed ? Colors.white : color,
                textStyle: context.type.headline,
              );
              final text = Text.rich(
                caption.span,
                key: ValueKey(
                  shimmer
                      ? 'slide-to-approve-label'
                      : 'slide-to-approve-bar-label',
                ),
                textAlign: TextAlign.center,
                style: caption.span.style,
              );
              final content = !shimmer || armed || _completed
                  ? text
                  : _ApprovalShimmer(
                      baseColor: destructive
                          ? moreContrast
                                ? c.dangerGlint
                                : c.dangerDim
                          : moreContrast
                          ? color
                          : c.ink.withValues(alpha: .4),
                      highlightColor: destructive && !moreContrast
                          ? c.dangerGlint
                          : c.ink,
                      stillColor: destructive ? c.danger : color,
                      child: text,
                    );
              return Swap(
                duration: VaultMotion.quick,
                child: KeyedSubtree(key: ValueKey(words), child: content),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _foundationTrack(BuildContext context, double height, double travel) {
    final c = context.colors;
    final destructive = widget.tone == ApprovalTone.destructive;
    final x = travel * (_completed ? _settlement.value : _position.value);
    final expanded = height > _knobDiameter;
    // In the source's 64-point track, the knob hides the resting bar and
    // every label pixel beneath its leading cap. A taller accessible track
    // exposes those pixels: keep rest neutral and clip recoloring to the
    // actual painted stadium, including the area above/below the knob.
    final barWidth = expanded && x == 0 ? 0.0 : _knobDiameter + x;
    final onBar = Stack(
      children: [
        _foundationLabel(context, destructive ? c.canvas : c.onPrimary),
      ],
    );
    return Stack(
      children: [
        _foundationLabel(context, c.inkSecondary, shimmer: true),
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: barWidth,
          child: DecoratedBox(
            key: const ValueKey('slide-to-approve-progress'),
            decoration: ShapeDecoration(
              color: destructive ? c.danger : c.primary,
              shape: const StadiumBorder(),
            ),
          ),
        ),
        Positioned.fill(
          child: expanded
              ? ClipPath(
                  key: const ValueKey('expanded-approval-bar-label'),
                  clipper: _ExpandedApprovalBarClipper(barWidth),
                  child: onBar,
                )
              : ClipRect(clipper: _ApprovalBarClipper(x), child: onBar),
        ),
        Positioned(
          left: x,
          top: (height - _knobDiameter) / 2,
          child: MetalKnob(
            key: const ValueKey('slide-to-approve-knob'),
            size: _knobDiameter,
            pressed: _dragging,
            done: _completed,
            destructive: destructive,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final interactive = widget.enabled && !_completed;
    final scheme = Theme.of(context).colorScheme;
    final fill = switch (widget.tone) {
      ApprovalTone.signing => scheme.primary,
      ApprovalTone.neutral => scheme.primary,
      ApprovalTone.destructive => AppColors.lightPlumForeground,
    };
    final foundation = widget.foundationAppearance ? context.colors : null;
    final destructive = widget.tone == ApprovalTone.destructive;
    final held = _completed || _dragging;
    final trackColor = foundation == null
        ? fill
        : _designedFoundation && destructive
        ? Color.alphaBlend(foundation.dangerWash, foundation.surfaceSunken)
        : foundation.surfaceSunken;
    final knobColor = foundation == null
        ? (destructive ? AppColors.destructiveTrack : scheme.onPrimary)
        : destructive
        ? foundation.danger
        : held
        ? foundation.primaryPressed
        : foundation.primary;
    final glyphColor = foundation == null
        ? (destructive ? fill : scheme.primary)
        : destructive
        ? foundation.canvas
        : held
        ? const Color(0xfff7f7f7)
        : foundation.onPrimary;
    final labelColor =
        foundation?.inkSecondary ??
        (destructive ? Colors.white : scheme.onPrimary);
    final trailOpacity = foundation != null
        ? .14
        : Theme.of(context).brightness == Brightness.dark
        ? .12
        : widget.tone == ApprovalTone.destructive
        ? .20
        : .16;
    return Semantics(
      identifier: widget.semanticsIdentifier,
      button: true,
      enabled: interactive,
      label: widget.label,
      hint: ScreenCopy.slideApprovalHint,
      onTap: interactive ? _activate : null,
      child: ExcludeSemantics(
        child: Focus(
          focusNode: _focusNode,
          canRequestFocus: interactive,
          onFocusChange: (focused) {
            if (!focused) _cancelIntent();
            if (mounted) setState(() {});
          },
          onKeyEvent: _handleKey,
          child: MouseRegion(
            onExit: (_) {
              if (!_dragging) _cancelIntent();
            },
            child: AnimatedOpacity(
              duration: _designedFoundation ? VaultMotion.quick : Duration.zero,
              curve: VaultMotion.easeOut,
              opacity:
                  widget.enabled || (foundation != null && !_designedFoundation)
                  ? 1
                  : foundation != null
                  ? .4
                  : .5,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _handlePointerDown,
                onPointerMove: _handlePointerMove,
                onPointerUp: _handlePointerUp,
                onPointerCancel: _handlePointerCancel,
                child: LayoutBuilder(
                  builder: (context, outerConstraints) {
                    final height = _trackHeight(
                      context,
                      outerConstraints.maxWidth,
                    );
                    return AnimatedBuilder(
                      animation: Listenable.merge([_position, _settlement]),
                      builder: (context, _) => SizedBox(
                        key: _trackKey,
                        height: height,
                        child: DecoratedBox(
                          key: const ValueKey('slide-to-approve-control'),
                          decoration: BoxDecoration(
                            color: trackColor,
                            borderRadius: BorderRadius.circular(
                              _designedFoundation
                                  ? height / 2
                                  : VaultRadii.approval,
                            ),
                            boxShadow:
                                _focusNode.hasFocus &&
                                    FocusManager.instance.highlightMode ==
                                        FocusHighlightMode.traditional
                                ? [
                                    BoxShadow(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface,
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
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              _designedFoundation
                                  ? height / 2
                                  : VaultRadii.approval,
                            ),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final travel = math.max(
                                  0.0,
                                  constraints.maxWidth -
                                      _knobDiameter -
                                      _knobInset * 2,
                                );
                                if (_designedFoundation) {
                                  return _foundationTrack(
                                    context,
                                    height,
                                    travel,
                                  );
                                }
                                final fillWidth =
                                    _position.value == 0 ||
                                        _completed ||
                                        VaultMotion.reduced(context)
                                    ? 0.0
                                    : math.min(
                                        constraints.maxWidth,
                                        4 +
                                            _knobDiameter +
                                            travel * _position.value,
                                      );
                                return Stack(
                                  children: [
                                    Positioned.fill(
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: SizedBox(
                                          key: const ValueKey(
                                            'slide-to-approve-progress',
                                          ),
                                          width: fillWidth,
                                          height: double.infinity,
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              color: knobColor.withValues(
                                                alpha: trailOpacity,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    VaultRadii.approval,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    _label(
                                      context,
                                      labelColor,
                                      _knobDiameter,
                                      key: const ValueKey(
                                        'slide-to-approve-label',
                                      ),
                                    ),
                                    Positioned(
                                      left: 4 + travel * _position.value,
                                      top: (height - _knobDiameter) / 2,
                                      child: foundation != null
                                          ? MetalKnob(
                                              key: const ValueKey(
                                                'slide-to-approve-knob',
                                              ),
                                              size: _knobDiameter,
                                              done: _completed,
                                              destructive:
                                                  widget.tone ==
                                                  ApprovalTone.destructive,
                                            )
                                          : DecoratedBox(
                                              key: const ValueKey(
                                                'slide-to-approve-knob',
                                              ),
                                              decoration: BoxDecoration(
                                                color: knobColor,
                                                shape: BoxShape.circle,
                                              ),
                                              child: SizedBox.square(
                                                dimension: _knobDiameter,
                                                child: VaultIcon(
                                                  VaultGlyph.arrowRight,
                                                  color: glyphColor,
                                                ),
                                              ),
                                            ),
                                    ),
                                  ],
                                );
                              },
                            ),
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
      ),
    );
  }
}

class _ApprovalBarClipper extends CustomClipper<Rect> {
  const _ApprovalBarClipper(this.extent);
  final double extent;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, extent, size.height);

  @override
  bool shouldReclip(_ApprovalBarClipper oldClipper) =>
      extent != oldClipper.extent;
}

/// Paint-only source shimmer; it never drives the approval position.
class _ApprovalShimmer extends StatefulWidget {
  const _ApprovalShimmer({
    required this.baseColor,
    required this.highlightColor,
    required this.stillColor,
    required this.child,
  });
  final Color baseColor, highlightColor, stillColor;
  final Widget child;

  @override
  State<_ApprovalShimmer> createState() => _ApprovalShimmerState();
}

class _ApprovalShimmerState extends State<_ApprovalShimmer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );
  bool _active = true;
  bool _still = true;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  void _sync() {
    _still =
        SlideToApprove.debugDisableShimmer ||
        VaultMotion.reduced(context) ||
        !_active ||
        !TickerMode.valuesOf(context).enabled;
    if (_still) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    setState(() {
      _active = state == AppLifecycleState.resumed;
      _sync();
    });
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final sweep = (_controller.value / .85).clamp(0.0, 1.0);
        return ShaderMask(
          key: const ValueKey('slide-to-approve-shimmer'),
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: _still
                ? [widget.stillColor, widget.stillColor, widget.stillColor]
                : [widget.baseColor, widget.highlightColor, widget.baseColor],
            stops: const [.35, .5, .65],
            transform: _ApprovalShimmerGradient(-.68 + 1.36 * sweep),
          ).createShader(bounds),
          child: child,
        );
      },
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }
}

class _ApprovalShimmerGradient extends GradientTransform {
  const _ApprovalShimmerGradient(this.fraction);
  final double fraction;

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * fraction, 0, 0);
}

/// Shared sensitive-decision dock; the owner supplies the immutable binding.
class ReviewApprovalDock extends StatelessWidget {
  const ReviewApprovalDock({
    super.key,
    required this.binding,
    required this.onCompleted,
    required this.onCancel,
    this.enabled = true,
    this.showCancel = true,
    this.summary,
    this.progressLabel,
    this.progressDescription,
    this.onProgressChanged,
    this.label = ScreenCopy.slideToSign,
    this.compactLabel,
    this.cancelLabel = ScreenCopy.cancelRequest,
    this.tone = ApprovalTone.signing,
    this.presentationLabel,
    this.foundationAppearance = false,
    this.currentReviewAppearance = false,
    this.approvalSemanticsIdentifier,
    this.cancelSemanticsIdentifier,
  });

  final String binding;
  final VoidCallback onCompleted;
  final VoidCallback onCancel;
  final bool enabled;
  final bool showCancel;
  final Widget? summary;
  final String? progressLabel, progressDescription;
  final String label;
  final String? compactLabel;
  final String? presentationLabel;
  final bool foundationAppearance;
  final bool currentReviewAppearance;
  final String cancelLabel;
  final ApprovalTone tone;
  final ValueChanged<double>? onProgressChanged;
  final String? approvalSemanticsIdentifier;
  final String? cancelSemanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final cancel = Semantics(
      identifier: cancelSemanticsIdentifier,
      button: true,
      label: cancelLabel,
      onTap: onCancel,
      child: ExcludeSemantics(
        child: Material(
          key: const ValueKey('review-cancel-request'),
          color: context.raisedSurface,
          borderRadius: BorderRadius.circular(VaultRadii.pill),
          child: InkWell(
            borderRadius: BorderRadius.circular(VaultRadii.pill),
            onTap: onCancel,
            child: SizedBox.square(
              dimension: VaultSizing.iconTarget,
              child: const VaultIcon(VaultGlyph.close),
            ),
          ),
        ),
      ),
    );
    final approval = progressLabel == null
        ? SlideToApprove(
            binding: binding,
            onCompleted: onCompleted,
            enabled: enabled,
            label: label,
            compactLabel: compactLabel,
            presentationLabel: presentationLabel,
            foundationAppearance: foundationAppearance,
            currentReviewAppearance: currentReviewAppearance,
            tone: tone,
            onProgressChanged: onProgressChanged,
            semanticsIdentifier: approvalSemanticsIdentifier,
          )
        : Container(
            key: const ValueKey('review-approval-progress'),
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(VaultRadii.approval),
            ),
            child: Semantics(
              liveRegion: true,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Theme.of(context).colorScheme.onPrimary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      progressLabel!,
                      textAlign: TextAlign.center,
                      style: VaultType.action.copyWith(
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summary case final summary?) ...[
          summary,
          const SizedBox(height: VaultSpacing.sm),
        ],
        Row(
          children: [
            if (showCancel) ...[
              cancel,
              SizedBox(
                width: usesCompactConsentLayout(context)
                    ? VaultSpacing.xs
                    : VaultSpacing.sm,
              ),
            ],
            Expanded(child: approval),
          ],
        ),
        if (progressLabel != null && progressDescription != null) ...[
          const SizedBox(height: 10),
          Text(
            progressDescription!,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: context.secondaryText),
          ),
        ],
      ],
    );
    return foundationAppearance && !currentReviewAppearance
        ? Dock(children: [content])
        : VaultActionDock(child: content);
  }
}

double _approvalTrackHeight(
  BuildContext context,
  double width,
  String label,
  double knobDiameter,
) {
  final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
  final compactExtent = (VaultSizing.slider * scale)
      .clamp(VaultSizing.slider, 80)
      .toDouble();
  final minimum = math.max(
    math.max(
      compactExtent,
      _approvalLabelHeight(context, double.infinity, '\n') +
          VaultSpacing.xxs +
          6,
    ),
    _approvalLabelHeight(
          context,
          width.isFinite ? math.max(0.0, width - knobDiameter - 20) : width,
          label,
        ) +
        16,
  );

  if (!width.isFinite || width <= knobDiameter + 20) return minimum;
  final captionWidth = width - knobDiameter - 20;
  final caption = _approvalCaption(context, captionWidth, label);
  final painter = TextPainter(
    text: caption.span,
    textDirection: Directionality.of(context),
    textAlign: TextAlign.center,
    textScaler: MediaQuery.textScalerOf(context),
  )..setPlaceholderDimensions(caption.dimensions);
  painter.layout(maxWidth: captionWidth);
  final boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: painter.plainText.length),
  );
  final textHeight = painter.height;
  final textLeft = knobDiameter + 8 + (captionWidth - painter.width) / 2;
  painter.dispose();

  // Fixed vertical padding fits a rectangle, but not the pill's end curves.
  // Keep the caption width/wrapping and grow only the track until its actual
  // text/inline-number boxes fit the unchanged rounded clip.
  bool fits(double height) {
    final clip = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, width, height),
      Radius.circular(VaultRadii.approval),
    );
    final offset = Offset(textLeft, (height - textHeight) / 2);
    return boxes.every((box) {
      final rect = box.toRect().shift(offset);
      return [
        rect.topLeft,
        rect.topRight,
        rect.bottomLeft,
        rect.bottomRight,
      ].every(clip.contains);
    });
  }

  if (fits(minimum)) return minimum;
  var low = minimum;
  // At this height the entire caption lies between the rounded end regions.
  var high = math.max(minimum, textHeight + width);
  for (var step = 0; step < 12; step++) {
    final middle = (low + high) / 2;
    if (fits(middle)) {
      high = middle;
    } else {
      low = middle;
    }
  }
  return high.ceilToDouble();
}

double _approvalLabelHeight(BuildContext context, double width, String label) {
  final caption = _approvalCaption(context, width, label);
  final painter = TextPainter(
    text: caption.span,
    textDirection: Directionality.of(context),
    textAlign: TextAlign.center,
    textScaler: MediaQuery.textScalerOf(context),
  )..setPlaceholderDimensions(caption.dimensions);
  painter.layout(maxWidth: width);
  final height = painter.height;
  painter.dispose();
  return height;
}

final _approvalNumber = RegExp(r'[+-]?\d[\d,]*(?:\.\d+)?');

String _approvalVisibleLabel(
  BuildContext context,
  String label,
  String? compactLabel,
) => label;

/// Keeps numeric tokens together when they fit. The pill grows for wrapped
/// captions at the selected text scale.
({TextSpan span, List<PlaceholderDimensions> dimensions}) _approvalCaption(
  BuildContext context,
  double width,
  String label, {
  Color? color,
  TextStyle? textStyle,
}) {
  var base = DefaultTextStyle.of(context).style
      .merge(textStyle ?? VaultType.action)
      .copyWith(color: color);
  if (MediaQuery.boldTextOf(context)) {
    base = base.copyWith(fontWeight: FontWeight.bold);
  }
  final scaler = MediaQuery.textScalerOf(context);
  final direction = Directionality.of(context);
  final style = base;
  final fontSize = style.fontSize!;
  final factor = scaler.scale(fontSize) / fontSize;
  final spans = <InlineSpan>[];
  final dimensions = <PlaceholderDimensions>[];
  (Size, double) measureNumber(String value) {
    final measure = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: direction,
      textScaler: TextScaler.noScaling,
    )..layout();
    final size = measure.size;
    final baseline = measure.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    measure.dispose();
    return (size, baseline);
  }

  void addNumber(String value, Size size, double baseline) {
    dimensions.add(
      PlaceholderDimensions(
        size: size * factor,
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        baselineOffset: baseline * factor,
      ),
    );
    spans.add(
      WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: Text(
            value,
            style: style,
            softWrap: false,
            maxLines: 1,
            overflow: TextOverflow.visible,
            textScaler: TextScaler.noScaling,
          ),
        ),
      ),
    );
  }

  var start = 0;
  for (final match in _approvalNumber.allMatches(label)) {
    spans.add(TextSpan(text: label.substring(start, match.start)));
    final value = match.group(0)!;
    final (size, baseline) = measureNumber(value);
    if (size.width * factor <= width) {
      addNumber(value, size, baseline);
    } else {
      final decimal = value.indexOf('.') + 1;
      final runs = decimal == 0
          ? [value]
          : [value.substring(0, decimal), value.substring(decimal)];
      for (final run in runs) {
        final (runSize, runBaseline) = measureNumber(run);
        if (runSize.width * factor <= width) {
          addNumber(run, runSize, runBaseline);
        } else {
          spans.add(TextSpan(text: run));
        }
      }
    }
    start = match.end;
  }
  spans.add(TextSpan(text: label.substring(start)));
  return (
    span: TextSpan(style: style, children: spans),
    dimensions: dimensions,
  );
}

/// Matches the bar's real ink footprint when large text grows the track.
class _ExpandedApprovalBarClipper extends CustomClipper<Path> {
  const _ExpandedApprovalBarClipper(this.width);
  final double width;

  @override
  Path getClip(Size size) => width <= 0
      ? Path()
      : const StadiumBorder().getOuterPath(
          Rect.fromLTWH(0, 0, width, size.height),
        );

  @override
  bool shouldReclip(_ExpandedApprovalBarClipper oldClipper) =>
      oldClipper.width != width;
}
