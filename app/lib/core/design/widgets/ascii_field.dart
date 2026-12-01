// Vizor Vault 2026-11-30 prototype, lib/core/widgets/ascii_field.dart.
// Source SHA-256: ddaf670f075a76163df8a1f748691e302bf116ca7ef3f5e9c205df1b02762fe6.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';

/// A slow, drifting picture drawn in text characters, as a terminal would
/// draw it: a background for a brand moment (welcome).
///
/// It fills its box. The box is cut into square cells; each cell reads one
/// value from a field of noise and shows the character that stands for it,
/// from a faint "." up to a heavy "@", twice side by side (two characters
/// make a square). The picture is fullest at the top, thins out raggedly
/// lower down and is gone at the bottom edge, so give it the part of the
/// screen it should fade across. Keep [color] faint: it sits behind things.
///
/// This is decoration, not text: nothing in it is meant to be read, it is
/// hidden from screen readers, and its characters are sprites cut from one
/// small picture of the alphabet in use. That is why they may be smaller
/// than the app's smallest text.
///
/// It moves on every frame and never stops, and it moves smoothly: a cell
/// fades out before its character changes and fades back in after, and where
/// the field is faint each cell comes and goes in its own time. Nothing
/// changes all at once. One frame's picture takes about a tenth of a
/// millisecond to work out. With Reduce Motion on it is a still picture.
class AsciiField extends StatefulWidget {
  const AsciiField({
    super.key,
    required this.color,
    this.cell = defaultCell,
    this.quietTop = 0,
    this.threshold = AsciiPicture.threshold,
  });

  /// The colour of the characters.
  final Color color;

  /// The side of one cell: two characters wide, one line tall. The picture's
  /// shapes keep their size on screen whatever the cell: larger cells draw
  /// the same picture more coarsely.
  final double cell;
  static const double defaultCell = 14;

  /// How much of the field shows in its top rows: 0 for all of it, 1 for
  /// none. Lower it for a small box, where a field that is often empty would
  /// look like nothing at all.
  final double threshold;

  /// The depth of a strip at the top where the field is held back to under
  /// half its strength, rising to full at the strip's lower edge: for what
  /// sits there (the status bar).
  final double quietTop;

  /// The characters, lightest first. A cell shows the one that stands for
  /// how much is there.
  static const String glyphs = '.,:;i1tfL*oO@';

  /// Holds every instance still. Tests set it once (in
  /// `test/flutter_test_config.dart`) so screens that show the endless
  /// motion can still settle.
  @visibleForTesting
  static bool debugDisableMotion = false;

  @override
  State<AsciiField> createState() => _AsciiFieldState();
}

class _AsciiFieldState extends State<AsciiField>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final ValueNotifier<double> _time = ValueNotifier(0);

  // Where each frame's sprites are written: kept, so a frame allocates
  // nothing.
  final _SpriteBuffers _buffers = _SpriteBuffers();

  // The characters side by side, drawn once at the size they are shown at.
  ui.Image? _sprites;
  int _spriteHeight = 0;

  // Every frame: the picture is continuous in time, so the more often it is
  // drawn the smoother it moves.
  void _tick(Duration elapsed) =>
      _time.value = elapsed.inMicroseconds / Duration.microsecondsPerSecond;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _drawSprites();
    _syncTicker();
  }

  @override
  void didUpdateWidget(AsciiField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cell != widget.cell) _drawSprites();
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    _sprites?.dispose();
    super.dispose();
  }

  /// Draws [AsciiField.glyphs] side by side, each centred in a tile half as
  /// wide as it is tall, in a fixed-width face. A tile is one cell tall in
  /// device pixels, so the characters are drawn at their own size.
  void _drawSprites() {
    assert(
      AsciiField.glyphs.length == AsciiPicture.count,
      'one sprite for every character the picture can ask for',
    );
    final ratio =
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        View.of(context).devicePixelRatio;
    final height = (widget.cell * ratio).round().clamp(8, 256);
    if (height == _spriteHeight && _sprites != null) return;
    final width = (height / 2).ceil();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    for (var i = 0; i < AsciiField.glyphs.length; i++) {
      final painter = TextPainter(
        text: TextSpan(
          text: AsciiField.glyphs[i],
          // Sized to its tile, not to be read: see the class comment.
          style: TextStyle(
            fontFamily: VaultType.valueFamily,
            fontSize: height * _glyphShare,
            height: 1,
            fontWeight: FontWeight.w500,
            color: const Color(0xFFFFFFFF),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset(
          i * width + (width - painter.width) / 2,
          (height - painter.height) / 2,
        ),
      );
      painter.dispose();
    }
    final picture = recorder.endRecording();
    _sprites?.dispose();
    _sprites = picture.toImageSync(width * AsciiField.glyphs.length, height);
    _spriteHeight = height;
    picture.dispose();
  }

  /// A character's size as a share of its tile's height. A fixed-width
  /// character is about 0.6 of its size wide, so at this share two of them
  /// fill a square cell.
  static const double _glyphShare = 0.82;

  void _syncTicker() {
    final animate =
        !VaultMotion.reduced(context) && !AsciiField.debugDisableMotion;
    if (animate && !_ticker.isActive) {
      _ticker.start();
    } else if (!animate && _ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      // It comes in with its screen, a little slower than what is in front.
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.entrance * 2,
        curve: VaultMotion.easeOut,
        builder: (context, shown, child) =>
            Opacity(opacity: shown, child: child),
        child: RepaintBoundary(
          child: CustomPaint(
            size: Size.infinite,
            painter: _AsciiFieldPainter(
              _sprites!,
              _buffers,
              widget.color,
              widget.cell,
              widget.quietTop,
              widget.threshold,
              _time,
            ),
          ),
        ),
      ),
    );
  }
}

