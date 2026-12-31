// Adapted from Nikita’s Vault UI: lib/core/widgets/result_scaffold.dart.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';
import 'balanced_text.dart';
import 'balanced_title.dart';
import 'edge_fade.dart';
import '../motion/reveal.dart';
import 'step_progress.dart';
import 'step_scaffold.dart';
import '../accessibility/vault_semantic_ids.dart';

/// A screen that reports an outcome that stops the person (a request
/// refused, an address that is not theirs, a check failed) and offers what
/// to do next.
///
/// One layout for all of them, in two groups:
///
///  * the picture directly over the title and the line under it, centred
///    together in the room above the foot;
///  * an [assurance] ("Nothing was signed."), in the colour for good news,
///    directly over the actions, where it is seen at the moment of deciding.
///
/// Titles scale up to 1.5x, and shrink further only when a word would
/// otherwise break, so their words fit a narrow phone. Other text
/// keeps the system scaler. If the words leave the picture less than its own
/// height, the picture is drawn smaller; if they don't fit at all (large
/// text, a short phone) the groups stack and the page scrolls.
class ResultScaffold extends StatelessWidget {
  const ResultScaffold({
    super.key,
    required this.hero,
    required this.title,
    required this.detail,
    required this.actions,
    this.titleStyle,
    this.navigationTitle,
    this.assurance,
    this.progress,
    this.showBack = false,
    this.close = false,
    this.closeIdentifier = VaultSemanticIds.actionClose,
    this.onClose,
    this.onBack,
    this.handlesSystemBack = true,
    this.supplement,
    this.announceTitle = true,
  });

  /// The picture: a [ResultBadge], or the logo.
  final Widget hero;
  final String title;
  final bool announceTitle;

  /// The title's type, for a brand moment (the serif); the title role
  /// unless set.
  final TextStyle? titleStyle;
  final String? navigationTitle;

  /// The line under the title: what to do about it.
  final String detail;

  /// One fact to be sure of, shown with a shield right over the actions.
  final String? assurance;

  final List<Widget> actions;

  final StepPosition? progress;
  final bool showBack;
  final bool close;
  final String closeIdentifier;

  /// The existing terminal exit, also used by system Back and an optional X.
  final VoidCallback? onClose;
  final VoidCallback? onBack;
  final bool handlesSystemBack;

  /// Product-only inline diagnostics stay in the scroll body.
  final Widget? supplement;

  /// Between the bar and the picture.
  static const double _heroTop = VaultSpace.lg;

  /// Between the picture and the title when they are centred together.
  static const double _heroGap = 28;

  /// Between the title and the line under it: one group, so well under the
  /// room that separates the groups.
  static const double _titleGap = 20;

  /// Under the assurance, before the actions' own padding: its own line,
  /// clear of the buttons, not a caption of the first one.
  static const double _footGap = 36;

  /// The least room the picture is left with before the page gives up
  /// centring the words and stacks instead.
  static const double _heroLeast = 72;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final footGap =
        actions.isEmpty && Theme.of(context).platform == TargetPlatform.android
        ? StepScaffold.scrollBottomFor(context)
        : _footGap;
    final titleScaler = MediaQuery.textScalerOf(context)
        .clamp(maxScaleFactor: 1.5);
    final titleStyle = (this.titleStyle ?? t.title).copyWith(color: c.ink);
    TextStyle fittedTitle(double width) => balancedTitleLayout(
      title: title,
      style: titleStyle,
      scaler: titleScaler,
      direction: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
      maxWidth: width,
      bold: MediaQuery.boldTextOf(context),
    ).style;
    // Not small print: it says what to do, so it is set large, in the ink,
    // a step heavier than body text.
    final detailStyle = t.lead.copyWith(
      color: c.ink,
      fontWeight: FontWeight.w500,
    );
    final assuranceStyle = t.titleSmall.copyWith(
      color: c.ok,
      fontWeight: FontWeight.w600,
    );

