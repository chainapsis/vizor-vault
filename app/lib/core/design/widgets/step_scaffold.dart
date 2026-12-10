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
import 'edge_fade.dart';
import '../motion/reveal.dart';
import 'step_progress.dart';
import 'vault_icon.dart';
import 'vault_toast.dart';
import 'keyboard_inset_motion.dart';
import 'keyboard_dismiss_dock.dart';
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
    this.dockHorizontalPadding = VaultSpace.page,
    this.showBack = true,
    this.centered = false,
    this.animateContent = true,
    this.animateHeading = true,
    this.hero,
    this.body,
    this.close = false,
    this.closeIdentifier,
    this.onClose,
    this.onBack,
    this.backFenced = false,
    this.handlesSystemBack = true,
    this.navigationControl,
    this.navigationAtEnd = false,
    this.trailing,
    this.bodyTopOverlap = 0,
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
  final double dockHorizontalPadding;
  final bool showBack;

  /// Centre [content] as well (result and prompt screens). The heading
  /// (eyebrow, title, subtitle) is always centred.
  final bool centered;

  /// Opt out when content already owns its reveal, such as a live QR surface.
  final bool animateContent;

  /// Disable when the heading stays in place while its contents update.
  final bool animateHeading;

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

  /// Retain Back's idle paint while a temporary operation blocks navigation.
  final bool backFenced;

  /// The product shell already owns Back for its state-machine pages.
  final bool handlesSystemBack;

  /// Presentation only; the caller retains the same action and semantics.
  final Widget? navigationControl;
  final bool navigationAtEnd;

  /// One page action in the top bar's end slot, such as a [HeaderIconButton].
  /// Ignored when the navigation control sits at the end.
  final Widget? trailing;

  /// A custom body may reuse empty top-bar space while the keyboard moves.
  final double bodyTopOverlap;

  // Keep paired with KeyboardToolbarHandler's 48pt control and 16pt IME gap.
  static const _iosKeyboardDismissExtent = 48.0 + 16.0;

  /// Keep undocked list endings above Android's navigation bar.
  static double scrollBottomFor(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.android
      ? math.max(40.0, Dock.restingBottomFor(context))
      : 40.0;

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
          enabled: animateHeading,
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
          enabled: animateHeading,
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
          enabled: animateHeading,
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
    final contentRevealStart = revealIndex;
    final page = Actions(
      actions: <Type, Action<Intent>>{
        EditableTextTapOutsideIntent:
            CallbackAction<EditableTextTapOutsideIntent>(
              onInvoke: (intent) {
                intent.focusNode.unfocus();
                return null;
              },
            ),
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: c.isDark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: Scaffold(
          backgroundColor: c.canvas,
          resizeToAvoidBottomInset: true,
          // Keep the reported IME metrics available to focus/reveal and dock
          // policy after Scaffold has already resized its body constraints.
          body: MediaQuery(
            data: MediaQuery.of(context),
            child: SafeArea(
              top: false,
              bottom: false,
              child: LayoutBuilder(
                builder: (context, pageBounds) => Column(
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, bodyBounds) {
                          final dockHeight =
                              pageBounds.maxHeight - bodyBounds.maxHeight;
                          final keyboard = MediaQuery.viewInsetsOf(context)
                              .bottom;
                          final controlReserve =
                              keyboard > 0 &&
                                  Theme.of(context).platform ==
                                      TargetPlatform.iOS
                              ? _iosKeyboardDismissExtent
                              : 0;
                          // Scaffold already avoids the IME. Only reserve any
                          // part of the iOS dismiss control above a short dock.
                          final controlOverlap = math.max(
                            0.0,
                            controlReserve - dockHeight,
                          );
                          return Padding(
                            padding: EdgeInsets.only(bottom: controlOverlap),
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  // Scrolling pixels stop below the pinned title and controls.
                                  top: math.max(0, under - bodyTopOverlap),
                                  child: MediaQuery.removePadding(
                                    context: context,
                                    removeTop: true,
                                    child:
                                        body ??
                                        EdgeFade(
                                          topExtent: 12,
                                          bottom: actions.isNotEmpty,
                                          child: SingleChildScrollView(
                                            padding: EdgeInsets.fromLTRB(
                                              VaultSpace.page,
                                              16,
                                              VaultSpace.page,
                                              actions.isEmpty
                                                  ? scrollBottomFor(context)
                                                  : 40,
                                            ),
                                            child: Column(
                                              crossAxisAlignment: align,
                                              children: [
                                                ...header,
                                                if (header.isNotEmpty &&
                                                    content.isNotEmpty)
                                                  SizedBox(height: headingGap),
                                                for (final (index, child)
                                                    in content.indexed)
                                                  Reveal(
                                                    index:
                                                        contentRevealStart +
                                                        index,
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
                                  child: VaultToastAnchor(
                                    child: _TopBar(
                                      height: barHeight,
                                      title: barTitle,
                                      showBack: showBack,
                                      progress: progress,
                                      close: close,
                                      closeIdentifier: closeIdentifier,
                                      onAction: close ? onClose : onBack,
                                      backFenced: backFenced,
                                      navigationControl: navigationControl,
                                      navigationAtEnd: navigationAtEnd,
                                      trailing: trailing,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    if (actions.isNotEmpty)
                      Dock(
                        horizontalPadding: dockHorizontalPadding,
                        children: actions,
                      ),
                  ],
                ),
              ),
            ),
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
        if (!didPop && !backFenced) back();
      },
      child: VaultIosEdgeBack(enabled: !backFenced, onBack: back, child: page),
    );
  }
}

/// Bottom action area, padded for the home indicator.
class Dock extends StatelessWidget {
  const Dock({
    super.key,
    required this.children,
    this.below,
    this.horizontalPadding = VaultSpace.page,
  });

  final List<Widget> children;
  final Widget? below;
  final double horizontalPadding;

  static const gap = VaultSpace.sm;
  static const belowGap = VaultSpace.xl;

  /// Android controls clear the navigation bar by 16pt; iOS keeps its inset.
  static double restingBottomFor(BuildContext context, {double? safeBottom}) =>
      math.max(
        (safeBottom ?? MediaQuery.viewPaddingOf(context).bottom) +
            (Theme.of(context).platform == TargetPlatform.android
                ? VaultSpace.md
                : 0),
        VaultSpace.md,
      );

  @override
  Widget build(BuildContext context) {
    // The resized scaffold places the last action 12pt above a docked IME,
    // matching Vizor's mobile footer. At rest also clear Android navigation.
    final restingBottom = restingBottomFor(context);
    final bottom =
        restingBottom +
        (12 - restingBottom) * KeyboardInsetScope.progressOf(context);
    return VaultToastAnchor(
      edge: VaultToastEdge.dock,
      child: Padding(
        padding: EdgeInsets.fromLTRB(0, 4, 0, bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: gap),
              if (i == children.length - 1)
                VaultKeyboardDismissDock(
                  centerAction: children.length > 1,
                  horizontalPadding: horizontalPadding,
                  child: children[i],
                )
              else
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                  child: children[i],
                ),
            ],
            if (below != null) ...[
              const SizedBox(height: belowGap),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                child: below!,
              ),
            ],
          ],
        ),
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
    this.backFenced = false,
    required this.height,
    this.title,
    this.navigationControl,
    this.navigationAtEnd = false,
    this.trailing,
  });

  final bool showBack;
  final StepPosition? progress;
  final bool close;
  final String? closeIdentifier;
  final VoidCallback? onAction;
  final bool backFenced;
  final String? title;
  final double height;
  final Widget? navigationControl;
  final bool navigationAtEnd;
  final Widget? trailing;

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
    final control =
        navigationControl ??
        (close
            ? CloseButtonRound(identifier: closeIdentifier, onPressed: onAction)
            : canPop
            ? BackChevron(onPressed: onAction, enabled: !backFenced)
            : null);
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            SizedBox(width: 48, child: navigationAtEnd ? null : control),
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
            SizedBox(width: 48, child: navigationAtEnd ? control : trailing),
          ],
        ),
      ),
    );
  }
}