/// The sprites of one frame, as `Canvas.drawRawAtlas` takes them. Grown when
/// the field does, and otherwise written over frame after frame.
class _SpriteBuffers {
  Float32List transforms = Float32List(0);
  Float32List sources = Float32List(0);
  Int32List tints = Int32List(0);

  /// Makes room for [sprites] sprites.
  void ensure(int sprites) {
    if (tints.length >= sprites) return;
    transforms = Float32List(sprites * 4);
    sources = Float32List(sprites * 4);
    tints = Int32List(sprites);
  }
}

/// Draws the picture for one moment: one sprite pair for every cell that
/// shows something, in a single call.
class _AsciiFieldPainter extends CustomPainter {
  _AsciiFieldPainter(
    this.sprites,
    this.buffers,
    this.color,
    this.cell,
    this.quietTop,
    this.threshold,
    this.time,
  ) : super(repaint: time);

  final ui.Image sprites;
  final _SpriteBuffers buffers;
  final Color color;
  final double cell;
  final double quietTop;
  final double threshold;
  final ValueListenable<double> time;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || cell <= 0) return;
    final columns = (size.width / cell).ceil();
    final rows = (size.height / cell).ceil();
    const count = AsciiPicture.count;
    final tileWidth = sprites.width / count;
    final tileHeight = sprites.height.toDouble();
    final scale = cell / tileHeight;
    final half = cell / 2;
    final rgb = color.toARGB32() & 0x00FFFFFF;
    final opacity = color.a * 255;
    final now = time.value;
    final quietRows = quietTop / cell;
    final grain = cell / AsciiField.defaultCell;

    buffers.ensure(columns * rows * 2);
    final transforms = buffers.transforms,
        sources = buffers.sources,
        tints = buffers.tints;
    var sprite = 0;
    for (var row = 0; row < rows; row++) {
      // What a row has in common is worked out once for the row.
      final bar = AsciiPicture.bar(row, rows, threshold);
      final strength = AsciiPicture.rowStrength(row, rows, quietRows) * opacity;
      // A row that nothing can clear, or that is too faint to draw.
      if (bar >= 1 || strength < 0.5) continue;
      final top = row * cell;
      for (var column = 0; column < columns; column++) {
        final level = AsciiPicture.level(column, row, now, grain, atLeast: bar);
        if (level <= bar) continue;
        final position = AsciiPicture.position(level, bar);
        final alpha = (strength * AsciiPicture.presence(position, column, row))
            .round();
        if (alpha <= 0) continue;
        final left = AsciiPicture.glyphAt(position) * tileWidth;
        final tint = alpha << 24 | rgb;
        // The same character twice across the cell.
        for (var copy = 0; copy < 2; copy++) {
          final at = sprite * 4;
          transforms[at] = scale;
          transforms[at + 1] = 0;
          transforms[at + 2] = column * cell + copy * half;
          transforms[at + 3] = top;
          sources[at] = left;
          sources[at + 1] = 0;
          sources[at + 2] = left + tileWidth;
          sources[at + 3] = tileHeight;
          tints[sprite] = tint;
          sprite++;
        }
      }
    }
    if (sprite == 0) return;
    canvas.drawRawAtlas(
      sprites,
      Float32List.sublistView(transforms, 0, sprite * 4),
      Float32List.sublistView(sources, 0, sprite * 4),
      Int32List.sublistView(tints, 0, sprite),
      // The sprites are white; each takes its colour and strength here.
      BlendMode.modulate,
      null,
      _paint,
    );
  }

  static final Paint _paint = Paint()..filterQuality = FilterQuality.low;

  @override
  bool shouldRepaint(_AsciiFieldPainter old) =>
      old.sprites != sprites ||
      old.color != color ||
      old.cell != cell ||
      old.quietTop != quietTop ||
      old.threshold != threshold;
}

