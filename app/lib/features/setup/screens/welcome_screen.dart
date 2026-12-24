// Layout adapted from Nikita's Vault UI: lib/features/setup/screens/welcome_screen.dart.
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultSizing;
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/ascii_field.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/widgets/step_scaffold.dart' show BackChevron, Dock;
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/task_components.dart' show VaultListRow;
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../settings/state/app_language_controller.dart';
import '../widgets/welcome_language_button.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    required this.onCreate,
    required this.onRestore,
    this.notice,
    this.fromLaunch = false,
    this.onBack,
    this.onReviewExposure,
    this.resetDelayed = false,
    this.resetPending = false,
    this.language,
    super.key,
  });

  final VoidCallback? onCreate, onRestore;
  final String? notice;
  final bool fromLaunch;
  final VoidCallback? onReviewExposure, onBack;
  final bool resetDelayed;
  final bool resetPending;

  /// Offered, never asked: each first screen works without touching it.
  final AppLanguageController? language;

  @override
  Widget build(BuildContext context) {
    final page = _page(context);
    final language = this.language;
    if (language == null) return page;
    return Stack(
      children: [
        Positioned.fill(child: page),
        SafeArea(
          child: Align(
            alignment: AlignmentDirectional.topEnd,
            heightFactor: 1,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              // Welcome is dark in both appearances; a notice is not.
              child: notice == null
                  ? Theme(
                      data: buildAppTheme(Brightness.dark)
                          .copyWith(platform: Theme.of(context).platform),
                      child: WelcomeLanguageButton(controller: language),
                    )
                  : WelcomeLanguageButton(controller: language),
            ),
          ),
        ),
      ],
    );
  }

  Widget _page(BuildContext context) {
    if (notice case final message?) {
      final result = Semantics(
        identifier: VaultSemanticIds.screenWelcome,
        container: true,
        liveRegion: true,
        child: ResultScaffold(
          hero: const ResultBadge(tone: ResultTone.warn),
          title: l10n.setupNeedsAttention,
          detail: message,
          showBack: onBack != null,
          onBack: onBack,
          handlesSystemBack: false,
          supplement: onReviewExposure == null
              ? null
              : VaultListRow(
                  label: ScreenCopy.recoveryWordsMayBeExposed,
                  showChevron: true,
                  onTap: onReviewExposure,
                ),
          actions: [
            VaultButton(
              key: const ValueKey('welcome-create'),
              label: l10n.setUpNewVault,
              identifier: VaultSemanticIds.setupCreate,
              onPressed: onCreate,
            ),
            VaultButton.secondary(
              key: const ValueKey('welcome-restore'),
              label: l10n.restoreFromSecretPassphrase,
              identifier: VaultSemanticIds.setupRestore,
              onPressed: onRestore,
            ),
          ],
        ),
      );
      if (MediaQuery.displayFeaturesOf(context).isEmpty) return result;
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        minimum: VaultTaskMinimum.withContent(
          context,
          54,
          fixedHeight: VaultTaskMinimum.barAndTwoActions,
        ),
        child: result,
      );
    }
    final page = _brandedWelcome(context);
    if (onBack != null && MediaQuery.displayFeaturesOf(context).isEmpty) {
      return page;
    }
    return VaultTaskFrame(
      backgroundColor: VaultColors.dark.canvas,
      // Prefer room for both actions and a line of the scrollable heading.
      minimum: VaultTaskMinimum.withContent(
        context,
        54,
        fixedHeight:
            2 * VaultSizing.primaryAction +
            Dock.gap +
            (onBack == null ? 0 : VaultTaskMinimum.bar),
      ),
      child: page,
    );
  }

  Widget _brandedWelcome(BuildContext context) => Theme(
    data: buildAppTheme(Brightness.dark)
        .copyWith(platform: Theme.of(context).platform),
    child: Builder(
      builder: (context) {
        final colors = context.colors;
        final type = context.type;
        final screen = MediaQuery.sizeOf(context);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light,
          child: Semantics(
            identifier: VaultSemanticIds.screenWelcome,
            container: true,
            child: Scaffold(
              backgroundColor: colors.canvas,
              body: Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: screen.height * .64,
                    child: AsciiField(
                      color: colors.ink.withValues(alpha: .2),
                      quietTop:
                          MediaQuery.paddingOf(context).top + VaultSpace.md,
                    ),
                  ),
                  SafeArea(
                    bottom: false,
                    child: LayoutBuilder(
                      builder: (context, bounds) => SingleChildScrollView(
                        clipBehavior: Clip.hardEdge,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: bounds.maxHeight,
                          ),
                          child: onBack != null
                              ? _currentContent(context)
                              : _WelcomeLayout(
                                  children: [
                                    const SizedBox.shrink(),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 24,
                                      ),
                                      child: Center(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: ExcludeSemantics(
                                            child: Reveal(
                                              enabled: !fromLaunch,
                                              child: VaultLogoMetal(
                                                fadeIn: !fromLaunch,
                                                size: VaultLogoMetal.heroSize,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: VaultSpace.page,
                                          ),
                                          child: Column(
                                            children: [
                                              Reveal(
                                                index: 5,
                                                child: Semantics(
                                                  header: true,
                                                  child: BalancedText(
                                                    ScreenCopy.productName,
                                                    textAlign: TextAlign.center,
                                                    style: type.displayLarge
                                                        .copyWith(
                                                          color: colors.ink,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(
                                                height: VaultSpace.sm,
                                              ),
                                              Reveal(
                                                index: 7,
                                                child: BalancedText(
                                                  ScreenCopy
                                                      .offlineSignerForVizorWallet,
                                                  textAlign: TextAlign.center,
                                                  style: type.lead.copyWith(
                                                    color: colors.inkSecondary,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 52),
                                        Reveal(
                                          index: 9,
                                          child: Dock(
                                            below: const ExcludeSemantics(
                                              child: VizorShield(),
                                            ),
                                            children: [
                                              if (resetDelayed)
                                                const _ResetGuidance(),
                                              VaultButton(
                                                key: const ValueKey(
                                                  'welcome-create',
                                                ),
                                                label: l10n.setUpNewVault,
                                                glow: true,
                                                identifier: VaultSemanticIds
                                                    .setupCreate,
                                                onPressed: resetDelayed
                                                    ? null
                                                    : onCreate,
                                                busy: resetPending,
                                              ),
                                              VaultButton.secondary(
                                                key: const ValueKey(
                                                  'welcome-restore',
                                                ),
                                                label: l10n
                                                    .restoreFromSecretPassphrase,
                                                identifier: VaultSemanticIds
                                                    .setupRestore,
                                                onPressed: resetDelayed
                                                    ? null
                                                    : onRestore,
                                                busy: resetPending,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  Widget _currentContent(BuildContext context) {
    final colors = context.colors;
    final type = context.type;
    final screen = MediaQuery.sizeOf(context);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final brandSize = math.min(
      VaultLogoMetal.heroSize,
      math.min(screen.width * .64, screen.height * .34 / scale),
    );
    return IntrinsicHeight(
      child: Column(
        children: [
          if (onBack != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 12),
                child: BackChevron(onPressed: onBack),
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: SizedBox.square(
                  dimension: brandSize,
                  child: ExcludeSemantics(
                    child: Reveal(
                      enabled: !fromLaunch,
                      child: VaultLogoMetal(
                        size: brandSize,
                        fadeIn: !fromLaunch,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: VaultSpace.page),
            child: Column(
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    ScreenCopy.productName,
                    textAlign: TextAlign.center,
                    style: type.displayLarge.copyWith(color: colors.ink),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  ScreenCopy.offlineSignerForVizorWallet,
                  textAlign: TextAlign.center,
                  style: type.lead.copyWith(color: colors.inkSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: 52),
          Dock(
            children: [
              if (resetDelayed) const _ResetGuidance(),
              VaultButton(
                key: const ValueKey('welcome-create'),
                label: l10n.setUpNewVault,
                glow: true,
                identifier: VaultSemanticIds.setupCreate,
                onPressed: resetDelayed ? null : onCreate,
                busy: resetPending,
              ),
              VaultButton.secondary(
                key: const ValueKey('welcome-restore'),
                label: l10n.restoreFromSecretPassphrase,
                identifier: VaultSemanticIds.setupRestore,
                onPressed: resetDelayed ? null : onRestore,
                busy: resetPending,
              ),
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: ExcludeSemantics(child: VizorShield()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ResetGuidance extends StatelessWidget {
  const _ResetGuidance();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Semantics(
      liveRegion: true,
      child: Text(
        l10n.setupIsStillClosingIfThis,
        textAlign: TextAlign.center,
        style: context.type.body.copyWith(color: context.colors.inkSecondary),
      ),
    ),
  );
}

/// Measures the words/actions first, then gives the artwork the remaining room.
/// Unlike intrinsic layout, this lets BalancedText use its actual width. Short
/// or large-text pages scroll once the words and 24pt hero air fill the canvas.
class _WelcomeLayout extends MultiChildRenderObjectWidget {
  const _WelcomeLayout({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _WelcomeLayoutBox();
}

class _WelcomeLayoutData extends ContainerBoxParentData<RenderBox> {}

class _WelcomeLayoutBox extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _WelcomeLayoutData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _WelcomeLayoutData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _WelcomeLayoutData) {
      child.parentData = _WelcomeLayoutData();
    }
  }

  @override
  void performLayout() {
    final header = firstChild!;
    final artwork = childAfter(header)!;
    final words = childAfter(artwork)!;
    final width = constraints.maxWidth;
    final contentConstraints = BoxConstraints.tightFor(width: width);
    header.layout(contentConstraints, parentUsesSize: true);
    words.layout(contentConstraints, parentUsesSize: true);
    final height = math.max(
      constraints.minHeight,
      header.size.height + words.size.height + 48,
    );
    size = constraints.constrain(Size(width, height));
    final heroHeight = math.max(
      0.0,
      size.height - header.size.height - words.size.height,
    );
    artwork.layout(
      BoxConstraints.tight(Size(width, heroHeight)),
      parentUsesSize: true,
    );
    (header.parentData! as _WelcomeLayoutData).offset = Offset.zero;
    (artwork.parentData! as _WelcomeLayoutData).offset = Offset(
      0,
      header.size.height,
    );
    (words.parentData! as _WelcomeLayoutData).offset = Offset(
      0,
      header.size.height + heroHeight,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
