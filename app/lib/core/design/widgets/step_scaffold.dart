// Adapted from Nikita’s Vault UI: lib/core/widgets/step_scaffold.dart.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../copy/screen_copy.dart';
import '../../copy/shell_copy.dart';
import '../accessibility/vault_semantic_ids.dart';
import '../motion/vault_motion.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'pressable.dart';
import 'balanced_text.dart';
import '../motion/reveal.dart';
import 'step_progress.dart';
import '../theme/vault_icons.dart';

/// The frame every setup screen shares: a back button and progress at the
/// top, a title, scrolling content, and a dock holding the actions.
///
/// Content scrolls under a soft fade above the dock instead of a hard line.
class StepScaffold extends StatelessWidget {
  const StepScaffold({
    super.key,
    this.progress,
    this.eyebrow,
    this.title,
    this.navigationTitle,
    this.titleMaxWidth,
    this.titleStyle,
    this.headingGap = 28,
    this.subtitle,
    this.content = const [],
    this.actions = const [],
    this.showBack = true,
    this.centered = false,
    this.animateContent = true,
    this.hero,
    this.body,
    this.close = false,
    this.closeIdentifier,
    this.onClose,
    this.onBack,
    this.handlesSystemBack = true,
  }) : assert(!close || onClose != null);

  final StepPosition? progress;
  final String? eyebrow;
  final String? title;

  /// A compact destination title beside Back, independent of a setup heading.
  final String? navigationTitle;
  final double? titleMaxWidth;
  final TextStyle? titleStyle;
  final double headingGap;
  final String? subtitle;
  final List<Widget> content;
  final List<Widget> actions;
  final bool showBack;

  /// Centre [content] as well (result and prompt screens). The heading
  /// (eyebrow, title, subtitle) is always centred.
  final bool centered;

  /// Opt out when content already owns its reveal, such as a live QR surface.
  final bool animateContent;

  /// Optional mark above the title (result badge, illustration).
  final Widget? hero;

  /// A full-height body that lays itself out in the space above the dock
  /// (PIN screens). When set, it replaces the scrolling header and [content].
  final Widget? body;

  /// Show a round close (✕) button instead of the back chevron: for screens
  /// that end a task (review, QR, results) rather than step back in one.
  final bool close;
  final String? closeIdentifier;

  /// What close does. Defaults to popping this screen.
  final VoidCallback? onClose;

  /// What going back does: Android's system back and the iOS edge swipe.
  ///
  /// Unset, back plays the top-bar button: [onClose] on a close screen,
  /// otherwise it pops this screen. Set it where back means something else,
  /// such as stepping back inside the screen.
  final VoidCallback? onBack;

  /// The product shell already owns Back for its state-machine pages.
  final bool handlesSystemBack;

  /// Tasks without setup progress or an illustration use a navigation title.
  bool get titleInBar =>
      progress == null && hero == null && body == null && title != null;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final align = centered
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    const textAlign = TextAlign.center;
    // The heading is centred on every screen, whatever the content does.
    Widget heading(Widget child) =>
        Align(alignment: Alignment.center, child: child);

