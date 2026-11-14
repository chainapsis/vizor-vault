import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../data/home_art.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

// Two 20px label lines and the 24px icon must fit the normal tile's 66px interior.
bool _compactHome(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(15) > 15.75;

/// Home-only composition. All actions and guidance are supplied by the caller.
class HomePresentation extends StatelessWidget {
  const HomePresentation({
    super.key,
    required this.art,
    required this.header,
    required this.network,
    required this.connect,
    required this.receive,
    required this.scan,
    required this.busy,
    this.guidance,
  });

  final HomeArt art;
  final Widget header, network, connect, receive, scan;
  final HomeGuidanceCard? guidance;
  final bool busy;

  Widget _art() => Stack(
    fit: StackFit.expand,
    children: [
      Image.asset(
        art.homeAsset,
        fit: BoxFit.cover,
        alignment: Alignment(0, art.homeAlignmentY),
        gaplessPlayback: true,
        excludeFromSemantics: true,
      ),
      if (busy) const ColoredBox(color: AppColors.homeBusyShade),
      const Positioned(
        top: 0,
        left: 0,
        right: 0,
        height: 140,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [AppColors.homeHeaderShade, AppColors.homeClearShade],
            ),
          ),
        ),
      ),
    ],
  );

  Widget _panel(BuildContext context, {required bool compact}) => Container(
    key: const ValueKey('home-action-panel'),
    decoration: BoxDecoration(
      color: Theme.of(context).scaffoldBackgroundColor,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
    ),
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 34),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact && guidance != null) ...[
          guidance!.inPanel(),
          const SizedBox(height: 12),
        ],
        if (compact) ...[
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
        const SizedBox(height: 12),
        if (compact) scan else SizedBox(height: 96, child: scan),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final compact = _compactHome(context);
      if (compact) {
        return ScrollAffordance(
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
                    height: 260,
                    child: SizedBox(
                      key: const ValueKey('home-artwork'),
                      child: _art(),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 236,
                        child: Stack(
                          children: [
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: header,
                            ),
                            Positioned(left: 16, bottom: 12, child: network),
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
      return Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: bounds.maxHeight - 258 + 24,
            child: SizedBox(key: const ValueKey('home-artwork'), child: _art()),
          ),
          Positioned(top: 0, left: 0, right: 0, child: header),
          Positioned(
            left: 16,
            right: 16,
            bottom: 270,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                network,
                if (guidance != null) ...[const SizedBox(height: 8), guidance!],
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 258,
            child: _panel(context, compact: false),
          ),
        ],
      );
    },
  );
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
        height: 20 / 15,
        fontWeight: FontWeight.w500,
        color: dark ? Colors.white : AppColors.lightHeading,
      ),
    );
    final content = compact
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VaultIcon(icon, size: 24),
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
        opacity: onTap == null ? .38 : 1,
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

class HomeScanPictureButton extends StatefulWidget {
  const HomeScanPictureButton({
    super.key,
    required this.art,
    required this.label,
    required this.identifier,
    required this.onTap,
  });
  final HomeArt art;
  final String label, identifier;
  final VoidCallback? onTap;
  @override
  State<HomeScanPictureButton> createState() => _HomeScanPictureButtonState();
}

