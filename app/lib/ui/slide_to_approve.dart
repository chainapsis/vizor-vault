import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';

enum ApprovalTone { signing, neutral, destructive }

/// A one-use approval control bound to the review identified by [binding].
///
/// Pointer approval must begin on the knob and finish at the far end of the
/// track. Keyboard and assistive-technology activation use the same current
/// binding and exactly-once completion path.
class SlideToApprove extends StatefulWidget {
  const SlideToApprove({
    super.key,
    required this.binding,
    required this.onCompleted,
    this.enabled = true,
    this.onProgressChanged,
    this.label = ScreenCopy.slideToSign,
    this.compactLabel,
    this.tone = ApprovalTone.signing,
    this.semanticsIdentifier,
  });

  final String binding;
  final VoidCallback onCompleted;
  final bool enabled;
  final String label;

  /// Optional compact visual caption; [label] always remains the semantic intent.
  final String? compactLabel;
  final ApprovalTone tone;
  final ValueChanged<double>? onProgressChanged;
  final String? semanticsIdentifier;

  @override
  State<SlideToApprove> createState() => _SlideToApproveState();
}

class _SlideToApproveState extends State<SlideToApprove>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _completionThreshold = 0.95;
  static const _knobDiameter = HazeSizing.slider - 8;
  static const _knobHitSlop = 8.0;
  static const _verticalToleranceInTrackHeights = 1.5;

  final _focusNode = FocusNode(debugLabel: 'Slide to sign');
  final _trackKey = GlobalKey();
  final Set<int> _downPointers = <int>{};
  late final AnimationController _position;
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
      duration: HazeMotion.feedback,
      animationBehavior: AnimationBehavior.preserve,
    )..addListener(_reportProgress);
  }

  void _reportProgress() => widget.onProgressChanged?.call(_position.value);

  void _resetForFreshIntent() {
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
      // A rejected OS authentication attempt can restore the exact immutable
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

  String _visibleLabel(BuildContext context) =>
      _approvalVisibleLabel(context, widget.label, widget.compactLabel);

  double _trackHeight(BuildContext context, double availableWidth) =>
      _approvalTrackHeight(context, availableWidth, _visibleLabel(context));

  void _completeIntent() {
    if (!mounted || !widget.enabled || _completed) return;
    if (!_routeAllowsCompletion) {
      _cancelIntent(animate: false);
      return;
    }
    _activePointer = null;
    _dragging = false;
    _completed = true;
    _position
      ..stop()
      ..value = 1;
    setState(() {});
    widget.onCompleted();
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
      if (!animate || HazeMotion.reduced(context)) {
        _position.value = 0;
      } else {
        _position.animateBack(
          0,
          duration: HazeMotion.feedback,
          curve: HazeMotion.exit,
        );
      }
    }
    if (notify && hadIntent) setState(() {});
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
    final travel = math.max(0.0, box.size.width - _knobDiameter - 8);
    final center = Offset(
      4 + _knobDiameter / 2 + travel * _position.value,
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
    _position.value = position;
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
    final travel = box.size.width - _knobDiameter - 8;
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
    opacity: (1 - _position.value / .2).clamp(0.0, 1.0),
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

  @override
  Widget build(BuildContext context) {
    final interactive = widget.enabled && !_completed;
    final scheme = Theme.of(context).colorScheme;
    final fill = switch (widget.tone) {
      ApprovalTone.signing => scheme.primary,
      ApprovalTone.neutral => scheme.primary,
      ApprovalTone.destructive => const Color(0xFF772E89),
    };
    final onFill = switch (widget.tone) {
      ApprovalTone.signing => scheme.onPrimary,
      ApprovalTone.neutral => scheme.onPrimary,
      ApprovalTone.destructive => Colors.white,
    };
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
            child: Opacity(
              opacity: widget.enabled ? 1 : 0.5,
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
                      animation: _position,
                      builder: (context, _) => SizedBox(
                        key: _trackKey,
                        height: height,
                        child: DecoratedBox(
                          key: const ValueKey('slide-to-approve-control'),
                          decoration: BoxDecoration(
                            color: widget.tone == ApprovalTone.destructive
                                ? fill
                                : scheme.primary,
                            borderRadius: BorderRadius.circular(
                              HazeRadii.approval,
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
                              HazeRadii.approval,
                            ),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final travel = math.max(
                                  0.0,
                                  constraints.maxWidth - _knobDiameter - 8,
                                );
                                final fillWidth = _position.value == 0
                                    ? 0.0
                                    : math.min(
                                        constraints.maxWidth,
                                        4 +
                                            (_knobDiameter + height) / 2 +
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
                                              color: fill,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    HazeRadii.approval,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    _label(
                                      context,
                                      widget.tone == ApprovalTone.destructive
                                          ? Colors.white
                                          : scheme.onPrimary,
                                      _knobDiameter,
                                      key: const ValueKey(
                                        'slide-to-approve-label',
                                      ),
                                    ),
                                    ClipRRect(
                                      clipper: _LeadingClipper(fillWidth),
                                      child: _label(
                                        context,
                                        onFill,
                                        _knobDiameter,
                                      ),
                                    ),
                                    Positioned(
                                      left: 4 + travel * _position.value,
                                      top: (height - _knobDiameter) / 2,
                                      child: DecoratedBox(
                                        key: const ValueKey(
                                          'slide-to-approve-knob',
                                        ),
                                        decoration: BoxDecoration(
                                          color:
                                              widget.tone ==
                                                  ApprovalTone.destructive
                                              ? const Color(0xFFF6ECF9)
                                              : scheme.onPrimary,
                                          shape: BoxShape.circle,
                                        ),
                                        child: SizedBox.square(
                                          dimension: _knobDiameter,
                                          child: Icon(
                                            Icons.arrow_forward_rounded,
                                            color:
                                                widget.tone ==
                                                    ApprovalTone.destructive
                                                ? fill
                                                : scheme.primary,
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
          borderRadius: BorderRadius.circular(HazeRadii.pill),
          child: InkWell(
            borderRadius: BorderRadius.circular(HazeRadii.pill),
            onTap: onCancel,
            child: SizedBox.square(
              dimension: HazeSizing.iconTarget,
              child: const Icon(Icons.close_rounded),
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
              borderRadius: BorderRadius.circular(HazeRadii.approval),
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
                      style: HazeType.action.copyWith(
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
    return HazeActionDock(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (summary case final summary?) ...[
            summary,
            const SizedBox(height: HazeSpacing.sm),
          ],
          Row(
            children: [
              if (showCancel) ...[
                cancel,
                SizedBox(
                  width: usesCompactConsentLayout(context)
                      ? HazeSpacing.xs
                      : HazeSpacing.sm,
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
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: context.secondaryText),
            ),
          ],
        ],
      ),
    );
  }
}

double _approvalTrackHeight(BuildContext context, double width, String label) {
  final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
  final compactExtent = (HazeSizing.slider * scale)
      .clamp(HazeSizing.slider, 80)
      .toDouble();
  const knobDiameter = HazeSizing.slider - 8;
  final minimum = math.max(
    math.max(
      compactExtent,
      _approvalLabelHeight(context, double.infinity, '\n') +
          HazeSpacing.xxs +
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
      Radius.circular(HazeRadii.approval),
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

/// Fits the complete caption to two lines without splitting numeric tokens.
/// Caption-only font fitting retains the selected scaler; inline boxes scale once.
({TextSpan span, List<PlaceholderDimensions> dimensions}) _approvalCaption(
  BuildContext context,
  double width,
  String label, {
  Color? color,
}) {
  var base = DefaultTextStyle.of(context).style
      .merge(HazeType.action)
      .copyWith(color: color);
  if (MediaQuery.boldTextOf(context)) {
    base = base.copyWith(fontWeight: FontWeight.bold);
  }
  final scaler = MediaQuery.textScalerOf(context);
  final direction = Directionality.of(context);
  ({TextSpan span, List<PlaceholderDimensions> dimensions, double widestNumber})
  make(double fontSize) {
    final style = base.copyWith(fontSize: fontSize);
    final factor = scaler.scale(fontSize) / fontSize;
    final spans = <InlineSpan>[];
    final dimensions = <PlaceholderDimensions>[];
    var widestNumber = 0.0;
    var start = 0;
    for (final match in _approvalNumber.allMatches(label)) {
      spans.add(TextSpan(text: label.substring(start, match.start)));
      final value = match.group(0)!;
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
      widestNumber = math.max(widestNumber, size.width * factor);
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
      start = match.end;
    }
    spans.add(TextSpan(text: label.substring(start)));
    return (
      span: TextSpan(style: style, children: spans),
      dimensions: dimensions,
      widestNumber: widestNumber,
    );
  }

  bool fits(double size) {
    final caption = make(size);
    if (caption.widestNumber > width) return false;
    final painter = TextPainter(
      text: caption.span,
      textDirection: direction,
      textScaler: scaler,
    )..setPlaceholderDimensions(caption.dimensions);
    painter.layout(maxWidth: width);
    final fits = painter.computeLineMetrics().length <= 2;
    painter.dispose();
    return fits;
  }

  var size = base.fontSize!;
  if (width.isFinite && width > 0 && !fits(size)) {
    var low = 6.0, high = size;
    for (var step = 0; step < 16; step++) {
      final middle = (low + high) / 2;
      if (fits(middle)) {
        low = middle;
      } else {
        high = middle;
      }
    }
    size = low;
  }
  final caption = make(size);
  return (span: caption.span, dimensions: caption.dimensions);
}

class _LeadingClipper extends CustomClipper<RRect> {
  const _LeadingClipper(this.width);

  final double width;

  @override
  RRect getClip(Size size) => RRect.fromRectAndRadius(
    Rect.fromLTWH(0, 0, width.clamp(0, size.width), size.height),
    Radius.circular(HazeRadii.approval),
  );

  @override
  bool shouldReclip(_LeadingClipper oldClipper) => oldClipper.width != width;
}
