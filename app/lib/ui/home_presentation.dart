import 'dart:math' as math;

import 'vault_draft_asset.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'balanced_title.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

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
    this.headerHasBadge = false,
    this.firstRun = false,
    this.onDismissIntroduction,
  });
  final Widget header, network, connect, receive, scan;
  final bool headerHasBadge;
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final showIntroduction = firstRun;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: showIntroduction || dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final compact = _compactHome(context);
            final textScaler = MediaQuery.textScalerOf(context);
            final stackedHeader = textScaler.scale(1) > 1.5;
            final pageWidth = math.min(361.0, bounds.maxWidth - 32);
            final widthScale = math.min(1.0, pageWidth / 361);
            final visualScale = compact
                ? math.min(widthScale, 350 / 438)
                : widthScale;
            final accountHeight = math.max(70.0, 45 + textScaler.scale(25));
            final badgeHeight = headerHasBadge ? 8 + textScaler.scale(22) : 0.0;
            final networkTop = accountHeight + badgeHeight + 8;
            final headerHeight = stackedHeader
                ? networkTop + textScaler.scale(42)
                : accountHeight + badgeHeight;
            final heroHeight = compact ? 350.0 : 438.0 * visualScale;
            final top = MediaQuery.paddingOf(context).top + 24;
            final bottom = math.max(24.0, MediaQuery.paddingOf(context).bottom);
            final lockRect = Rect.fromLTWH(
              (bounds.maxWidth - 186 * visualScale) / 2,
              top + headerHeight + 32 + 58.5 * visualScale,
              186 * visualScale,
              239 * visualScale,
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
                        const SizedBox(height: 24),
                        Center(
                          child: SizedBox(
                            width: pageWidth,
                            height: headerHeight,
                            child: Stack(
                              children: [
                                Positioned.fill(child: header),
                                if (stackedHeader)
                                  Positioned(
                                    top: networkTop,
                                    left: 0,
                                    right: 0,
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      child: network,
                                    ),
                                  )
                                else
                                  Positioned(
                                    top: 0,
                                    right: 0,
                                    width: 120,
                                    child: Align(
                                      alignment: Alignment.topRight,
                                      child: network,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 32),
                        Center(
                          child: SizedBox(
                            key: const ValueKey('home-vault-card'),
                            width: pageWidth,
                            height: heroHeight,
                            child: _HomeHeroMetrics(
                              scale: visualScale,
                              height: heroHeight,
                              child: scan,
                            ),
                          ),
                        ),
                        const SizedBox(height: 32),
                        Padding(
                          key: const ValueKey('home-action-panel'),
                          padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              connect,
                              const SizedBox(height: 10),
                              receive,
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
                Positioned(
                  top: 0,
                  left: (bounds.maxWidth - 1080) / 2,
                  width: 1080,
                  height: 520,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: Opacity(
                        opacity: dark ? .12 : .1,
                        child: ShaderMask(
                          key: const ValueKey('home-castle-fade'),
                          blendMode: BlendMode.dstIn,
                          shaderCallback: (bounds) => const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black,
                              Colors.black,
                              Colors.transparent,
                            ],
                            stops: [0, .72, 1],
                          ).createShader(bounds),
                          child: dark
                              ? ColorFiltered(
                                  // Preserve the source illustration's grey
                                  // values while reversing them for the dark
                                  // ground. A srcIn tint would collapse every
                                  // wall, brick and window to one silhouette.
                                  colorFilter: const ColorFilter.matrix([
                                    -1,
                                    0,
                                    0,
                                    0,
                                    255,
                                    0,
                                    -1,
                                    0,
                                    0,
                                    255,
                                    0,
                                    0,
                                    -1,
                                    0,
                                    255,
                                    0,
                                    0,
                                    0,
                                    1,
                                    0,
                                  ]),
                                  child: _castleImage(),
                                )
                              : _castleImage(),
                        ),
                      ),
                    ),
                  ),
                ),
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
                                        painter: _IntroductionScrim(lockRect),
                                      ),
                                    ),
                                    Positioned(
                                      top: math.max(
                                        MediaQuery.paddingOf(context).top + 16,
                                        lockRect.top - 91,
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
                                      top: lockRect.bottom + 22,
                                      left: bounds.maxWidth / 2,
                                      height: compact ? 64 : 132,
                                      width: 1,
                                      child: const ColoredBox(
                                        color: Color(0xFF858686),
                                      ),
                                    ),
                                    Positioned(
                                      top:
                                          lockRect.bottom +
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

  Widget _castleImage() => Image.asset(
    'assets/figma/home-castle.webp',
    fit: BoxFit.fill,
    filterQuality: FilterQuality.high,
  );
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
            const SizedBox(
              width: 149,
              height: 192,
              child: FittedBox(child: _HomeLockArtwork()),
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

class _HomeHeroMetrics extends InheritedWidget {
  const _HomeHeroMetrics({
    required this.scale,
    required this.height,
    required super.child,
  });
  final double scale, height;
  @override
  bool updateShouldNotify(_HomeHeroMetrics oldWidget) =>
      scale != oldWidget.scale || height != oldWidget.height;
}

/// The unavailable state occupies the dial slot, leaving the account and cog.
class HomeAccessPanel extends StatelessWidget {
  const HomeAccessPanel({
    super.key,
    required this.title,
    required this.message,
    required this.action,
  });
  final String title, message;
  final Widget action;
  @override
  Widget build(BuildContext context) {
    final layout = context
        .dependOnInheritedWidgetOfExactType<_HomeHeroMetrics>();
    final height = layout?.height ?? 350;
    return Theme(
      data: Theme.of(context).brightness == Brightness.dark
          ? Theme.of(context)
          : buildAppTheme(Brightness.dark),
      child: Builder(
        builder: (context) => SizedBox(
          height: height,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 56, 32, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: ScrollAffordance(
                    expand: false,
                    fadeColor: AppColors.darkRaised,
                    builder: (scroll) => SingleChildScrollView(
                      controller: scroll,
                      child: Column(
                        children: [
                          const VaultIcon(
                            VaultGlyph.lock,
                            size: 24,
                            color: Colors.white,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              height: 26 / 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            message,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              height: 25 / 16,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                action,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One semantic/pointer action over the complete Figma Home row.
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
                constraints: const BoxConstraints(minHeight: 72),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 24,
                        child: Center(
                          child: VaultDraftAsset(
                            icon == VaultGlyph.link
                                ? 'icon-link'
                                : 'icon-shield-outline',
                            color: dark ? Colors.white : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          label,
                          style:
                              const TextStyle(
                                fontFamily: 'Geist',
                                fontSize: 16,
                                height: 25 / 16,
                                letterSpacing: -.21,
                                fontWeight: FontWeight.w500,
                              ).copyWith(
                                color: dark
                                    ? Colors.white
                                    : const Color(0xFF0E0E0E),
                              ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      VaultIcon(
                        VaultGlyph.chevronRight,
                        size: 20,
                        color: dark
                            ? Colors.white.withValues(alpha: .55)
                            : AppColors.lightControlOutline,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Figma lock artwork and the approved request action share one Home hero slot.
class HomeDialButton extends StatefulWidget {
  const HomeDialButton({
    super.key,
    required this.label,
    required this.identifier,
    required this.onTap,
    this.loading = false,
  });
  final String label, identifier;
  final VoidCallback? onTap;

  /// Shows progress in place of the center mark and keeps the dial undimmed.
  final bool loading;
  @override
  State<HomeDialButton> createState() => _HomeDialButtonState();
}

class _HomeDialButtonState extends State<HomeDialButton> {
  @override
  Widget build(BuildContext context) {
    final metrics = context
        .dependOnInheritedWidgetOfExactType<_HomeHeroMetrics>();
    final scale = metrics?.scale ?? 1;
    final enabled = widget.onTap != null;
    final dimmed = !enabled && !widget.loading;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          top: 58.5 * scale,
          left: 0,
          right: 0,
          child: Center(
            child: Opacity(
              opacity: dimmed ? .35 : 1,
              child: SizedBox(
                width: 186 * scale,
                height: 239 * scale,
                child: const FittedBox(child: _HomeLockArtwork()),
              ),
            ),
          ),
        ),
        Positioned(
          top: 329.5 * scale,
          left: 0,
          right: 0,
          child: Center(
            child: Semantics(
              key: ValueKey(widget.identifier),
              identifier: widget.identifier,
              button: true,
              enabled: enabled,
              label: ScreenCopy.scanRequest,
              onTap: widget.onTap,
              excludeSemantics: true,
              child: Opacity(
                opacity: dimmed ? .4 : 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 185,
                    minHeight: 50,
                  ),
                  child: Material(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? Colors.white
                        : const Color(0xFF2D3130),
                    borderRadius: BorderRadius.circular(28),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: widget.onTap,
                      excludeFromSemantics: true,
                      splashFactory: NoSplash.splashFactory,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (widget.loading)
                              const SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            else
                              const VaultIcon(VaultGlyph.qr, size: 20),
                            const SizedBox(width: 8),
                            Text(
                              widget.label,
                              style:
                                  const TextStyle(
                                    fontFamily: 'Geist',
                                    fontSize: 16,
                                    height: 25 / 16,
                                    fontWeight: FontWeight.w500,
                                  ).copyWith(
                                    color:
                                        Theme.of(context).brightness ==
                                            Brightness.dark
                                        ? const Color(0xFF1E2221)
                                        : Colors.white,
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
        ),
      ],
    );
  }
}

class _HomeLockArtwork extends StatelessWidget {
  const _HomeLockArtwork();

  @override
  Widget build(BuildContext context) => const SizedBox(
    key: ValueKey('home-lock-artwork'),
    width: 186,
    height: 239,
    child: Stack(
      children: [
        Positioned(
          left: 20,
          top: 0,
          child: VaultDraftAsset('home-lock-shackle'),
        ),
        Positioned(
          left: 21,
          top: 127,
          child: RotatedBox(
            quarterTurns: 2,
            child: VaultDraftAsset('home-lock-highlight'),
          ),
        ),
        Positioned(
          left: 0,
          top: 95.722,
          child: VaultDraftAsset('home-lock-body'),
        ),
      ],
    ),
  );
}

class HomeNetworkChip extends StatelessWidget {
  const HomeNetworkChip({super.key, required this.label, this.caution = false});
  final String label;
  final bool caution;
  @override
  Widget build(BuildContext context) => Text(
    label,
    textAlign: TextAlign.center,
    maxLines: 2,
    style: TextStyle(
      fontFamily: 'Geist',
      fontSize: 16,
      height: 25 / 16,
      letterSpacing: -.21,
      fontWeight: FontWeight.w500,
      color: caution ? context.warningMark : context.positiveText,
    ),
  );
}
