import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/qr_frame.dart';
import 'app_theme.dart';
import 'design_tokens.dart';

class QrFramePlayer extends StatefulWidget {
  const QrFramePlayer({
    super.key,
    required this.frames,
    required this.isClosed,
    required this.label,
  });
  final List<QrFrame> frames;
  final bool Function() isClosed;
  final String label;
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
        if (_playing && mounted && !widget.isClosed()) {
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
        final side = math.min(360.0, constraints.maxWidth);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              container: true,
              label:
                  '${widget.label} frame ${_index + 1} of $count. Scan with your wallet app.',
              image: true,
              child: ExcludeSemantics(
                child: Center(
                  child: SizedBox.square(
                    dimension: side,
                    child: CustomPaint(
                      painter: QrMatrixPainter(widget.frames[_index]),
                    ),
                  ),
                ),
              ),
            ),
            if (count > 1) ...[
              const SizedBox(height: HazeSpacing.sm),
              Center(
                child: SizedBox(
                  width: side,
                  child: QrPlaybackControls(
                    part: 'Part ${_index + 1} of $count',
                    playing: _playing,
                    onTogglePlaying: _togglePlaying,
                    onNext: _showNext,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// One bordered bar under a multi-part QR plate, exactly as wide as the plate.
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
  });

  final String part;
  final bool playing;
  final VoidCallback onTogglePlaying;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final focusRing = Theme.of(context).colorScheme.onSurface;
    final style =
        TextButton.styleFrom(
          minimumSize: const Size.square(HazeSizing.iconTarget),
          padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.xs),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(HazeRadii.control - 4),
          ),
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
        border: Border.all(color: Theme.of(context).colorScheme.outline),
        borderRadius: BorderRadius.circular(HazeRadii.control),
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
          Text(
            part,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: context.secondaryText,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Wrap(
            spacing: HazeSpacing.xxs,
            runSpacing: HazeSpacing.xxs,
            children: [
              TextButton.icon(
                key: const ValueKey('qr-frame-play-pause'),
                style: style,
                onPressed: onTogglePlaying,
                icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                label: Text(
                  playing ? 'Pause' : 'Play',
                  semanticsLabel: playing ? 'Pause QR' : 'Play QR',
                ),
              ),
              TextButton.icon(
                key: const ValueKey('qr-frame-next'),
                style: style,
                onPressed: onNext,
                icon: const Icon(Icons.skip_next),
                label: const Text('Next', semanticsLabel: 'Next frame'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Square black modules, a four-module white quiet zone, and no interpolation.
class QrMatrixPainter extends CustomPainter {
  QrMatrixPainter(this.frame);
  final QrFrame frame;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final step = math.min(size.width, size.height) / (frame.size + 8);
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < frame.size; y++) {
      for (var x = 0; x < frame.size; x++) {
        if (frame.isDark(x, y)) {
          canvas.drawRect(
            Rect.fromLTWH((x + 4) * step, (y + 4) * step, step, step),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(QrMatrixPainter oldDelegate) => oldDelegate.frame != frame;
}
