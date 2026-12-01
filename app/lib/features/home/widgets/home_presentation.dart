import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/balanced_title.dart';
import '../../../core/design/theme/design_tokens.dart'
    show VaultMotion, VaultType;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart' show VaultShadows;
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

class HomeConnectionReminder extends StatelessWidget {
  const HomeConnectionReminder({super.key, required this.onConnect});

  final VoidCallback? onConnect;

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: VaultSemanticIds.homeConnectionReminder,
    container: true,
    child: GroupCard(
      dividerIndent: 16,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(ScreenCopy.getStarted, style: context.type.headline),
          ),
        ),
        VaultButton.plain(
          label: ScreenCopy.connectVizor,
          icon: const VaultIcon(VaultGlyph.link, size: 18),
          onPressed: onConnect,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              ScreenCopy.signYourFirstTransaction,
              style: context.type.callout.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

bool _compactHome(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width < 360 ||
      size.height < 747 ||
      MediaQuery.textScalerOf(context).scale(15) > 15.75;
}

bool _stackHomeTiles(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 360 ||
    MediaQuery.textScalerOf(context).scale(17) > 20.4;

/// Home-only composition; native ownership and action admission stay with the caller.
class HomePresentation extends StatelessWidget {
  const HomePresentation({
    super.key,
    required this.header,
    required this.network,
    required this.connect,
    required this.receive,
    required this.scan,
    this.connectionAction,
    this.connectionReminder,
    this.headerHasBadge = false,
    this.firstRun = false,
    this.onDismissIntroduction,
  });
  final Widget header, network, connect, receive, scan;
  final Widget? connectionAction, connectionReminder;
  final bool headerHasBadge;
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final showIntroduction = firstRun;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: showIntroduction || colors.isDark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: ColoredBox(
        color: colors.canvas,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final compact = _compactHome(context);
            final media = MediaQuery.of(context);
            final stackTiles = _stackHomeTiles(context);
            final accountHeight = (45 + media.textScaler.scale(25)).clamp(
              70.0,
              double.infinity,
            );
            final badgeHeight = headerHasBadge
                ? 8 + media.textScaler.scale(22)
                : 0.0;
            final content = Padding(
              padding: EdgeInsets.only(top: media.padding.top),
              child: ClipRect(
                child: ScrollAffordance(
                  topFadeHeight: 8,
                  bottomFadeHeight: 24,
                  builder: (scroll) => SingleChildScrollView(
                    controller: scroll,
                    key: const ValueKey('home-page-scroll'),
                    padding: EdgeInsets.fromLTRB(
                      24,
                      compact ? 16 : 28,
                      24,
                      media.padding.bottom.clamp(24.0, double.infinity),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: accountHeight + badgeHeight,
                          child: header,
                        ),
                        const SizedBox(height: 8),
                        Center(child: network),
                        const SizedBox(height: 20),
                        if (connectionReminder case final reminder?) ...[
                          reminder,
                          const SizedBox(height: 16),
                        ],
                        SizedBox(
                          key: const ValueKey('home-vault-card'),
                          height: compact ? 284 : 332,
                          child: scan,
                        ),
                        ?connectionAction,
                        const SizedBox(height: 24),
                        if (stackTiles)
                          Column(
                            key: const ValueKey('home-action-panel'),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              connect,
                              const SizedBox(height: 10),
                              receive,
                            ],
                          )
                        else
                          IntrinsicHeight(
                            key: const ValueKey('home-action-panel'),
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
                          child: const _HomeIntroduction(),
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

class _HomeIntroduction extends StatelessWidget {
  const _HomeIntroduction();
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
                  fontWeight: FontWeight.w500,
                  fontFeatures: VaultType.liningFigures,
                  height: 32 / 30,
                  color: Colors.white,
                ),
              ),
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
    final colors = context.colors;
    final type = context.type;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(24),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ScrollAffordance(
                expand: false,
                fadeColor: colors.surface,
                builder: (scroll) => SingleChildScrollView(
                  controller: scroll,
                  child: Column(
                    children: [
                      VaultIcon(VaultGlyph.lock, size: 24, color: colors.ink),
                      const SizedBox(height: 12),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: type.headline.copyWith(color: colors.ink),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: type.body.copyWith(color: colors.inkSecondary),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            ),
            action,
          ],
        ),
      ),
    );
  }
}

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
    final colors = context.colors;
    final enabled = onTap != null;
    final ink = enabled ? colors.ink : colors.inkSecondary;
    final stacked = _stackHomeTiles(context);
    final text = Text(
      label,
      style: context.type.body.copyWith(
        color: ink,
        fontWeight: FontWeight.w500,
      ),
    );
    final glyph = VaultIcon(icon, color: ink, size: 24);
    return Pressable(
      identifier: identifier,
      semanticLabel: label,
      onPressed: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.press,
        constraints: BoxConstraints(minHeight: stacked ? 72 : 134),
        padding: const EdgeInsets.all(16),
        decoration: ShapeDecoration(
          color: pressed ? colors.surfacePressed : colors.surface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          shadows: colors.isDark || !enabled ? const [] : VaultShadows.surface,
        ),
        child: stacked
            ? Row(
                children: [
                  glyph,
                  const SizedBox(width: 12),
                  Expanded(child: text),
                ],
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(alignment: Alignment.topRight, child: glyph),
                  const SizedBox(height: 16),
                  text,
                ],
              ),
      ),
    );
  }
}

class HomeDialButton extends StatelessWidget {
  const HomeDialButton({
    super.key,
    required this.label,
    required this.identifier,
    required this.onTap,
    this.loading = false,
  });
  final String label, identifier;
  final VoidCallback? onTap;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Center(
            child: ExcludeSemantics(
              child: VaultIcon(
                key: const ValueKey('home-lock-artwork'),
                VaultGlyph.lock,
                size: 112,
                color: onTap == null && !loading
                    ? context.colors.inkSecondary
                    : context.colors.ink,
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: 243,
          child: VaultButton(
            identifier: identifier,
            label: label,
            onPressed: onTap,
            icon: loading
                ? SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: context.colors.inkSecondary,
                    ),
                  )
                : null,
          ),
        ),
        const SizedBox(height: 16),
      ],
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
    maxLines: 2,
    style: context.type.callout.copyWith(
      fontWeight: FontWeight.w500,
      color: caution ? context.warningMark : context.positiveText,
    ),
  );
}
