import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/qr_frame.dart';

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

  @override
  Widget build(BuildContext context) {
    final count = widget.frames.length;
    return Column(
      children: [
        Semantics(
          container: true,
          label:
              '${widget.label} frame ${_index + 1} of $count. Scan with your wallet app.',
          image: true,
          child: ExcludeSemantics(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final side = math.min(360.0, constraints.maxWidth);
                return Center(
                  child: SizedBox.square(
                    dimension: side,
                    child: CustomPaint(
                      painter: QrMatrixPainter(widget.frames[_index]),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (count > 1) ...[
          const SizedBox(height: 12),
          Text('Frame ${_index + 1} of $count'),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: () => setState(() => _playing = !_playing),
                icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                label: Text(_playing ? 'Pause QR' : 'Play QR'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _playing = false;
                  _index = (_index + 1) % count;
                }),
                child: const Text('Next frame'),
              ),
            ],
          ),
        ],
      ],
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