    final picture = Reveal(replayOnReturn: false, child: hero);
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Reveal(
          replayOnReturn: false,
          index: 2,
          child: Semantics(
            header: true,
            liveRegion: announceTitle,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: titleScaler),
              child: LayoutBuilder(
                builder: (context, box) => BalancedText(
                  title,
                  textAlign: TextAlign.center,
                  style: fittedTitle(box.maxWidth),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: _titleGap),
        Reveal(
          replayOnReturn: false,
          index: 4,
          child: BalancedText(
            detail,
            textAlign: TextAlign.center,
            style: detailStyle,
          ),
        ),
      ],
    );
    final foot = assurance == null
        ? SizedBox(width: double.infinity, height: footGap)
        : Padding(
            padding: EdgeInsets.only(bottom: footGap),
            child: Reveal(
              replayOnReturn: false,
              index: 6,
              child: _Assurance(assurance!, style: assuranceStyle),
            ),
          );

    return StepScaffold(
      progress: progress,
      navigationTitle: navigationTitle,
      showBack: showBack,
      close: close,
      closeIdentifier: closeIdentifier,
      onClose: onClose,
      onBack: onClose ?? onBack,
      handlesSystemBack: handlesSystemBack,
      actions: actions,
      body: LayoutBuilder(
        builder: (context, room) {
          // How tall the words and the foot will be, to know whether the
          // words can have the middle of the page.
          final scaler = MediaQuery.textScalerOf(context);
          final width = math.max(0.0, room.maxWidth - 2 * VaultSpace.page);
          double heightOf(
            String text,
            TextStyle style, {
            TextScaler? textScaler,
          }) {
            final painter = TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: textScaler ?? scaler,
            )..layout(maxWidth: width);
            final height = painter.height;
            painter.dispose();
            return height;
          }

          final wordsHeight =
              heightOf(title, fittedTitle(width), textScaler: titleScaler) +
              _titleGap +
              heightOf(detail, detailStyle);
          final footHeight = assurance == null
              ? footGap
              : math.max(
                      heightOf(assurance!, assuranceStyle),
                      _Assurance.iconSize,
                    ) +
                    footGap;
          // Only plain results can be sized from the text alone.
          final fitsFixedLayout =
              supplement == null &&
              room.maxHeight - footHeight >=
                  _heroTop + _heroLeast + _heroGap + wordsHeight;

          if (fitsFixedLayout) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: VaultSpace.page),
              child: Column(
                children: [
                  // The picture stands directly over the words and the two
                  // are centred together in the room above the foot, so a
                  // small badge never floats far above a short title.
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: _heroTop),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          // Smaller if the words leave it less than its size.
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: picture,
                            ),
                          ),
                          const SizedBox(height: _heroGap),
                          words,
                        ],
                      ),
                    ),
                  ),
                  foot,
                ],
              ),
            );
          }
          // Let inline details take their actual height, even while expanding.
          // Centre the group in spare space and scroll only when it overflows.
          final beforeFoot = supplement == null
              ? VaultSpace.xl
              : assurance == null
              ? 0.0
              : VaultSpace.lg;
          final available = room.maxHeight - _heroTop - footHeight - beforeFoot;
          return EdgeFade.whenScrollable(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: VaultSpace.page),
              child: Column(
                children: [
                  const SizedBox(width: double.infinity, height: _heroTop),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(0, available),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        picture,
                        const SizedBox(height: _heroGap),
                        words,
                        if (supplement != null) ...[
                          const SizedBox(height: VaultSpace.xl),
                          supplement!,
                        ],
                      ],
                    ),
                  ),
                  SizedBox(height: beforeFoot),
                  foot,
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// A fact to be sure of, with a shield, in the colour for good news: plain
/// words on the page, right over the actions.
class _Assurance extends StatelessWidget {
  const _Assurance(this.text, {required this.style});

  final String text;
  final TextStyle style;

  static const double iconSize = 26;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(VaultIcons.shield, size: iconSize, color: style.color),
          const SizedBox(width: VaultSpace.xs),
          Flexible(
            child: BalancedText(
              text,
              textAlign: TextAlign.center,
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}
