// Vizor Vault 2026-11-30 prototype, lib/core/widgets/balanced_text.dart.
// Source SHA-256: 6317f0cbc815f396b5f6468dfb7a25e444d00c358c813f0884e61d470684657a.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../l10n/layout_words.dart';

/// A short paragraph, set so its lines break well.
///
/// Text that fits on one line is left alone. Text that needs more is tidied
/// in this order:
///
///  1. Product names stay in one piece ("Vizor Wallet" never splits across
///     two lines), and a separating dot ("a · b") never starts a line.
///  2. If it is made of sentences that can each take a line of their own,
///     in the number of lines the text needs anyway, it breaks between the
///     sentences: "Wrong PIN adds wait time only." / "Vizor Vault never
///     erases itself."
///  3. Otherwise the lines are evened out, so no last line is left holding a
///     single word.
///
/// Line breaks written into the text are kept as they are. Long passages
/// (more than [_maxLines] lines) are left to wrap naturally: evening them
/// out would only make them narrow.
///
/// It is a [Text], with the same arguments, and can replace one wherever a
/// title, a caption or a note may wrap. It measures itself, so it can't sit
/// under a widget that asks for intrinsic sizes (IntrinsicHeight, a table).
class BalancedText extends Text {
  const BalancedText(
    super.data, {
    super.key,
    super.style,
    super.textAlign,
    super.maxLines,
    super.overflow,
    super.softWrap,
    super.semanticsLabel,
  });

  static const int _maxLines = 4;

  /// How many times a paragraph's text has been laid out to find its lines,
  /// counted for tests.
  @visibleForTesting
  static int debugLayouts = 0;

  /// Names that must not break across lines.
  static const _names = ['Vizor Wallet', 'Vizor Vault'];

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    var effective = style == null || style!.inherit
        ? defaults.style.merge(style)
        : style!;
    if (MediaQuery.boldTextOf(context)) {
      effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final align = textAlign ?? defaults.textAlign ?? TextAlign.start;
    return _Balanced(
      data: data!,
      style: effective,
      textAlign: align,
      maxLines: maxLines ?? defaults.maxLines,
      overflow: overflow ?? effective.overflow ?? defaults.overflow,
      softWrap: softWrap ?? defaults.softWrap,
      semanticsLabel: semanticsLabel ?? data!,
      direction: Directionality.of(context),
      scaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    );
  }
}

class _Balanced extends StatefulWidget {
  const _Balanced({
    required this.data,
    required this.style,
    required this.textAlign,
    required this.maxLines,
    required this.overflow,
    required this.softWrap,
    required this.semanticsLabel,
    required this.direction,
    required this.scaler,
    required this.locale,
  });

  final String data;
  final TextStyle style;
  final TextAlign textAlign;
  final int? maxLines;
  final TextOverflow overflow;
  final bool softWrap;
  final String semanticsLabel;
  final TextDirection direction;
  final TextScaler scaler;

  /// Picks Simplified Chinese shapes for shared Han characters.
  final Locale? locale;

  @override
  State<_Balanced> createState() => _BalancedState();
}

/// What a text was shaped into for one width: the string to draw and, when
/// its lines were evened out, the width that evens them.
typedef _Shape = ({String text, double? width});

class _BalancedState extends State<_Balanced> {
  // The last answer, kept so a rebuild at the same width costs nothing.
  double? _forWidth;
  _Shape? _shape;

  /// Answers already worked out, for every paragraph on any screen: a screen
  /// that opens again, or another with the same words, finds its lines here
  /// instead of laying its text out over and over on its first frame. The
  /// oldest are dropped past [_cacheSize].
  static final _cache = <Object, _Shape>{};
  static const _cacheSize = 256;

  _Shape _cachedShapeFor(double maxWidth) {
    final w = widget;
    final key = (
      w.data,
      w.style,
      w.scaler,
      w.direction,
      w.maxLines,
      w.softWrap,
      w.locale,
      maxWidth,
    );
    final known = _cache.remove(key);
    if (known != null) return _cache[key] = known; // most recent last
    final shape = _shapeFor(maxWidth);
    _cache[key] = shape;
    if (_cache.length > _cacheSize) _cache.remove(_cache.keys.first);
    return shape;
  }

