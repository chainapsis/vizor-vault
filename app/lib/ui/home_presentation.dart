import 'dart:math' as math;

import 'vault_draft_asset.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'balanced_title.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

Color _homePanelSurface(BuildContext context) =>
    Theme.of(context).brightness == Brightness.light
    ? Colors.white
    : AppColors.darkBase;

bool _compactHome(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width < 360 ||
      size.height < 747 ||
      MediaQuery.textScalerOf(context).scale(15) > 15.75;
}

/// Home-only composition; native ownership and action admission stay with the caller.
class HomePresentation extends StatelessWidget {
  const HomePresentation({
    super.key,
    required this.header,
    required this.network,
    required this.connect,
    required this.receive,
    required this.scan,
    this.guidance,
    this.firstRun = false,
    this.onDismissIntroduction,
  });
  final Widget header, network, connect, receive, scan;
  final HomeGuidanceCard? guidance;
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final showIntroduction =
        firstRun && (guidance == null || guidance!.kind == 'setup-completed');
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: showIntroduction || dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final width = math.min(360.0, bounds.maxWidth - 33);
            final scale = width / 360;
            final compactLayout = _compactHome(context);
            final attentionNotice =
                guidance != null && guidance!.kind != 'setup-completed';
            final compact = compactLayout || attentionNotice;
            final captionGap = attentionNotice ? 12.0 : 38.0;
            final dialSize = compact ? 190.0 : 254.0 * scale;
            final dialTop = compact
                ? math.max(
                    100.0,
                    32.0 +
                        math.max(
                          48.0,
                          MediaQuery.textScalerOf(context).scale(25),
                        ) +
                        4 +
                        math.max(
                          24,
                          MediaQuery.textScalerOf(context).scale(16) + 8,
                        ) +
                        12,
                  )
                : 120.0;
            final top = attentionNotice
                ? MediaQuery.paddingOf(context).top + 20
                : math.max(
                    MediaQuery.paddingOf(context).top + 20,
                    math.min(108.0, bounds.maxHeight * 108 / 852),
                  );
            final bottom = math.max(
              24.0,
              MediaQuery.paddingOf(context).bottom + 1,
            );
            final minimumCard =
                dialTop +
                dialSize +
                captionGap +
                MediaQuery.textScalerOf(context).scale(25) +
                (attentionNotice ? 16 : 31);
            final cardHeight = compact
                ? minimumCard + 1
                : math.max(
                    minimumCard,
                    math.min(
                      494 * scale,
                      bounds.maxHeight - top - (19 + 134 + 37 + 25 + bottom),
                    ),
                  );
            // Convert the exported CSS angle to physical endpoints before
            // normalizing each axis for Flutter's rectangular Alignment space.
            final angle = 220.2512224258416 * math.pi / 180;
            final gradientX = math.sin(angle), gradientY = -math.cos(angle);
            final gradientLength =
                width * gradientX.abs() + cardHeight * gradientY.abs();
            final gradientBegin = Alignment(
              -gradientX * gradientLength / width,
              -gradientY * gradientLength / cardHeight,
            );
            final dialRect = Rect.fromLTWH(
              (bounds.maxWidth - dialSize) / 2 + 1.5,
              top + dialTop,
              dialSize,
              dialSize,
            );
            final content = Padding(
              padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
              child: ClipRect(
                child: ScrollAffordance(
                  topFadeHeight: 8,
                  bottomFadeHeight: 24,
                  builder: (scroll) => SingleChildScrollView(
                    controller: scroll,
                    key: const ValueKey('home-page-scroll'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: top - MediaQuery.paddingOf(context).top,
                        ),
                        // The 393-point export has 17 left / 16 right insets.
                        Padding(
                          padding: const EdgeInsets.only(left: 1),
                          child: Center(
                            child: SizedBox(
                              width: width,
                              height: cardHeight,
                              child: DecoratedBox(
                                key: const ValueKey('home-vault-card'),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(43),
                                  gradient: LinearGradient(
                                    begin: gradientBegin,
                                    end: -gradientBegin,
                                    colors: const [
                                      Color(0xFF101112),
                                      Color(0xFF242526),
                                      Color(0xFF080909),
                                    ],
                                    stops: [.13157, .55332, .87412],
                                  ),
                                  boxShadow: VaultSheetTokens.shadows,
                                ),
                                child: Stack(
                                  children: [
                                    Positioned.fill(
                                      left: 17,
                                      right: 17,
                                      top: 19,
                                      bottom: 19,
                                      child: IgnorePointer(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                              color: const Color(0xFF3E3E3E),
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              29,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          painter: _DraftInnerEdge(),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: compact ? 16 : 37,
                                      right: compact ? 16 : 25,
                                      top: 32,
                                      child: header,
                                    ),
                                    Positioned(
                                      top: dialTop,
                                      left: 0,
                                      right: 0,
                                      child: Center(
                                        child: _HomeDialSize(
                                          size: dialSize,
                                          captionGap: captionGap,
                                          child: scan,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          key: const ValueKey('home-action-panel'),
                          padding: EdgeInsets.fromLTRB(24, 19, 16, bottom),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (guidance != null) ...[
                                guidance!,
                                const SizedBox(height: 19),
                              ],
                              if (compactLayout)
                                Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    connect,
                                    const SizedBox(height: 11),
                                    receive,
                                  ],
                                )
                              else
                                IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(flex: 169, child: connect),
                                      const SizedBox(width: 11),
                                      Expanded(flex: 173, child: receive),
                                    ],
                                  ),
                                ),
                              const SizedBox(height: 37),
                              Center(child: network),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
            return Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(
                  excluding: showIntroduction,
                  child: IgnorePointer(
                    ignoring: showIntroduction,
                    child: ExcludeSemantics(
                      excluding: showIntroduction,
                      child: content,
                    ),
                  ),
                ),
                if (showIntroduction)
                  BlockSemantics(
                    child: Semantics(
                      key: const ValueKey('home-introduction-dismiss'),
                      identifier: VaultSemanticIds.homeDismissIntroduction,
                      label: ScreenCopy.close,
                      value:
                          '${ScreenCopy.welcomeToVault}. ${ScreenCopy.firstScanGuidance}',
                      excludeSemantics: true,
                      button: true,
                      onTap: onDismissIntroduction,
                      child: FocusableActionDetector(
                        autofocus: true,
                        shortcuts: const {
                          SingleActivator(LogicalKeyboardKey.enter):
                              ActivateIntent(),
                          SingleActivator(LogicalKeyboardKey.space):
                              ActivateIntent(),
                        },
                        actions: {
                          ActivateIntent: CallbackAction<ActivateIntent>(
                            onInvoke: (_) {
                              onDismissIntroduction?.call();
                              return null;
                            },
                          ),
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onDismissIntroduction,
                          child: compact
                              ? _CompactIntroduction(scan: scan)
                              : Stack(
                                  key: const ValueKey(
                                    'home-introduction-cutout',
                                  ),
                                  children: [
                                    Positioned.fill(
                                      child: CustomPaint(
                                        painter: _IntroductionScrim(dialRect),
                                      ),
                                    ),
                                    Positioned(
                                      top: math.max(
                                        MediaQuery.paddingOf(context).top + 16,
                                        dialRect.top - 91,
                                      ),
                                      left: 32,
                                      right: 32,
                                      child: Text(
                                        ScreenCopy.welcomeToVault.replaceFirst(
                                          ' to ',
                                          '\nto ',
                                        ),
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontFamily: VaultType.brandFamily,
                                          fontSize: 30,
                                          fontWeight: FontWeight.w400,
                                          height: 32 / 30,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: dialRect.bottom + 22,
                                      left: bounds.maxWidth / 2,
                                      height: compact ? 64 : 132,
                                      width: 1,
                                      child: const ColoredBox(
                                        color: Color(0xFF858686),
                                      ),
                                    ),
                                    Positioned(
                                      top:
                                          dialRect.bottom +
                                          (compact ? 105 : 177),
                                      left: 40,
                                      right: 40,
                                      child: const Center(
                                        child: SizedBox(
                                          width: 230,
                                          child: Text(
                                            ScreenCopy.firstScanGuidance,
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              fontFamily: 'Geist',
                                              fontSize: 18,
                                              height: 22 / 18,
                                              fontWeight: FontWeight.w500,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CompactIntroduction extends StatelessWidget {
  const _CompactIntroduction({required this.scan});
  final Widget scan;
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black.withValues(alpha: .9),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            VaultBalancedHeaderTitle(
              Text(
                ScreenCopy.welcomeToVault.replaceFirst(' to ', '\nto '),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontFamily: VaultType.brandFamily,
                  fontSize: 30,
                  fontWeight: FontWeight.w400,
                  height: 32 / 30,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 24),
            SizedBox.square(
              dimension: 190,
              child: FittedBox(
                child: SizedBox.square(
                  dimension: 254,
                  child: Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.none,
                    children: [
                      OverflowBox(
                        maxWidth: 257,
                        maxHeight: 257,
                        child: VaultDraftAsset('home-dial-ticks'),
                      ),
                      VaultDraftAsset('home-dial-ring'),
                      VaultDraftAsset('icon-qr'),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            const SizedBox(
              width: 1,
              height: 64,
              child: ColoredBox(color: Color(0xFF858686)),
            ),
            const SizedBox(height: 24),
            const Text(
              ScreenCopy.firstScanGuidance,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Geist',
                fontSize: 18,
                height: 22 / 18,
                fontWeight: FontWeight.w500,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _DraftInnerEdge extends CustomPainter {
  const _DraftInnerEdge();
  @override
  void paint(Canvas canvas, Size size) {
    final outline = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(43),
    );
    canvas.save();
    canvas.clipRRect(outline);
    canvas.drawRRect(
      outline,
      Paint()
        ..color = const Color(0x26FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DraftInnerEdge oldDelegate) => false;
}

class _IntroductionScrim extends CustomPainter {
  const _IntroductionScrim(this.dial);
  final Rect dial;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(dial),
    Paint()..color = Colors.black.withValues(alpha: .9),
  );
  @override
  bool shouldRepaint(_IntroductionScrim oldDelegate) =>
      oldDelegate.dial != dial;
}

class _HomeDialSize extends InheritedWidget {
  const _HomeDialSize({
    required this.size,
    this.captionGap = 38,
    required super.child,
  });
  final double size, captionGap;
  @override
  bool updateShouldNotify(_HomeDialSize oldWidget) =>
      size != oldWidget.size || captionGap != oldWidget.captionGap;
}

/// One semantic/pointer action over the entire approved 96-pixel Home tile.
class HomeActionTile extends StatelessWidget {
  const HomeActionTile({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    required this.identifier,
  });
  final String label, identifier;
  final VaultGlyph icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = Text(
      label,
      style: const TextStyle(
        fontFamily: 'Geist',
        fontSize: 16,
        height: 25 / 16,
        letterSpacing: -.21,
        fontWeight: FontWeight.w500,
      ).copyWith(color: dark ? Colors.white : const Color(0xFF0E0E0E)),
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Align(
          alignment: Alignment.topRight,
          child: SizedBox.square(
            dimension: 24,
            child: Center(
              child: VaultDraftAsset(
                icon == VaultGlyph.link ? 'icon-link' : 'icon-shield-outline',
                color: dark ? Colors.white : null,
              ),
            ),
          ),
        ),
        const SizedBox(height: 32),
        text,
      ],
    );
    return Semantics(
      key: ValueKey(identifier),
      identifier: identifier,
      button: true,
      enabled: onTap != null,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Opacity(
        opacity: onTap == null ? .4 : 1,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            boxShadow: VaultDraftSurface.shadows,
          ),
          child: Material(
            color: dark ? AppColors.darkBase : Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              excludeFromSemantics: true,
              splashFactory: NoSplash.splashFactory,
              borderRadius: BorderRadius.circular(24),
              overlayColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.pressed)
                    ? (dark
                          ? Colors.white.withValues(alpha: .08)
                          : AppColors.lightHeading.withValues(alpha: .06))
                    : null,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 134),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    icon == VaultGlyph.link ? 15 : 17,
                    14,
                    icon == VaultGlyph.link ? 19 : 12,
                    17,
                  ),
                  child: content,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The entire vector dial is one scan/check action; its caption is decorative.
class HomeDialButton extends StatefulWidget {
  const HomeDialButton({
    super.key,
    required this.label,
    required this.identifier,
    required this.onTap,
    this.checkWallet = false,
    this.loading = false,
  });
  final String label, identifier;
  final VoidCallback? onTap;
  final bool checkWallet;

  /// Shows progress in place of the center mark and keeps the dial undimmed.
  final bool loading;
  @override
  State<HomeDialButton> createState() => _HomeDialButtonState();
}

class _HomeDialButtonState extends State<HomeDialButton> {
  bool _pressed = false;

  @override
  void didUpdateWidget(covariant HomeDialButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final side =
        context.dependOnInheritedWidgetOfExactType<_HomeDialSize>()?.size ??
        (_compactHome(context) ? 190.0 : 254.0);
    final enabled = widget.onTap != null;
    final dimmed = !enabled && !widget.loading;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The exported dial sits one point right of the card's center.
        Transform.translate(
          offset: const Offset(1, 0),
          child: Semantics(
            key: ValueKey(widget.identifier),
            identifier: widget.identifier,
            button: true,
            enabled: enabled,
            label: widget.checkWallet ? widget.label : ScreenCopy.scanRequest,
            onTap: widget.onTap,
            excludeSemantics: true,
            child: SizedBox.square(
              dimension: side,
              child: ClipOval(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: widget.onTap,
                    excludeFromSemantics: true,
                    customBorder: const CircleBorder(),
                    splashFactory: NoSplash.splashFactory,
                    overlayColor: const WidgetStatePropertyAll(
                      Colors.transparent,
                    ),
                    onHighlightChanged: (value) =>
                        setState(() => _pressed = value),
                    child: Opacity(
                      opacity: dimmed ? .35 : 1,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          FittedBox(
                            child: SizedBox.square(
                              dimension: 254,
                              child: Stack(
                                alignment: Alignment.center,
                                clipBehavior: Clip.none,
                                children: [
                                  OverflowBox(
                                    maxWidth: 257,
                                    maxHeight: 257,
                                    child: VaultDraftAsset('home-dial-ticks'),
                                  ),
                                  VaultDraftAsset('home-dial-ring'),
                                  if (!widget.loading && !widget.checkWallet)
                                    VaultDraftAsset('icon-qr'),
                                  if (widget.checkWallet && !widget.loading)
                                    const VaultIcon(
                                      VaultGlyph.lock,
                                      size: 40,
                                      color: Colors.white,
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (widget.loading)
                            const SizedBox.square(
                              dimension: 28,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            ),
                          Positioned.fill(
                            child: CustomPaint(
                              painter: HomeDialPainter(
                                pressed: enabled && _pressed,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          height:
              context
                  .dependOnInheritedWidgetOfExactType<_HomeDialSize>()
                  ?.captionGap ??
              38,
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: dimmed ? .45 : 1,
            child: Text(
              widget.label,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: 16,
                height: 25 / 16,
                letterSpacing: -.21,
                fontWeight: FontWeight.w500,
                color: Colors.white.withValues(alpha: .5),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The interaction overlay is independent of the immutable exported dial art.
class HomeDialPainter extends CustomPainter {
  const HomeDialPainter({required this.pressed});
  final bool pressed;
  @override
  void paint(Canvas canvas, Size size) {
    if (pressed) {
      canvas.drawCircle(
        size.center(Offset.zero),
        size.width / 2,
        Paint()..color = Colors.white.withValues(alpha: .08),
      );
    }
  }

  @override
  bool shouldRepaint(HomeDialPainter oldDelegate) =>
      pressed != oldDelegate.pressed;
}

class HomeGuidanceCard extends StatefulWidget {
  const HomeGuidanceCard({
    super.key,
    required this.icon,
    required this.message,
    this.warning = false,
    this.onTap,
    this.identifier,
    this.title,
    this.actions = const [],
    this.onClose,
    required this.kind,
  });
  final VaultGlyph icon;

  /// Draws the icon in the warning ink that is legible on the card's surface.
  final bool warning;
  final VoidCallback? onTap;
  final String? identifier;
  final String message, kind;
  final String? title;
  final List<Widget> actions;
  final VoidCallback? onClose;
  @override
  State<HomeGuidanceCard> createState() => _HomeGuidanceCardState();
}

class _HomeGuidanceCardState extends State<HomeGuidanceCard> {
  bool _dismissing = false;

  @override
  void didUpdateWidget(covariant HomeGuidanceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onClose == null || oldWidget.kind != widget.kind) {
      _dismissing = false;
    }
  }

  Future<void> _dismiss() async {
    if (_dismissing || widget.onClose == null) return;
    if (VaultMotion.reduced(context)) {
      widget.onClose!();
      return;
    }
    setState(() => _dismissing = true);
    await Future<void>.delayed(VaultMotion.feedback);
    if (mounted) widget.onClose?.call();
  }

  @override
  Widget build(BuildContext context) {
    // Every retained safety/status notice is on the lower surface, at its
    // full content height. No message or action is constrained by the dial.
    final foreground = Theme.of(context).colorScheme.onSurface;
    final surface = _homePanelSurface(context);
    final message = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: VaultIcon(
            widget.icon,
            size: 20,
            color: widget.warning ? context.warningMark : foreground,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: widget.onClose == null ? 0 : 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.title != null)
                  Text(
                    widget.title!,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: foreground,
                    ),
                  ),
                Text(widget.message),
              ],
            ),
          ),
        ),
      ],
    );
    final hasActions = widget.actions.isNotEmpty;
    final messageInsets = EdgeInsets.fromLTRB(16, 14, 16, hasActions ? 0 : 14);
    // Only the message scrolls; the action row stays at the card's lower edge.
    final scrollable = DefaultTextStyle(
      style: Theme.of(context).textTheme.bodyMedium!
          .copyWith(color: foreground, fontSize: 15, height: 22 / 15),
      child: LayoutBuilder(
        builder: (context, bounds) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (bounds.hasBoundedHeight)
              Flexible(
                child: ScrollAffordance(
                  expand: false,
                  fadeColor: surface,
                  // The bounded message has room for two 22-point lines.
                  // Keep its overflow cue outside those readable glyphs.
                  topFadeHeight: 4,
                  bottomFadeHeight: 4,
                  builder: (scroll) => SingleChildScrollView(
                    controller: scroll,
                    padding: messageInsets,
                    child: message,
                  ),
                ),
              )
            else
              Padding(padding: messageInsets, child: message),
            if (hasActions)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: widget.actions,
                ),
              ),
          ],
        ),
      ),
    );
    final body = widget.onClose == null
        ? scrollable
        : Stack(
            children: [
              scrollable,
              Positioned(
                top: 2,
                right: 4,
                child: Material(
                  type: MaterialType.transparency,
                  child: VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.actionClose,
                    child: Semantics(
                      label: ScreenCopy.close,
                      button: true,
                      enabled: !_dismissing,
                      onTap: _dismissing ? null : _dismiss,
                      excludeSemantics: true,
                      child: SizedBox.square(
                        dimension: 44,
                        child: IconButton(
                          onPressed: _dismissing ? null : _dismiss,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 44,
                            height: 44,
                          ),
                          style: IconButton.styleFrom(
                            foregroundColor: foreground,
                            disabledForegroundColor: foreground.withValues(
                              alpha: .55,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            backgroundColor: Colors.transparent,
                          ),
                          icon: const VaultIcon(VaultGlyph.close, size: 20),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
    final reduced = VaultMotion.reduced(context);
    return AnimatedOpacity(
      opacity: _dismissing ? 0 : 1,
      duration: reduced ? Duration.zero : VaultMotion.feedback,
      curve: VaultMotion.exit,
      child: Semantics(
        key: widget.identifier == null ? null : ValueKey(widget.identifier),
        identifier: widget.identifier,
        liveRegion: true,
        button: widget.onTap == null ? null : true,
        onTap: widget.onTap,
        child: GestureDetector(
          onTap: widget.onTap,
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          child: ClipRRect(
            key: ValueKey('home-guidance-${widget.kind}'),
            borderRadius: BorderRadius.circular(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 76),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: VaultDraftSurface.shadows,
                ),
                child: body,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeNetworkChip extends StatelessWidget {
  const HomeNetworkChip({super.key, required this.label, this.caution = false});
  final String label;
  final bool caution;
  @override
  Widget build(BuildContext context) => Text(
    label,
    textAlign: TextAlign.center,
    style: TextStyle(
      fontFamily: 'Geist',
      fontSize: 16,
      height: 25 / 16,
      letterSpacing: -.21,
      fontWeight: FontWeight.w500,
      color: caution ? context.warningMark : const Color(0xFF00A460),
    ),
  );
}

abstract final class VaultDraftSurface {
  static const shadows = [
    BoxShadow(color: Color(0x0D141818), blurRadius: 1),
    BoxShadow(color: Color(0x0D141818), offset: Offset(0, 2), blurRadius: 4),
    BoxShadow(color: Color(0x0D141818), offset: Offset(0, 1), blurRadius: 2),
  ];
}
