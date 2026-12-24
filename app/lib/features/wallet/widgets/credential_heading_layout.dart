import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import 'credential_heading.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../../core/l10n/layout_words.dart';

double _textWidth(BuildContext context, String text, TextStyle style) {
  var effective = DefaultTextStyle.of(context).style.merge(style);
  if (MediaQuery.boldTextOf(context)) {
    effective = effective.copyWith(fontWeight: FontWeight.bold);
  }
  final painter = TextPainter(
    text: TextSpan(text: text, style: effective),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// The native display stays opaque and intact, including its currency suffix.
/// Only an overflowing amount gets a horizontal viewport; text scale is intact.
class CredentialSigningHeading extends StatelessWidget {
  const CredentialSigningHeading({
    super.key,
    required this.instruction,
    required this.headline,
    required this.amountDisplay,
    required this.availableWidth,
    this.error = false,
  });
  final String instruction, headline;
  final String? amountDisplay;
  final double availableWidth;
  final bool error;

  /// Public copy geometry shared with the form's final-keyboard fit budget.
  static double heightFor(
    BuildContext context, {
    required String instruction,
    required String headline,
    required String? amountDisplay,
    required double availableWidth,
  }) {
    double height(String text, TextStyle style, [double? width]) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: width ?? availableWidth);
      final result = painter.height;
      painter.dispose();
      return result;
    }

    final title = context.type.title;
    final scrolling =
        amountDisplay != null &&
        _textWidth(context, amountDisplay, title) > availableWidth;
    return height(instruction, context.type.titleSmall) +
        10 +
        (scrolling
            ? height(l10n.toSign, title) +
                  height(amountDisplay, title, double.infinity) +
                  10
            : height(headline, title));
  }

  @override
  Widget build(BuildContext context) {
    final style = context.type.title.copyWith(color: context.colors.ink);
    final display = amountDisplay;
    if (display == null ||
        _textWidth(context, display, style) <= availableWidth) {
      return VaultCredentialHeading(
        instruction: instruction,
        headline: headline,
        error: error,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          instruction,
          textAlign: TextAlign.center,
          style: context.type.titleSmall.copyWith(
            color: error ? context.colors.danger : context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: 10),
        Semantics(
          header: true,
          label: headline,
          explicitChildNodes: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExcludeSemantics(
                child: Text(
                  l10n.toSign,
                  textAlign: TextAlign.center,
                  style: style,
                ),
              ),
              _HeadingScrollLine(text: display, style: style),
            ],
          ),
        ),
      ],
    );
  }
}

/// Preserve ordinary title layout; exceptionally wide words remain whole.
class CredentialTitle extends StatelessWidget {
  const CredentialTitle(this.text, {super.key, required this.availableWidth});
  final String text;
  final double availableWidth;

  @override
  Widget build(BuildContext context) {
    final style = context.type.title.copyWith(color: context.colors.ink);
    final words = text.split(' ');
    if (!layoutWords(text)
        .any((word) => _textWidth(context, word, style) > availableWidth)) {
      return Semantics(
        header: true,
        child: Text(text, textAlign: TextAlign.center, style: style),
      );
    }
    return Semantics(
      header: true,
      label: text,
      explicitChildNodes: true,
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: _textWidth(context, ' ', style),
        children: [
          for (final word in words)
            if (_textWidth(context, word, style) > availableWidth)
              SizedBox(
                width: availableWidth,
                child: _HeadingScrollLine(text: word, style: style),
              )
            else
              ExcludeSemantics(child: Text(word, style: style)),
        ],
      ),
    );
  }
}

class _HeadingScrollLine extends StatefulWidget {
  const _HeadingScrollLine({required this.text, required this.style});
  final String text;
  final TextStyle style;
  @override
  State<_HeadingScrollLine> createState() => _HeadingScrollLineState();
}

class _HeadingScrollLineState extends State<_HeadingScrollLine> {
  final _scroll = ScrollController(keepScrollOffset: false);
  @override
  void didUpdateWidget(_HeadingScrollLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    // This viewport already sits inside the route's safe-area padding. Passing
    // that inset to the local scrollbar would move its track over the glyphs.
    child: MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        trackVisibility: true,
        scrollbarOrientation: ScrollbarOrientation.bottom,
        thickness: 3,
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            // Keep the scroll viewport's semantic actions. Only duplicate visual
            // speech is excluded; its full unchanged label belongs to the heading.
            child: ExcludeSemantics(
              child: Text(
                widget.text,
                style: widget.style,
                textDirection: TextDirection.ltr,
                softWrap: false,
                maxLines: 1,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }
}