  @override
  void didUpdateWidget(_Balanced old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data ||
        old.style != widget.style ||
        old.scaler != widget.scaler ||
        old.direction != widget.direction ||
        old.maxLines != widget.maxLines ||
        old.softWrap != widget.softWrap ||
        old.locale != widget.locale) {
      _shape = null;
    }
  }

  ({int lines, double width, double total}) _measure(
    String text,
    double maxWidth,
  ) {
    assert(() {
      BalancedText.debugLayouts++;
      return true;
    }());
    final painter = TextPainter(
      text: TextSpan(text: text, style: widget.style),
      textDirection: widget.direction,
      textScaler: widget.scaler,
      locale: widget.locale,
    )..layout(maxWidth: maxWidth);
    final metrics = painter.computeLineMetrics();
    var widest = 0.0;
    var total = 0.0;
    for (final line in metrics) {
      if (line.width > widest) widest = line.width;
      total += line.width;
    }
    painter.dispose();
    return (lines: metrics.length, width: widest, total: total);
  }

  _Shape _shapeFor(double maxWidth) {
    final data = widget.data;
    // Breaks the writer put in are the writer's.
    if (!widget.softWrap || widget.maxLines == 1 || data.contains('\n')) {
      return (text: data, width: null);
    }
    if (_measure(data, maxWidth).lines <= 1) return (text: data, width: null);

    var bound = data;
    for (final name in BalancedText._names) {
      // Keep a fitting name together; otherwise break between its words,
      // rather than inside a word at an enlarged system text size.
      if (bound.contains(name) &&
          _measure(name, double.infinity).width <= maxWidth) {
        bound = bound.replaceAll(name, name.replaceAll(' ', '\u00A0'));
      }
    }
    // A separating dot stays with what comes before it: it may end a line,
    // never start one.
    bound = bound.replaceAll(' · ', '\u00A0· ');
    final natural = _measure(bound, maxWidth);
    if (natural.lines <= 1 || natural.lines > BalancedText._maxLines) {
      return (text: bound, width: null);
    }

    final bySentence = _sentenceLines(bound, natural.lines, maxWidth);
    if (bySentence != null) return (text: bySentence, width: null);

    // Narrow the box until one more squeeze would add a line: that width
    // shares the words evenly between the lines. It lies between the words
    // shared out exactly (their whole width over the lines) and the widest
    // line as the text falls by itself, so the search starts there: a few
    // layouts, not a dozen.
    // Balancing may shorten a line, but must not turn a fitting word into
    // character fragments at a larger system text size.
    var widestWord = 0.0;
    // Nonbreaking spaces bind a fitting product name (or separating dot).
    // Measure that whole group as one unit when finding the minimum width.
    for (final word in layoutWords(bound)) {
      widestWord = math.max(widestWord, _measure(word, double.infinity).width);
    }
    var low = math.max(
      math.min(widestWord, maxWidth),
      natural.total / natural.lines - 1,
    );
    var high = math.min(maxWidth, natural.width.ceilToDouble() + 1);
    high = math.max(low, high);
    for (var i = 0; i < 12 && high - low > 1; i++) {
      final mid = (low + high) / 2;
      if (_measure(bound, mid).lines <= natural.lines) {
        high = mid;
      } else {
        low = mid;
      }
    }
    return (text: bound, width: high.ceilToDouble());
  }

  /// The text with a break between sentences, when its sentences can be
  /// dealt out over exactly [lines] lines with every line fitting. Of the
  /// ways that fit, the most even wins.
  String? _sentenceLines(String text, int lines, double maxWidth) {
    final sentences = text
        .split(RegExp(r'(?<=[.!?…])\s+|(?<=[。！？])(?=[^”’）])'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (sentences.length < lines || lines < 2) return null;

    String? best;
    var bestWidth = double.infinity;
    // Where each line after the first starts, as an index into [sentences].
    void deal(List<int> starts) {
      if (starts.length == lines - 1) {
        final cuts = [0, ...starts, sentences.length];
        var widest = 0.0;
        final out = <String>[];
        for (var i = 0; i < lines; i++) {
          final line = sentences
              .sublist(cuts[i], cuts[i + 1])
              .join(text.contains('。') ? '' : ' ');
          final measured = _measure(line, double.infinity).width;
          if (measured > maxWidth) return;
          if (measured > widest) widest = measured;
          out.add(line);
        }
        if (widest < bestWidth) {
          bestWidth = widest;
          best = out.join('\n');
        }
        return;
      }
      final from = starts.isEmpty ? 1 : starts.last + 1;
      for (var next = from; next < sentences.length; next++) {
        deal([...starts, next]);
      }
    }

    deal(const []);
    return best;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final maxWidth = box.maxWidth;
        var shape = (text: widget.data, width: null as double?);
        if (maxWidth.isFinite && maxWidth > 0) {
          if (_shape == null || _forWidth != maxWidth) {
            _shape = _cachedShapeFor(maxWidth);
            _forWidth = maxWidth;
          }
          shape = _shape!;
        }
        // Drawn below the Text layer, so the words as written stay this
        // widget's own text (for tests and for screen readers), whatever the
        // breaks, and are found once.
        final Widget text = Semantics(
          label: widget.semanticsLabel,
          child: ExcludeSemantics(
            child: RichText(
              text: TextSpan(text: shape.text, style: widget.style),
              textAlign: widget.textAlign,
              textDirection: widget.direction,
              textScaler: widget.scaler,
              locale: widget.locale,
              maxLines: widget.maxLines,
              overflow: widget.overflow,
              softWrap: widget.softWrap,
            ),
          ),
        );
        // Unchanged text keeps the size text has by itself.
        if (shape.text == widget.data && shape.width == null) return text;
        final alignment = switch (widget.textAlign) {
          TextAlign.center => Alignment.center,
          TextAlign.right => Alignment.centerRight,
          TextAlign.end => AlignmentDirectional.centerEnd,
          _ => AlignmentDirectional.centerStart,
        };
        // Text that wraps fills the width it was given. So does this, with
        // the tidied lines placed inside by their alignment: centred text
        // stays centred wherever it sits.
        return SizedBox(
          width: maxWidth,
          child: Align(
            alignment: alignment,
            // As tall as the text and no taller: left to itself an Align
            // takes all the height it is offered.
            heightFactor: 1,
            child: shape.width == null
                ? text
                : SizedBox(width: shape.width, child: text),
          ),
        );
      },
    );
  }
}
