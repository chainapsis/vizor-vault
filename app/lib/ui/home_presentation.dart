import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

/// The surface of content inside the themed action panel, matching its tiles;
/// content over the hero stays on the dark base.
Color _homePanelSurface(BuildContext context, {required bool onPanel}) =>
    onPanel && Theme.of(context).brightness == Brightness.light
    ? Colors.white
    : AppColors.darkBase;

bool _compactHome(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width < 360 ||
      size.height < 747 ||
      MediaQuery.textScalerOf(context).scale(15) > 15.75;
}

/// Home-only composition. Actions and existing guidance are supplied by the caller.
class HomePresentation extends StatelessWidget {
  const HomePresentation({
    super.key,
    required this.header,
    required this.network,
    required this.connect,
    required this.receive,
    required this.scan,
    this.guidance,
  });

  final Widget header, network, connect, receive, scan;
  final HomeGuidanceCard? guidance;

  Widget _ground({required bool compact}) => CustomPaint(
    key: const ValueKey('home-dial-ground'),
    painter: _HomeGroundPainter(compact: compact),
  );

  Widget _panel(BuildContext context, {required bool compact}) {
    final panel = Container(
      key: const ValueKey('home-action-panel'),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: compact
          ? EdgeInsets.fromLTRB(
              16,
              16,
              16,
              16 + MediaQuery.paddingOf(context).bottom,
            )
          : const EdgeInsets.fromLTRB(16, 20, 16, 34),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (compact) ...[
            Align(alignment: AlignmentDirectional.centerStart, child: network),
            const SizedBox(height: 12),
            if (guidance != null) ...[guidance!, const SizedBox(height: 12)],
            connect,
            const SizedBox(height: 12),
            receive,
          ] else
            SizedBox(
              height: 96,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: connect),
                  const SizedBox(width: 12),
                  Expanded(child: receive),
                ],
              ),
            ),
        ],
      ),
    );
    if (!compact) return panel;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: Theme.of(context).brightness,
        statusBarIconBrightness: Theme.of(context).brightness == Brightness.dark
            ? Brightness.light
            : Brightness.dark,
      ),
      child: panel,
    );
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: Brightness.dark,
      statusBarIconBrightness: Brightness.light,
    ),
    child: LayoutBuilder(
      builder: (context, bounds) {
        final compact = _compactHome(context);
        if (compact) {
          final scaler = MediaQuery.textScalerOf(context);
          // Reserve the two-line identity header in every compact state. A hidden
          // wallet badge must not move the dial or collide with its hit target.
          final scanTop = math.max(
            82.0,
            MediaQuery.paddingOf(context).top +
                8 +
                math.max(48, scaler.scale(20)) +
                4 +
                math.max(24, scaler.scale(16) + 8) +
                12,
          );
          final heroHeight = scanTop + 132 + 6 + scaler.scale(18) + 44;
          return ScrollAffordance(
            // The top edge scrolls over the dark hero, where a ground-colored
            // fade would show as haze; only the panel edge below fades.
            topFadeHeight: 0,
            builder: (scroll) => ListView(
              key: const ValueKey('home-compact-scroll'),
              controller: scroll,
              padding: EdgeInsets.zero,
              children: [
                Stack(
                  children: [
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: heroHeight,
                      child: _ground(compact: true),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: heroHeight - 24,
                          child: Stack(
                            children: [
                              Positioned(
                                top: scanTop,
                                left: 0,
                                right: 0,
                                child: Center(child: scan),
                              ),
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: header,
                              ),
                            ],
                          ),
                        ),
                        _panel(context, compact: true),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          );
        }
        final heroHeight = bounds.maxHeight - 150 + 24;
        // The dial is centered in the hero on tall screens. Shorter screens
        // raise it by a fixed rule so that the network label and a guidance
        // card holding a two-line message and one action row (160 points) fit
        // above the panel. Guidance itself never moves the target.
        final scanTop = math.min(
          (heroHeight + 64 - 298) / 2,
          bounds.maxHeight - 162 - 160 - (298 + 12),
        );
        final guidanceHeight = math.max(
          0.0,
          bounds.maxHeight - 162 - (scanTop + 298 + 12),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: heroHeight,
              child: _ground(compact: false),
            ),
            Positioned(
              top: scanTop,
              left: 0,
              right: 0,
              child: Center(child: scan),
            ),
            Positioned(top: 0, left: 0, right: 0, child: header),
            Positioned(
              left: 16,
              right: 16,
              bottom: 162,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: guidanceHeight),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    network,
                    if (guidance != null) ...[
                      const SizedBox(height: 12),
                      Flexible(child: guidance!),
                    ],
                  ],
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 150,
              child: _panel(context, compact: false),
            ),
          ],
        );
      },
    ),
  );
}