    var revealIndex = 0;
    final header = <Widget>[
      if (hero != null) ...[
        heading(hero!),
        const SizedBox(height: VaultSpace.lg),
      ],
      if (eyebrow != null)
        Reveal(
          index: revealIndex++,
          child: heading(
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: BalancedText(
                eyebrow!,
                textAlign: textAlign,
                style: t.footnote.copyWith(
                  color: c.inkSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      if (title != null && !titleInBar)
        Reveal(
          index: revealIndex++,
          child: heading(
            Semantics(
              header: true,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: titleMaxWidth ?? double.infinity,
                ),
                child: BalancedText(
                  title!,
                  semanticsLabel: title!.replaceAll('\n', ' '),
                  textAlign: textAlign,
                  style: (titleStyle ?? t.title).copyWith(color: c.ink),
                ),
              ),
            ),
          ),
        ),
      if (subtitle != null)
        Reveal(
          index: revealIndex++,
          child: heading(
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: BalancedText(
                subtitle!,
                textAlign: textAlign,
                style: t.body.copyWith(color: c.inkSecondary),
              ),
            ),
          ),
        ),
    ];

    final back = close ? onClose : onBack;
    final topInset = MediaQuery.paddingOf(context).top;
    final barTitle = navigationTitle ?? (titleInBar ? title : null);
    final barHeight = _TopBar.heightFor(context, barTitle);
    final under = topInset + barHeight;
    final page = AnnotatedRegion<SystemUiOverlayStyle>(
      value: c.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: c.canvas,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: MediaQuery.removePadding(
                        context: context,
                        removeTop: true,
                        child: body != null
                            ? Padding(
                                padding: EdgeInsets.only(top: under),
                                child: body!,
                              )
                            : _EdgeFade(
                                topExtent: under + 12,
                                bottom: actions.isNotEmpty,
                                child: SingleChildScrollView(
                                  padding: EdgeInsets.fromLTRB(
                                    VaultSpace.page,
                                    under + 16,
                                    VaultSpace.page,
                                    40,
                                  ),
                                  child: Column(
                                    crossAxisAlignment: align,
                                    children: [
                                      ...header,
                                      if (header.isNotEmpty &&
                                          content.isNotEmpty)
                                        SizedBox(height: headingGap),
                                      for (final child in content)
                                        Reveal(
                                          index: revealIndex++,
                                          enabled: animateContent,
                                          child: child,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
                    ),
                    Positioned(
                      top: topInset,
                      left: 0,
                      right: 0,
                      child: _TopBar(
                        height: barHeight,
                        title: barTitle,
                        showBack: showBack,
                        progress: progress,
                        close: close,
                        closeIdentifier: closeIdentifier,
                        onAction: close ? onClose : onBack,
                      ),
                    ),
                  ],
                ),
              ),
              if (actions.isNotEmpty) Dock(children: actions),
            ],
          ),
        ),
      ),
    );
    if (!handlesSystemBack || back == null) return page;
    // Back is taken over here, so it does exactly what the screen says and
    // never just drops the screen with its task half done.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: VaultIosEdgeBack(enabled: true, onBack: back, child: page),
    );
  }
}

/// Masks scrolling content beneath the floating bar and above the action dock.
class _EdgeFade extends StatelessWidget {
  const _EdgeFade({
    required this.topExtent,
    required this.bottom,
    required this.child,
  });

  final double topExtent;
  final bool bottom;
  final Widget child;

  static double _shown(double t, {required bool deep}) {
    final weighted = deep ? math.pow(t, 2.2).toDouble() : t;
    return weighted * weighted * (3 - 2 * weighted);
  }

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (rect) {
      const solid = Color(0xFFFFFFFF);
      final bottomExtent = bottom ? 32.0 : 0.0;
      if (rect.height <= topExtent + bottomExtent) {
        return const LinearGradient(colors: [solid, solid]).createShader(rect);
      }
      final colors = <Color>[];
      final stops = <double>[];
      for (var i = 0; i <= 12; i++) {
        final t = i / 12;
        colors.add(solid.withValues(alpha: _shown(t, deep: topExtent > 48)));
        stops.add(t * topExtent / rect.height);
      }
      if (bottom) {
        for (var i = 0; i <= 12; i++) {
          final t = i / 12;
          colors.add(solid.withValues(alpha: _shown(1 - t, deep: false)));
          stops.add(1 - (1 - t) * bottomExtent / rect.height);
        }
      } else {
        colors.add(solid);
        stops.add(1);
      }
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: colors,
        stops: stops,
      ).createShader(rect);
    },
    child: child,
  );
}

/// Bottom action area, padded for the home indicator.
class Dock extends StatelessWidget {
  const Dock({super.key, required this.children});

  final List<Widget> children;

  static const gap = VaultSpace.sm;