/// Round back button. On iOS the edge swipe  does the same.
class BackChevron extends StatelessWidget {
  const BackChevron({
    super.key,
    this.onPressed,
    this.identifier = VaultSemanticIds.actionBack,
    this.semanticLabel = ShellCopy.back,
    this.enabled = true,
  });

  final VoidCallback? onPressed;
  final String identifier;
  final String semanticLabel;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final apple = Theme.of(context).platform == TargetPlatform.iOS;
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

/// A round top-bar action that matches [CloseButtonRound].
class HeaderIconButton extends StatelessWidget {
  const HeaderIconButton({
    super.key,
    required this.glyph,
    required this.semanticLabel,
    required this.onPressed,
    this.identifier,
  });

  final VaultGlyph glyph;
  final String semanticLabel;
  final VoidCallback? onPressed;
  final String? identifier;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onPressed != null;
    return Pressable(
      identifier: identifier,
      semanticLabel: semanticLabel,
      scale: 0.92,
      onPressed: onPressed,
      builder: (context, pressed) => SizedBox.square(
        dimension: 48,
        child: Center(
          child: Container(
            width: 40,
            height: 40,
            decoration: _roundButton(c, pressed: pressed, enabled: enabled),
            child: Center(
              child: VaultIcon(
                glyph,
                size: 20,
                color: enabled ? c.ink : c.inkSecondary,
              ),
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
