import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/qr_frame.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'task_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

class QrFramePlayer extends StatefulWidget {
  const QrFramePlayer({
    super.key,
    required this.frames,
    required this.isClosed,
    required this.label,
    this.maxSide = 360,
    this.preparing = false,
    this.showControls,
    this.quietZoneInPlate = false,
    this.platePadding = HazeQrPlate.quietZonePadding,
    this.semanticsIdentifierForPosition,
  });
  final List<QrFrame> frames;
  final bool Function() isClosed;
  final String label;
  final double maxSide;
  final double platePadding;
  final bool preparing;

  /// Counts the white plate padding toward the matrix quiet zone.
  final bool quietZoneInPlate;
  final String Function(int position)? semanticsIdentifierForPosition;

  /// Overrides the default multipart-only control policy for a caller whose
  /// authoritative frame count is owned outside this widget.
  final bool? showControls;
  @override
  State<QrFramePlayer> createState() => _QrFramePlayerState();
}

class _QrFramePlayerState extends State<QrFramePlayer> {
  int _index = 0;
  bool _playing = true;
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    if (widget.frames.length > 1) {
      _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (_playing && !widget.preparing && mounted && !widget.isClosed()) {
          setState(() => _index = (_index + 1) % widget.frames.length);
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _togglePlaying() => setState(() => _playing = !_playing);

  void _showNext() => setState(() {
    _playing = false;
    _index = (_index + 1) % widget.frames.length;
  });

  @override
  Widget build(BuildContext context) {
    final count = widget.frames.length;
    return LayoutBuilder(
      builder: (context, constraints) {
        final side = math.min(widget.maxSide, constraints.maxWidth);
        return QrPresentationLayout(
          maxSide: side,
          plate: Semantics(
            identifier: widget.semanticsIdentifierForPosition?.call(_index + 1),
            container: true,
            label: widget.preparing
                ? ScreenCopy.preparingQr
                : ScreenCopy.qrFrameSemantics(widget.label, _index + 1, count),
            image: !widget.preparing,
            child: ExcludeSemantics(
              child: Center(
                heightFactor: 1,
                child: HazeQrPlate(
                  size: side,
                  padding: widget.platePadding,
                  child: widget.preparing
                      ? null
                      : CustomPaint(
                          painter: QrMatrixPainter(
                            widget.frames[_index],
                            quietZoneOutside: widget.quietZoneInPlate
                                ? widget.platePadding
                                : 0,
                          ),
                        ),
                ),
              ),
            ),
          ),
          controls: (widget.showControls ?? count > 1)
              ? QrPlaybackControls(
                  part: ScreenCopy.qrPart(_index + 1, count),
                  playing: _playing,
                  onTogglePlaying: widget.preparing ? null : _togglePlaying,
                  onNext: widget.preparing ? null : _showNext,
                )
              : null,
        );
      },
    );
  }
}

/// One rounded segmented row beneath a multi-part QR plate.
///
/// It sits below the plate and never overlays it. At large text the buttons
/// wrap under the part text instead of shrinking the plate.
class QrPlaybackControls extends StatelessWidget {
  const QrPlaybackControls({
    super.key,
    required this.part,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
    this.timeLeft,
  });

  final String part;
  final bool playing;
  final VoidCallback? onTogglePlaying;
  final VoidCallback? onNext;
  final Duration? timeLeft;

  @override
  Widget build(BuildContext context) {
    final focusRing = Theme.of(context).colorScheme.onSurface;
    final style =
        TextButton.styleFrom(
          minimumSize: const Size.square(HazeSizing.iconTarget),
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xs),
          shape: const StadiumBorder(),
        ).copyWith(
          side: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.focused) &&
                    FocusManager.instance.highlightMode ==
                        FocusHighlightMode.traditional
                ? BorderSide(
                    color: focusRing,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  )
                : null,
          ),
        );
    return Container(
      key: const ValueKey('qr-frame-controls'),
      decoration: BoxDecoration(
        color: context.groupedSurface,
        borderRadius: BorderRadius.circular(HazeRadii.pill),
      ),
      padding: const EdgeInsetsDirectional.fromSTEB(
        HazeSpacing.sm,
        HazeSpacing.xxs,
        HazeSpacing.xxs,
        HazeSpacing.xxs,
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: HazeSpacing.xxs,
        children: [
          Wrap(
            spacing: HazeSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                part,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: context.secondaryText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (timeLeft case final timeLeft?)
                QrTimeLeftPill(remaining: timeLeft),
            ],
          ),
          Wrap(
            spacing: HazeSpacing.xxs,
            runSpacing: HazeSpacing.xxs,
            children: [
              VaultIdentifiedSemantics(
                identifier: playing
                    ? VaultSemanticIds.qrPause
                    : VaultSemanticIds.qrPlay,
                child: TextButton.icon(
                  key: const ValueKey('qr-frame-play-pause'),
                  style: style,
                  onPressed: onTogglePlaying,
                  icon: VaultIcon(playing ? VaultGlyph.pause : VaultGlyph.play),
                  label: Text(
                    playing ? ScreenCopy.pause : ScreenCopy.play,
                    semanticsLabel: playing
                        ? ScreenCopy.pauseQr
                        : ScreenCopy.playQr,
                  ),
                ),
              ),
              VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.qrNextFrame,
                child: TextButton.icon(
                  key: const ValueKey('qr-frame-next'),
                  style: style,
                  onPressed: onNext,
                  icon: const VaultIcon(VaultGlyph.skipNext),
                  label: const Text(
                    ScreenCopy.next,
                    semanticsLabel: ScreenCopy.nextFrame,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class QrTimeLeftPill extends StatelessWidget {
  const QrTimeLeftPill({super.key, required this.remaining});

  final Duration remaining;

  @override
  Widget build(BuildContext context) {
    final seconds = math.max(0, (remaining.inMilliseconds / 1000).ceil());
    final text = ScreenCopy.closesIn(seconds ~/ 60, seconds % 60);
    final colorScheme = Theme.of(context).colorScheme;
    return Semantics(
      key: const ValueKey('qr-time-left'),
      container: true,
      value: text,
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colorScheme.surface,
            border: Border.all(color: colorScheme.outline),
            borderRadius: BorderRadius.circular(HazeRadii.pill),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 32),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.sm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VaultIcon(
                    VaultGlyph.clock,
                    size: 16,
                    color: colorScheme.onSurface,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    text,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Response-only chrome; source ownership and frame scheduling stay in the player.
class ResponseQrPresentation extends StatelessWidget {
  const ResponseQrPresentation({
    super.key,
    required this.plate,
    required this.side,
    required this.index,
    required this.count,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
    this.timeLeft,
  });
  final Widget plate;
  final double side;
  final int index, count;
  final bool playing;
  final VoidCallback? onTogglePlaying, onNext;
  final Duration? timeLeft;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final card = Container(
        key: const ValueKey('response-qr-card'),
        width: side,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
        ),
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: const Color(0xFFEBEBEB)),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (bounds.hasBoundedHeight) Flexible(child: plate) else plate,
            if (count > 1)
              ResponseQrControls(
                index: index,
                count: count,
                playing: playing,
                onTogglePlaying: onTogglePlaying,
                onNext: onNext,
              ),
          ],
        ),
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (bounds.hasBoundedHeight) Flexible(child: card) else card,
          if (timeLeft case final remaining?) ...[
            const SizedBox(height: 16),
            _ResponseTimeLeft(remaining: remaining),
          ],
        ],
      );
    },
  );
}

class ResponseQrControls extends StatelessWidget {
  const ResponseQrControls({
    super.key,
    required this.index,
    required this.count,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
  });
  final int index, count;
  final bool playing;
  final VoidCallback? onTogglePlaying, onNext;

  @override
  Widget build(BuildContext context) {
    const foreground = Color(0xFF141818);
    final textStyle = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontSize: 15,
      height: 20 / 15,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final buttonStyle =
        TextButton.styleFrom(
          foregroundColor: foreground,
          disabledForegroundColor: foreground.withValues(alpha: .38),
          minimumSize: const Size(44, 44),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: textStyle,
          shape: const StadiumBorder(),
        ).copyWith(
          side: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.focused) &&
                    FocusManager.instance.highlightMode ==
                        FocusHighlightMode.traditional
                ? const BorderSide(
                    color: foreground,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  )
                : null,
          ),
        );
    Widget button({
      required String id,
      required Key key,
      required String label,
      required String semanticsLabel,
      required VaultGlyph glyph,
      required VoidCallback? onPressed,
    }) => VaultIdentifiedSemantics(
      identifier: id,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: TextButton(
          key: key,
          style: buttonStyle,
          onPressed: onPressed,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              VaultIcon(
                glyph,
                size: 16,
                color: onPressed == null
                    ? foreground.withValues(alpha: .38)
                    : foreground,
              ),
              const SizedBox(width: 6),
              Text(label, semanticsLabel: semanticsLabel),
            ],
          ),
        ),
      ),
    );
    final part = ScreenCopy.qrPart(index + 1, count);
    final label = playing ? ScreenCopy.pause : ScreenCopy.play;
    double textWidth(String value) {
      final painter = TextPainter(
        text: TextSpan(text: value, style: textStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    return Padding(
      key: const ValueKey('qr-frame-controls'),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: count <= 8
                ? Row(
                    children: [
                      for (var i = 0; i < count; i++) ...[
                        if (i > 0) const SizedBox(width: 4),
                        Expanded(
                          child: AnimatedContainer(
                            key: ValueKey('response-position-$i'),
                            duration: HazeMotion.reduced(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 140),
                            height: 3,
                            decoration: BoxDecoration(
                              color: i == index
                                  ? foreground
                                  : const Color(0xFFD5D6D6),
                              borderRadius: BorderRadius.circular(1.5),
                            ),
                          ),
                        ),
                      ],
                    ],
                  )
                : LayoutBuilder(
                    builder: (context, bounds) {
                      final width = bounds.maxWidth;
                      final segment = math.max(.06, 1 / count);
                      final left = math.min(index / count, 1 - segment);
                      return SizedBox(
                        height: 3,
                        child: Stack(
                          children: [
                            Container(
                              key: const ValueKey('response-position-bar'),
                              height: 3,
                              decoration: BoxDecoration(
                                color: const Color(0xFFD5D6D6),
                                borderRadius: BorderRadius.circular(1.5),
                              ),
                            ),
                            AnimatedPositioned(
                              key: const ValueKey('response-position-segment'),
                              duration: HazeMotion.reduced(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 140),
                              left: width * left,
                              width: width * segment,
                              top: 0,
                              bottom: 0,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: foreground,
                                  borderRadius: BorderRadius.circular(1.5),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, bounds) {
              final actions = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  button(
                    id: playing
                        ? VaultSemanticIds.qrPause
                        : VaultSemanticIds.qrPlay,
                    key: const ValueKey('qr-frame-play-pause'),
                    label: label,
                    semanticsLabel: playing
                        ? ScreenCopy.pauseQr
                        : ScreenCopy.playQr,
                    glyph: playing ? VaultGlyph.pause : VaultGlyph.play,
                    onPressed: onTogglePlaying,
                  ),
                  if (!playing) ...[
                    const SizedBox(width: 18),
                    button(
                      id: VaultSemanticIds.qrNextFrame,
                      key: const ValueKey('qr-frame-next'),
                      label: ScreenCopy.next,
                      semanticsLabel: ScreenCopy.nextFrame,
                      glyph: VaultGlyph.skipNext,
                      onPressed: onNext,
                    ),
                  ],
                ],
              );
              final counter = Text(
                part,
                maxLines: 1,
                softWrap: false,
                style: textStyle.copyWith(color: foreground),
              );
              final actionWidth =
                  math.max(44.0, 22 + textWidth(label)) +
                  (playing
                      ? 0
                      : 18 + math.max(44.0, 22 + textWidth(ScreenCopy.next)));
              if (textWidth(part) + 12 + actionWidth > bounds.maxWidth) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    counter,
                    const SizedBox(height: 4),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: actions,
                    ),
                  ],
                );
              }
              return Row(children: [counter, const Spacer(), actions]);
            },
          ),
        ],
      ),
    );
  }
}

