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
import 'vault_circular_button.dart';
import 'balanced_text.dart';
import 'edge_fade.dart';
import '../motion/reveal.dart';
import 'step_progress.dart';
import 'vault_icon.dart';
import 'vault_sheet.dart' show VaultSheetScope;
import 'vault_toast.dart';
import 'keyboard_inset_motion.dart';
import 'keyboard_dismiss_dock.dart';
import '../theme/vault_icons.dart';

part 'step_dock.dart';
part 'step_header.dart';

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
    this.dockRestingBottom,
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
    this.allowEdgeBack = true,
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

  /// Remaining clearance when the enclosing pane already consumes safe area.
  final double? dockRestingBottom;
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
  final bool allowEdgeBack;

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
      navigationTitle == null &&
      progress == null &&
      hero == null &&
      body == null &&
      title != null;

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

    final pushedBody = VaultPageTransition.pushedBodyOf(context);
    var revealIndex = 0;
    final header = <Widget>[
      if (hero != null) ...[
        if (pushedBody == null)
          heading(hero!)
        else
          Reveal(
            index: revealIndex++,
            enabled: pushedBody && animateHeading,
            replayOnReturn: false,
            child: heading(hero!),
          ),
        const SizedBox(height: VaultSpace.lg),
      ],
      if (eyebrow != null)
        Reveal(
          index: revealIndex++,
          enabled: animateHeading,
          replayOnReturn: pushedBody == null,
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
          replayOnReturn: pushedBody == null,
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
          replayOnReturn: pushedBody == null,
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
        child: _StepViewport(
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
                                Theme.of(context).platform == TargetPlatform.iOS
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
                                      EdgeFade.whenScrollable(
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
                                                  replayOnReturn:
                                                      pushedBody == null,
                                                  index:
                                                      contentRevealStart +
                                                      index,
                                                  enabled:
                                                      (pushedBody ?? true) &&
                                                      animateContent,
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
                      restingBottom: dockRestingBottom,
                      children: actions,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!handlesSystemBack ||
        back == null ||
        VaultSheetScope.contains(context)) {
      return page;
    }
    final route = ModalRoute.of(context);
    // Back is taken over here, so it does exactly what the screen says and
    // never just drops the screen with its task half done.
    return VaultIosEdgeBack(
      enabled: !backFenced,
      allowEdgeBack: allowEdgeBack,
      onBack: back,
      onSystemBack: () {
        if (!backFenced) back();
      },
      onInterruptedBack: route is VaultBackPageRoute
          ? () async => _finishInterruptedBack(context, route)
          : null,
      child: page,
    );
  }

  // The release predates whatever interrupted its travel. Read the fence and
  // the action as this page has them now, not as that build captured them.
  static void _finishInterruptedBack(
    BuildContext context,
    VaultBackPageRoute route,
  ) {
    if (!context.mounted || !route.isActive) return;
    final page = context.widget;
    if (page is! StepScaffold || page.backFenced) return;
    if (route.isCurrent) {
      (page.close ? page.onClose : page.onBack)?.call();
    } else {
      // Back would pop the sheet or page that now covers this one.
      route.navigator?.removeRoute(route);
    }
  }
}

// Keep the reported IME metrics after Scaffold resizes its body. Isolate
// the full MediaQuery dependency so pane motion can reuse the step's child.
class _StepViewport extends StatelessWidget {
  const _StepViewport({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.colors.canvas,
    resizeToAvoidBottomInset: true,
    body: MediaQuery(data: MediaQuery.of(context), child: child),
  );
}

/// Reveal the whole field after focus moves or the IME resizes the step body.
class StepFieldReveal extends StatelessWidget {
  const StepFieldReveal({super.key, required this.focus, required this.child});
  final FocusNode focus;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: focus,
    child: child,
    builder: (context, child) {
      MediaQuery.viewInsetsOf(context);
      MediaQuery.sizeOf(context);
      if (focus.hasFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted && focus.hasFocus) {
            final viewport = Scrollable.maybeOf(context)?.context
                .findRenderObject();
            final field = context.findRenderObject();
            if (viewport is! RenderBox || field is! RenderBox) return;
            final top = field.localToGlobal(Offset.zero, ancestor: viewport).dy;
            if (top < 0 || top + field.size.height > viewport.size.height) {
              Scrollable.ensureVisible(context, alignment: .5);
            }
          }
        });
      }
      return child!;
    },
  );
}