  @override
  Widget build(BuildContext context) {
    // The safe-area padding shrinks to nothing as the keyboard rises over the
    // home indicator. Taking the larger of the two keeps that one smooth
    // move; switching at zero made the actions jump 16pt in a single frame.
    final bottom = math.max(
      MediaQuery.paddingOf(context).bottom,
      VaultSpace.md,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(VaultSpace.page, 4, VaultSpace.page, bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: gap),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.showBack,
    required this.progress,
    this.close = false,
    this.closeIdentifier,
    this.onAction,
    required this.height,
    this.title,
  });

  final bool showBack;
  final StepPosition? progress;
  final bool close;
  final String? closeIdentifier;
  final VoidCallback? onAction;
  final String? title;
  final double height;

  static double heightFor(BuildContext context, String? title) {
    if (title == null) return 52;
    final painter =
        TextPainter(
          text: TextSpan(
            text: title,
            style: MediaQuery.boldTextOf(context)
                ? context.type.headline.copyWith(fontWeight: FontWeight.bold)
                : context.type.headline,
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(
          maxWidth: math.max(
            1,
            MediaQuery.sizeOf(context).width -
                MediaQuery.paddingOf(context).horizontal -
                116,
          ),
        );
    final height = math.max(52.0, painter.height + 12);
    painter.dispose();
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final canPop =
        showBack &&
        (onAction != null || (ModalRoute.of(context)?.canPop ?? false));
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            SizedBox(
              width: 48,
              child: close
                  ? CloseButtonRound(
                      identifier: closeIdentifier,
                      onPressed: onAction,
                    )
                  : canPop
                  ? BackChevron(onPressed: onAction)
                  : null,
            ),
            Expanded(
              child: Center(
                child: progress != null
                    ? StepProgress(position: progress!)
                    : title == null
                    ? null
                    : Semantics(
                        header: true,
                        child: Text(
                          title!,
                          textAlign: TextAlign.center,
                          style: context.type.headline.copyWith(
                            color: context.colors.ink,
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 48),
          ],
        ),
      ),
    );
  }
}

/// Round back button. On iOS the edge swipe  does the same.
class BackChevron extends StatelessWidget {
  const BackChevron({super.key, this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final apple = Theme.of(context).platform == TargetPlatform.iOS;
    return Pressable(
      identifier: VaultSemanticIds.actionBack,
      semanticLabel: ShellCopy.back,
      scale: 0.92,
      onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
      builder: (context, pressed) => SizedBox.square(
        dimension: 48,
        child: Center(
          child: Container(
            width: 40,
            height: 40,
            decoration: _roundButton(c, pressed: pressed),
            child: Icon(
              apple ? VaultIcons.back : VaultIcons.backAndroid,
              size: VaultIcons.backSize,
              color: c.ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// Round close button, the twin of [BackChevron], for screens that finish or
/// cancel a task.
class CloseButtonRound extends StatelessWidget {
  const CloseButtonRound({
    super.key,
    this.identifier,
    this.onPressed,
    this.semanticLabel = ScreenCopy.close,
    this.enabled = true,
  });

  final String? identifier;
  final VoidCallback? onPressed;
  final String semanticLabel;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      identifier: identifier,
      semanticLabel: semanticLabel,
      scale: 0.92,
      onPressed: enabled
          ? onPressed ?? () => Navigator.of(context).maybePop()
          : null,
      builder: (context, pressed) => SizedBox.square(
        dimension: 48,
        child: Center(
          child: Container(
            width: 40,
            height: 40,
            decoration: _roundButton(c, pressed: pressed, enabled: enabled),
            child: Icon(
              VaultIcons.close,
              size: 20,
              color: enabled ? c.ink : c.inkSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

BoxDecoration _roundButton(
  VaultColors c, {
  required bool pressed,
  bool enabled = true,
}) => BoxDecoration(
  color: pressed || !enabled ? c.surfaceSunken : c.surface,
  shape: BoxShape.circle,
  boxShadow: enabled ? VaultShadows.raised(c) : null,
);