class _HomeScanPictureButtonState extends State<HomeScanPictureButton> {
  bool _pressed = false;
  @override
  void didUpdateWidget(covariant HomeScanPictureButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final compact = _compactHome(context);
    final reduced = VaultMotion.reduced(context);
    const labelFontSize = 17.0;
    final needsLabelScrim =
        MediaQuery.textScalerOf(context).scale(labelFontSize) >=
        labelFontSize * 1.3;
    final text = Text(
      widget.label,
      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
        fontSize: labelFontSize,
        height: 22 / labelFontSize,
        fontWeight: FontWeight.w600,
        color: Colors.white,
      ),
    );
    final contents = compact
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const VaultIcon(VaultGlyph.qrScan, size: 24, color: Colors.white),
              const SizedBox(height: 12),
              text,
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const VaultIcon(VaultGlyph.qrScan, size: 24, color: Colors.white),
              text,
            ],
          );
    return Semantics(
      key: ValueKey(widget.identifier),
      identifier: widget.identifier,
      button: true,
      enabled: widget.onTap != null,
      label: widget.label,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: Opacity(
        opacity: widget.onTap == null ? .38 : 1,
        child: Material(
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            excludeFromSemantics: true,
            splashFactory: NoSplash.splashFactory,
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            onHighlightChanged: (value) => setState(() => _pressed = value),
            child: Stack(
              children: [
                Positioned.fill(
                  child: ExcludeSemantics(
                    child: AnimatedScale(
                      key: const ValueKey('home-scan-image-scale'),
                      scale: _pressed && !reduced ? 1.03 : 1,
                      duration: reduced
                          ? Duration.zero
                          : const Duration(milliseconds: 140),
                      child: Image.asset(
                        widget.art.scanAsset,
                        fit: BoxFit.cover,
                        alignment: Alignment(0, widget.art.scanAlignmentY),
                        gaplessPlayback: true,
                      ),
                    ),
                  ),
                ),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          AppColors.homeScanShadeStart,
                          AppColors.homeScanShadeMiddle,
                          AppColors.homeScanShadeEnd,
                        ],
                        stops: [0, .45, 1],
                      ),
                    ),
                  ),
                ),
                if (needsLabelScrim)
                  const Positioned.fill(
                    child: DecoratedBox(
                      key: ValueKey('home-scan-label-scrim'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            AppColors.homeLargeTextShade,
                            AppColors.homeLargeTextShade,
                            AppColors.homeClearShade,
                          ],
                          stops: [0, .35, .75],
                        ),
                      ),
                    ),
                  ),
                if (_pressed)
                  const Positioned.fill(
                    child: ColoredBox(
                      key: ValueKey('home-scan-pressed-overlay'),
                      color: AppColors.homePressedShade,
                    ),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 96),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    child: contents,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class HomeGuidanceCard extends StatefulWidget {
  const HomeGuidanceCard({
    super.key,
    required this.icon,
    required this.message,
    this.iconColor,
    this.onTap,
    this.identifier,
    this.title,
    this.actions = const [],
    this.onClose,
    this.glass = true,
    required this.kind,
  });
  final VaultGlyph icon;
  final Color? iconColor;
  final VoidCallback? onTap;
  final String? identifier;
  final String message, kind;
  final String? title;
  final List<Widget> actions;
  final VoidCallback? onClose;
  final bool glass;
  HomeGuidanceCard inPanel() => HomeGuidanceCard(
    icon: icon,
    iconColor: iconColor,
    onTap: onTap,
    identifier: identifier,
    message: message,
    title: title,
    actions: actions,
    onClose: onClose,
    glass: false,
    kind: kind,
  );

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
    final foreground = widget.glass
        ? Colors.white
        : Theme.of(context).colorScheme.onSurface;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(color: foreground, fontSize: 15, height: 22 / 15),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: VaultIcon(
                    widget.icon,
                    size: 20,
                    color: widget.iconColor ?? foreground,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: widget.onClose == null ? 0 : 32,
                    ),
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
            ),
            if (widget.actions.isNotEmpty) ...[
              const SizedBox(height: 12),
              ...widget.actions,
            ],
          ],
        ),
      ),
    );
    final body = widget.onClose == null
        ? content
        : Stack(
            children: [
              content,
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
            child: widget.glass
                ? BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                    child: ColoredBox(
                      color: AppColors.homeGuidanceShade,
                      child: body,
                    ),
                  )
                : ColoredBox(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? AppColors.darkBase
                        : Colors.white,
                    child: body,
                  ),
          ),
        ),
      ),
    );
  }
}

class HomeNetworkChip extends StatelessWidget {
  const HomeNetworkChip({super.key, required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: label,
    excludeSemantics: true,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.homeHeaderShade,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VaultIcon(VaultGlyph.shield, size: 12, color: Colors.white),
            const SizedBox(width: 4),
            Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 12,
                height: 16 / 12,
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