class _HomeGroundPainter extends CustomPainter {
  const _HomeGroundPainter({required this.compact});
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    // The board specifies elliptical radii 120% x 80%, with a 62% final stop.
    canvas.save();
    canvas.scale(size.width * 1.2, size.height * .8);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1 / 1.2, 1 / .8),
      Paint()
        ..shader = ui.Gradient.radial(
          Offset(.5 / 1.2, (compact ? .46 : .42) / .8),
          1,
          const [AppColors.homeDialGroundGlow, AppColors.lightHeading],
          const [0, .62],
        ),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HomeGroundPainter oldDelegate) =>
      oldDelegate.compact != compact;
}

/// One semantic/pointer action over the entire approved 96-pixel Home tile.
class HomeActionTile extends StatelessWidget {
  const HomeActionTile({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    required this.identifier,
    this.emphasized = false,
  });
  final String label, identifier;
  final VaultGlyph icon;
  final VoidCallback? onTap;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final compact = _compactHome(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = Text(
      label,
      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
        fontSize: 15,
        height: compact ? 19 / 15 : 20 / 15,
        fontWeight: FontWeight.w500,
        color: dark ? Colors.white : AppColors.lightHeading,
      ),
    );
    final content = compact
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VaultIcon(icon, size: 28),
              const SizedBox(height: 12),
              text,
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [VaultIcon(icon, size: 24), text],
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
        child: Material(
          color: dark ? AppColors.darkBase : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: emphasized
                ? BorderSide(
                    color: Theme.of(context).colorScheme.onSurface,
                    width: 1.5,
                  )
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            excludeFromSemantics: true,
            splashFactory: NoSplash.splashFactory,
            borderRadius: BorderRadius.circular(16),
            overlayColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.pressed)
                  ? (dark
                        ? Colors.white.withValues(alpha: .08)
                        : AppColors.lightHeading.withValues(alpha: .06))
                  : null,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 96),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
                child: content,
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
    final compact = _compactHome(context);
    final enabled = widget.onTap != null;
    final dimmed = !enabled && !widget.loading;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          key: ValueKey(widget.identifier),
          identifier: widget.identifier,
          button: true,
          enabled: enabled,
          label: widget.label,
          onTap: widget.onTap,
          excludeSemantics: true,
          child: SizedBox.square(
            dimension: compact ? 132 : 254,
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
                    child: CustomPaint(
                      painter: HomeDialPainter(
                        pressed: enabled && _pressed,
                        checkWallet: widget.checkWallet,
                        mark: !widget.loading,
                      ),
                      child: widget.loading
                          ? Center(
                              child: SizedBox.square(
                                dimension: compact ? 16 : 28,
                                child: const CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.lightGround,
                                ),
                              ),
                            )
                          : const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(height: compact ? 6 : 22),
        ExcludeSemantics(
          child: Opacity(
            opacity: dimmed ? .45 : 1,
            child: Text(
              widget.label,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: compact ? 15 : 17,
                height: compact ? 18 / 15 : 22 / 17,
                fontWeight: FontWeight.w600,
                color: AppColors.lightGround,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class HomeDialPainter extends CustomPainter {
  const HomeDialPainter({
    required this.pressed,
    required this.checkWallet,
    this.mark = true,
  });
  final bool pressed, checkWallet, mark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 254, size.height / 254);
    const center = Offset(127, 127);
    final stroke = Paint()..style = PaintingStyle.stroke;
    canvas.drawCircle(
      center,
      126,
      stroke
        ..color = AppColors.lightPrimary
        ..strokeWidth = 1.5,
    );
    stroke.strokeCap = StrokeCap.round;
    for (var tick = 0; tick < 60; tick++) {
      final angle = tick * math.pi / 30;
      final major = tick % 5 == 0;
      final inner = major ? 104.0 : 110.0;
      canvas.drawLine(
        center + Offset(inner * math.sin(angle), -inner * math.cos(angle)),
        center + Offset(118 * math.sin(angle), -118 * math.cos(angle)),
        stroke
          ..color = major ? AppColors.homeDialMajorTick : AppColors.lightBody
          ..strokeWidth = major ? 2 : 1.4,
      );
    }
    canvas.drawCircle(center, 78, Paint()..color = AppColors.darkGround);
    canvas.drawCircle(
      center,
      78,
      stroke
        ..color = AppColors.homeDialOutline
        ..strokeWidth = 1.5,
    );
    canvas.drawCircle(
      center,
      62,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, -.24),
          radius: .7,
          colors: [AppColors.homeDialKnobGlow, AppColors.lightPrimary],
        ).createShader(Rect.fromCircle(center: center, radius: 62)),
    );
    if (pressed) {
      canvas.drawCircle(
        center,
        56,
        Paint()..color = AppColors.darkHeading.withValues(alpha: .1),
      );
    }
    canvas.drawCircle(
      center,
      50,
      stroke
        ..color = pressed ? AppColors.darkHeading : AppColors.lightGround
        ..strokeWidth = pressed ? 2.6 : 2,
    );
    if (!mark) {
      canvas.restore();
      return;
    }
    canvas.translate(107, 107);
    canvas.scale(1.667);
    stroke
      ..color = AppColors.lightGround
      ..strokeWidth = 1.8
      ..strokeJoin = StrokeJoin.round;
    if (checkWallet) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(5, 11, 14, 9),
          const Radius.circular(2),
        ),
        stroke,
      );
      canvas.drawPath(
        Path()
          ..moveTo(8, 11)
          ..lineTo(8, 8)
          ..arcToPoint(const Offset(16, 8), radius: const Radius.circular(4))
          ..lineTo(16, 11),
        stroke,
      );
    } else {
      canvas.drawPath(
        Path()
          ..moveTo(3.2, 8.2)
          ..lineTo(3.2, 5.4)
          ..arcToPoint(
            const Offset(5.4, 3.2),
            radius: const Radius.circular(2.2),
          )
          ..lineTo(8.2, 3.2)
          ..moveTo(15.8, 3.2)
          ..lineTo(18.6, 3.2)
          ..arcToPoint(
            const Offset(20.8, 5.4),
            radius: const Radius.circular(2.2),
          )
          ..lineTo(20.8, 8.2)
          ..moveTo(20.8, 15.8)
          ..lineTo(20.8, 18.6)
          ..arcToPoint(
            const Offset(18.6, 20.8),
            radius: const Radius.circular(2.2),
          )
          ..lineTo(15.8, 20.8)
          ..moveTo(8.2, 20.8)
          ..lineTo(5.4, 20.8)
          ..arcToPoint(
            const Offset(3.2, 18.6),
            radius: const Radius.circular(2.2),
          )
          ..lineTo(3.2, 15.8),
        stroke,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(8.5, 8.5, 7, 7),
          const Radius.circular(1.6),
        ),
        stroke,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(HomeDialPainter oldDelegate) =>
      oldDelegate.pressed != pressed ||
      oldDelegate.checkWallet != checkWallet ||
      oldDelegate.mark != mark;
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
    // Compact Home moves guidance from the dark hero into the themed panel.
    final onPanel = _compactHome(context);
    final foreground = onPanel
        ? Theme.of(context).colorScheme.onSurface
        : AppColors.lightGround;
    final surface = _homePanelSurface(context, onPanel: onPanel);
    final message = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: VaultIcon(
            widget.icon,
            size: 20,
            color: !widget.warning
                ? foreground
                : onPanel
                ? context.warningMark
                : AppColors.warning,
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
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 76),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(16),
                  border: onPanel
                      ? null
                      : Border.all(color: AppColors.homeDialOutline),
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

  /// Testnet uses the caution ink, as its label does on every other screen.
  final bool caution;
  @override
  Widget build(BuildContext context) {
    final onPanel = _compactHome(context);
    final foreground = switch ((caution, onPanel)) {
      (true, true) => context.warningMark,
      (true, false) => AppColors.warning,
      (false, true) => Theme.of(context).colorScheme.onSurface,
      (false, false) => Colors.white,
    };
    return Semantics(
      container: true,
      label: label,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: onPanel
              ? _homePanelSurface(context, onPanel: true)
              : AppColors.homeHeaderShade,
          borderRadius: BorderRadius.circular(99),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              VaultIcon(VaultGlyph.shield, size: 12, color: foreground),
              const SizedBox(width: 4),
              Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  height: 16 / 12,
                  fontWeight: FontWeight.w500,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
