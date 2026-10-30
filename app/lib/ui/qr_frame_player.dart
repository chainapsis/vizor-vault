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
    this.semanticsIdentifierForPosition,
  });
  final List<QrFrame> frames;
  final bool Function() isClosed;
  final String label;
  final double maxSide;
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
                  child: widget.preparing
                      ? null
                      : CustomPaint(
                          painter: QrMatrixPainter(
                            widget.frames[_index],
                            quietZoneOutside: widget.quietZoneInPlate
                                ? HazeQrPlate.quietZonePadding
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
