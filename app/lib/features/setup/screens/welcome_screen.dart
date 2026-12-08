// Layout adapted from Nikita's Vault UI: lib/features/setup/screens/welcome_screen.dart.
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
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
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    required this.onCreate,
    required this.onRestore,
    this.notice,
    this.onBack,
    this.onReviewExposure,
    this.resetDelayed = false,
    super.key,
  });

  final VoidCallback? onCreate, onRestore;
  final String? notice;
  final VoidCallback? onReviewExposure, onBack;
  final bool resetDelayed;

  @override
  Widget build(BuildContext context) {
    if (notice case final message?) {
      return Semantics(
        identifier: VaultSemanticIds.screenWelcome,
        container: true,
        liveRegion: true,
        child: ResultScaffold(
          hero: const ResultBadge(tone: ResultTone.warn),
          title: 'Setup needs attention',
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
              label: 'Set up new vault',
              identifier: VaultSemanticIds.setupCreate,
              onPressed: onCreate,
            ),
            VaultButton.secondary(
              key: const ValueKey('welcome-restore'),
              label: 'Restore from secret passphrase',
              identifier: VaultSemanticIds.setupRestore,
              onPressed: onRestore,
            ),
          ],
        ),
      );
    }
    return _brandedWelcome(context);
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
                                    const Padding(
                                      padding: EdgeInsets.symmetric(
                                        vertical: 24,
                                      ),
                                      child: Center(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: ExcludeSemantics(
                                            child: Reveal(
                                              child: VaultLogoMetal(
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
                                                label: 'Set up new vault',
                                                glow: true,
                                                identifier: VaultSemanticIds
                                                    .setupCreate,
                                                onPressed: onCreate,
                                              ),
                                              VaultButton.secondary(
                                                key: const ValueKey(
                                                  'welcome-restore',
                                                ),
                                                label: 'Restore from secret passphrase',
                                                identifier: VaultSemanticIds
                                                    .setupRestore,
                                                onPressed: onRestore,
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
                    child: Reveal(child: VaultLogoMetal(size: brandSize)),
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
                label: 'Set up new vault',
                glow: true,
                identifier: VaultSemanticIds.setupCreate,
                onPressed: onCreate,
              ),
              VaultButton.secondary(
                key: const ValueKey('welcome-restore'),
                label: 'Restore from secret passphrase',
                identifier: VaultSemanticIds.setupRestore,
                onPressed: onRestore,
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

class _ResetGuidance extends StatefulWidget {
  const _ResetGuidance();
  @override
  State<_ResetGuidance> createState() => _ResetGuidanceState();
}

class _ResetGuidanceState extends State<_ResetGuidance> {
  bool _showHelp = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        liveRegion: true,
        child: Text(
          _showHelp
              ? 'Keep this phone offline. Close and reopen the app before trying again. Keep your written backup safe.'
              : 'This setup is taking longer than expected to close. Wait before setting up another vault.',
          textAlign: TextAlign.center,
          style: context.type.body.copyWith(color: context.colors.inkSecondary),
        ),
      ),
      VaultButton.plain(
        identifier: 'vault.setup.reset.help',
        label: _showHelp ? 'Back' : 'What can I do?',
        onPressed: () => setState(() => _showHelp = !_showHelp),
      ),
    ],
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