class _ResponseTimeLeft extends StatelessWidget {
  const _ResponseTimeLeft({required this.remaining});
  final Duration remaining;
  @override
  Widget build(BuildContext context) {
    final seconds = math.max(0, (remaining.inMilliseconds / 1000).ceil());
    final label = ScreenCopy.closesIn(seconds ~/ 60, seconds % 60);
    final color = seconds <= 30 ? context.warningMark : context.secondaryText;
    return Semantics(
      key: const ValueKey('qr-time-left'),
      container: true,
      value: label,
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            VaultIcon(VaultGlyph.clock, size: 14, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: color,
                  fontSize: 13,
                  height: 18 / 13,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Square black modules, a four-module white quiet zone, and no interpolation.
class QrMatrixPainter extends CustomPainter {
  QrMatrixPainter(this.frame, {this.quietZoneOutside = 0});
  final QrFrame frame;

  /// White space already provided outside this painter, in logical pixels.
  final double quietZoneOutside;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final side = math.min(size.width, size.height);
    // Account plates include their quiet zone. Small matrices still reserve
    // four complete modules per side instead of stretching into that margin.
    var step = side / (frame.size + 8);
    var inset = 4 * step;
    if (quietZoneOutside > 0) {
      inset = math
          .max(
            0.0,
            (4 * side - frame.size * quietZoneOutside) / (frame.size + 8),
          )
          .ceilToDouble();
      step = (side - 2 * inset) / frame.size;
    }
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < frame.size; y++) {
      for (var x = 0; x < frame.size; x++) {
        if (frame.isDark(x, y)) {
          canvas.drawRect(
            Rect.fromLTWH(
              quietZoneOutside > 0 ? inset + x * step : (x + 4) * step,
              quietZoneOutside > 0 ? inset + y * step : (y + 4) * step,
              step,
              step,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(QrMatrixPainter oldDelegate) =>
      oldDelegate.frame != frame ||
      oldDelegate.quietZoneOutside != quietZoneOutside;
}

/// Reserves actual playback-control height before fitting the square QR plate.
/// Encoding, fragments and display admission are unchanged by this layout.
class QrPresentationLayout extends StatelessWidget {
  const QrPresentationLayout({
    super.key,
    required this.plate,
    required this.maxSide,
    this.controls,
  });

  final Widget plate;
  final Widget? controls;
  final double maxSide;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (bounds.hasBoundedHeight) Flexible(child: plate) else plate,
        if (controls case final controls?) ...[
          const SizedBox(height: HazeSpacing.sm),
          Center(
            child: SizedBox(
              width: math.min(maxSide, bounds.maxWidth),
              child: controls,
            ),
          ),
        ],
      ],
    ),
  );
}
