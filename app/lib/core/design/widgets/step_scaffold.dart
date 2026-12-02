// Adapted from Nikita’s Vault UI: lib/core/widgets/step_scaffold.dart.
// Source SHA-256: a7e663b0d226c10bfee87555d59f59fd187e5d185c3ae28e62cac46d4532145e.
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
    this.grouped = false,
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

  /// A grouped page (settings): the light grey page that raised white cards
  /// sit on. The top-bar button becomes a raised white circle to match, and
  /// content fades out under the top bar instead of meeting a hard edge.
  final bool grouped;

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
              child: Text(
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
      if (title != null)
        Reveal(
          index: revealIndex++,
          child: heading(
            Semantics(
              header: true,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: titleMaxWidth ?? double.infinity,
                ),
                child: Text(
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
              child: Text(
                subtitle!,
                textAlign: textAlign,
                style: t.body.copyWith(color: c.inkSecondary),
              ),
            ),
          ),
        ),
    ];

    final back = close ? onClose : onBack;
    final page = AnnotatedRegion<SystemUiOverlayStyle>(
      value: c.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: grouped ? c.canvas : c.canvas,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _TopBar(
                showBack: showBack,
                progress: progress,
                title: navigationTitle,
                close: close,
                closeIdentifier: closeIdentifier,
                onAction: back,
                raised: grouped,
              ),
              if (body != null)
                Expanded(child: body!)
              else
                Expanded(
                  child: _EdgeFade(
                    enabled: actions.isNotEmpty,
                    top: grouped,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(
                        VaultSpace.page,
                        12,
                        VaultSpace.page,
                        40,
                      ),
                      child: Column(
                        crossAxisAlignment: align,
                        children: [
                          ...header,
                          if (header.isNotEmpty && content.isNotEmpty)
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

/// Fades scrolling content out over its last 32pt, where it meets the dock.
/// The content itself is masked, so nothing is painted over empty background.
///
/// With [top], it also fades out over its first 12pt, under the top bar.
class _EdgeFade extends StatelessWidget {
  const _EdgeFade({
    required this.enabled,
    required this.child,
    this.top = false,
  });

  final bool enabled;
  final bool top;
  final Widget child;

  static const _height = 32.0;
  static const _topHeight = 12.0;

  @override
  Widget build(BuildContext context) {
    if (!enabled && !top) return child;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          top ? const Color(0x00FFFFFF) : const Color(0xFFFFFFFF),
          const Color(0xFFFFFFFF),
          const Color(0xFFFFFFFF),
          enabled ? const Color(0x00FFFFFF) : const Color(0xFFFFFFFF),
        ],
        stops: [
          0,
          math.min(0.5, _topHeight / rect.height),
          math.max(0.5, 1 - _height / rect.height),
          1,
        ],
      ).createShader(rect),
      child: child,
    );
  }
}

/// Bottom action area, padded for the home indicator.
class Dock extends StatelessWidget {
  const Dock({super.key, required this.children});

  final List<Widget> children;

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
            if (i > 0) const SizedBox(height: 6),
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
    this.title,
    this.close = false,
    this.closeIdentifier,
    this.onAction,
    this.raised = false,
  });

  final bool showBack;
  final StepPosition? progress;
  final String? title;
  final bool close;
  final String? closeIdentifier;
  final VoidCallback? onAction;
  final bool raised;

  @override
  Widget build(BuildContext context) {
    final canPop =
        showBack &&
        (onAction != null || (ModalRoute.of(context)?.canPop ?? false));
    return SizedBox(
      height: 52,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            SizedBox(
              width: 48,
              child: close
                  ? CloseButtonRound(
                      identifier: closeIdentifier,
                      onPressed: onAction,
                      raised: raised,
                    )
                  : canPop
                  ? BackChevron(onPressed: onAction, raised: raised)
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
  const BackChevron({super.key, this.onPressed, this.raised = false});

  final VoidCallback? onPressed;

  /// On a grouped page: a white circle with the surface shadow.
  final bool raised;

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
            decoration: _roundButton(c, pressed: pressed, raised: raised),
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
    this.raised = false,
  });

  final String? identifier;
  final VoidCallback? onPressed;

  /// On a grouped page: a white circle with the surface shadow.
  final bool raised;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      identifier: identifier,
      semanticLabel: ScreenCopy.close,
      scale: 0.92,
      onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
      builder: (context, pressed) => SizedBox.square(
        dimension: 48,
        child: Center(
          child: Container(
            width: 40,
            height: 40,
            decoration: _roundButton(c, pressed: pressed, raised: raised),
            child: Icon(VaultIcons.close, size: 20, color: c.ink),
          ),
        ),
      ),
    );
  }
}

BoxDecoration _roundButton(
  VaultColors c, {
  required bool pressed,
  required bool raised,
}) => raised
    ? BoxDecoration(
        color: pressed ? c.surfaceSunken : c.surface,
        shape: BoxShape.circle,
        boxShadow: VaultShadows.raised(c),
      )
    : BoxDecoration(
        color: pressed ? c.surfacePressed : c.surface,
        shape: BoxShape.circle,
      );