/// The picture itself: what each cell shows at a moment in time. Kept apart
/// from the drawing so it can be checked on its own.
///
/// It is continuous in time. A cell's strength never jumps: it falls to
/// nothing as the cell nears the point where its character changes, and
/// rises again after, so the change itself is never seen. And where the
/// field is faint, each cell has its own fixed point at which it joins in,
/// so cells come and go one by one and never together.
@visibleForTesting
abstract final class AsciiPicture {
  /// How many characters there are.
  static const int count = 13;

  /// How much of the field shows in the top rows (0 = all of it, 1 = none).
  static const double threshold = 0.47;

  /// How far above the threshold a cell must be to show the heaviest
  /// character.
  static const double range = 0.44;

  /// How strong the field is at the very top edge, under the status bar.
  static const double topStrength = 0.45;

  /// The share of each character's span, at either end of it, over which a
  /// cell fades: out before the change, in after. Wide enough that even
  /// where the picture moves fastest a cell takes several frames over it
  /// (measured: at most a quarter of its strength in one frame at 60 a
  /// second, an eighth for 99 cells in 100).
  static const double _fade = 0.28;

  /// How far either side of a faint cell's own point it fades in.
  static const double _scatterFade = 0.05;

  /// What the cell at [column], [row] shows at [time] (seconds) in a picture
  /// [rows] tall: the index of its character in [AsciiField.glyphs], or -1
  /// for nothing, and how strongly to draw it, 0 to 1. The drawing takes the
  /// same steps one by one, row by row; this puts them together.
  static ({int glyph, double strength}) cell(
    int column,
    int row, {
    required int rows,
    required double time,
    double quietRows = 0,
    double threshold = AsciiPicture.threshold,
    double grain = 1,
  }) {
    const nothing = (glyph: -1, strength: 0.0);
    final bar = AsciiPicture.bar(row, rows, threshold);
    final level = AsciiPicture.level(column, row, time, grain);
    if (bar >= 1 || level <= bar) return nothing;
    final position = AsciiPicture.position(level, bar);
    final strength =
        rowStrength(row, rows, quietRows) * presence(position, column, row);
    if (strength <= 0) return nothing;
    return (glyph: glyphAt(position), strength: strength);
  }

  /// How much is there at a cell, 0 to 1.
  ///
  /// Wide, slow shapes with finer ones riding on them, each drifting its own
  /// way, so the picture changes and never just slides. Wider than tall,
  /// like weather over a horizon. [grain] is how many default cells one cell
  /// stands for, so the shapes are the same size on screen at any cell size.
  ///
  /// [atLeast] is the level the caller needs: where the wide shapes alone
  /// show the cell cannot reach it, the finer ones are not worked out and
  /// the answer is only "less than that".
  static double level(
    int column,
    int row,
    double time,
    double grain, {
    double atLeast = 0,
  }) {
    final x = column * 0.032 * grain, y = row * 0.058 * grain;
    final wide = 0.60 * _Simplex.at(x + 0.012 * time, y - 0.030 * time);
    // The finer shapes add 0.4 at the very most.
    if (0.5 + 0.5 * (wide + 0.44) <= atLeast) return 0;
    final fine =
        0.28 *
            _Simplex.at(
              x * 2.1 - 0.033 * time + 17,
              y * 2.1 + 0.018 * time + 17,
            ) +
        0.12 *
            _Simplex.at(x * 4.7 + 0.027 * time - 9, y * 4.7 + 0.050 * time - 9);
    return 0.5 + 0.5 * (wide + fine);
  }

  /// The level a cell in [row] has to clear to show at all. The lower the
  /// row, the higher the bar: the field thins out along the shapes of the
  /// noise, and is gone at the bottom.
  static double bar(int row, int rows, double threshold) =>
      _mix(threshold, 1, _smoothstep(0.28, 1, (row + 0.5) / rows));

  /// How strongly a row is drawn at most. Softer towards the end, so the
  /// last characters fade and don't stop. Held back at the very top too,
  /// where the clock and the status icons are.
  static double rowStrength(int row, int rows, double quietRows) {
    final ending = 1 - _smoothstep(0.60, 1, (row + 0.5) / rows);
    final top = quietRows <= 0
        ? 1.0
        : _mix(topStrength, 1, _smoothstep(0, quietRows, row + 0.5));
    return ending * top;
  }

  /// Where a cell stands on the scale of characters, from 0 (nothing) to
  /// [count] (the heaviest): its whole part is the character, the rest is
  /// how far through that character's span it is.
  static double position(double level, double bar) {
    final density = ((level - bar) / range).clamp(0.0, 1.0);
    // density to the power 1.25: fewer heavy characters than light ones.
    return density * math.sqrt(math.sqrt(density)) * count;
  }

  /// The character for a [position]: lightest for the faintest cells,
  /// heaviest for the densest.
  static int glyphAt(double position) =>
      position >= count ? count - 1 : position.floor();

  /// How much of a cell at [position] shows, 0 to 1.
  static double presence(double position, int column, int row) {
    if (position <= 0) return 0;
    // Out before the character changes, in after: the two ends of its span.
    // The heaviest character has nothing above it to change to.
    var shown = 1.0;
    if (position < count) {
      final through = position - position.floorToDouble();
      shown = _smoothstep(0, _fade, through);
      if (position < count - 1) shown *= 1 - _smoothstep(1 - _fade, 1, through);
    }
    // Where the field is faint, only some cells show: a scatter, not a fill.
    // Each cell has its own point, always the same, and fades in around it.
    final scatter = _mix(0.38, 1, _smoothstep(0, 0.22, position / count));
    if (scatter < 1) {
      final own = _hash(column, row);
      shown *= _smoothstep(own - _scatterFade, own + _scatterFade, scatter);
    }
    return shown;
  }

  static double _mix(double a, double b, double t) => a + (b - a) * t;

  static double _smoothstep(double from, double to, double value) {
    final t = ((value - from) / (to - from)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  /// A fixed number from 0 to 1 for a cell.
  static double _hash(int x, int y) {
    var h = (x * 374761393 + y * 668265263) & 0x7FFFFFFF;
    h = ((h ^ (h >> 13)) * 1274126177) & 0x7FFFFFFF;
    h ^= h >> 16;
    return (h & 0xFFFFFF) / 0x1000000;
  }
}

/// Simplex noise in two dimensions, about -1 to 1 (after Stefan Gustavson's
/// public-domain implementation).
abstract final class _Simplex {
  static const double _skew = 0.3660254037844386; // (sqrt(3) - 1) / 2
  static const double _unskew = 0.21132486540518713; // (3 - sqrt(3)) / 6

  /// Eight directions, as x, y pairs.
  static const List<double> _directions = [
    1,
    1,
    -1,
    1,
    1,
    -1,
    -1,
    -1,
    1,
    0,
    -1,
    0,
    0,
    1,
    0,
    -1,
  ];

  /// The numbers 0 to 255 in a fixed shuffled order, twice over.
  static final Uint8List _order = () {
    final order = List<int>.generate(256, (i) => i);
    var seed = 49737393;
    for (var i = 255; i > 0; i--) {
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
      final j = seed % (i + 1);
      final swap = order[i];
      order[i] = order[j];
      order[j] = swap;
    }
    return Uint8List.fromList([...order, ...order]);
  }();

  static double _corner(int direction, double x, double y) {
    final reach = 0.5 - x * x - y * y;
    if (reach < 0) return 0;
    final d = (direction & 7) * 2;
    return reach *
        reach *
        reach *
        reach *
        (_directions[d] * x + _directions[d + 1] * y);
  }

  static double at(double x, double y) {
    final skewed = (x + y) * _skew;
    final i = (x + skewed).floor(), j = (y + skewed).floor();
    final back = (i + j) * _unskew;
    final x0 = x - (i - back), y0 = y - (j - back);
    final i1 = x0 > y0 ? 1 : 0, j1 = 1 - i1;
    final x1 = x0 - i1 + _unskew, y1 = y0 - j1 + _unskew;
    final x2 = x0 - 1 + 2 * _unskew, y2 = y0 - 1 + 2 * _unskew;
    final a = i & 255, b = j & 255;
    return 70 *
        (_corner(_order[a + _order[b]], x0, y0) +
            _corner(_order[a + i1 + _order[b + j1]], x1, y1) +
            _corner(_order[a + 1 + _order[b + 1]], x2, y2));
  }
}
