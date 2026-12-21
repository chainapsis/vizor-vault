import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../copy/shell_copy.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../theme/design_tokens.dart' show VaultMotion, VaultSheetTokens;
import '../theme/vault_icons.dart';
import 'balanced_text.dart';
import 'edge_fade.dart';
import 'result_badge.dart';
import 'result_scaffold.dart';
import 'vault_text_action.dart';
import 'step_scaffold.dart' show Dock;
import 'task_components.dart'
    show VaultSupportActions, VaultSupportDetails, VaultShortStatusLayout;
import 'vault_button.dart';
import 'vault_components.dart' show VaultStatusBlock;
import 'vault_icon.dart' show VaultGlyph;
import 'vault_sheet.dart';

enum VaultResultVariant {
  retry,
  closeOnly,
  recoveryBlocked,
  preSignRefusal,
  notice,
}

/// Presentation metadata only: admission and operation ownership stay in callers.
class VaultResultAction {
  const VaultResultAction({
    required this.label,
    required this.onPressed,
    this.identifier,
    this.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final String? identifier;
  final Key? key;

  Widget _primary() => VaultButton(
    key: key,
    label: label,
    onPressed: onPressed,
    identifier: identifier,
  );

  Widget _secondary() => VaultTextAction(
    key: key,
    label: label,
    onPressed: onPressed,
    identifier: identifier,
  );
}

/// Five fixed result presentations over the shared result and sheet layouts.
/// No variant creates a retry, exit, support route or enabled state of its own.
class VaultResult extends StatelessWidget {
  const VaultResult({
    super.key,
    required this.variant,
    required this.title,
    required this.detail,
    this.primaryAction,
    this.secondaryActions = const [],
    this.supportDetails,
    this.supplement,
    this.assurance,
    this.onClose,
    this.handlesSystemBack = true,
    this.noticeTitleReservation,
    this.noticeIcon,
  }) : assert(
         variant != VaultResultVariant.preSignRefusal || supportDetails == null,
       ),
       assert(variant == VaultResultVariant.notice || noticeIcon == null);

  final VaultResultVariant variant;
  final String title;
  final String detail;
  final VaultResultAction? primaryAction;
  final List<VaultResultAction> secondaryActions;
  final Widget? supportDetails;
  final Widget? supplement;
  final String? assurance;
  final VoidCallback? onClose;
  final bool handlesSystemBack;
  final String? noticeTitleReservation;
  final IconData? noticeIcon;

  /// Embedded outcomes retain their host's navigation and bottom dock.
  static Widget embedded({
    required VaultGlyph icon,
    required String title,
    String? message,
    Widget? supplement,
    Widget? supportDetails,
    List<Widget> actions = const [],
  }) => Builder(
    builder: (context) => VaultShortStatusLayout(
      centered: actions.isEmpty || MediaQuery.sizeOf(context).height < 640,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: VaultSpace.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: VaultStatusBlock(
                  icon: icon,
                  title: title,
                  body: message,
                  liveRegion: true,
                ),
              ),
            ),
            if (supplement != null) ...[
              const SizedBox(height: VaultSpace.lg),
              supplement,
            ],
            if (supportDetails != null || actions.isNotEmpty) ...[
              const SizedBox(height: VaultSpace.lg),
              VaultSupportActions(details: supportDetails, actions: actions),
            ],
          ],
        ),
      ),
    ),
  );

  ResultTone get _tone => switch (variant) {
    VaultResultVariant.retry => ResultTone.warn,
    VaultResultVariant.recoveryBlocked => ResultTone.danger,
    VaultResultVariant.notice ||
    VaultResultVariant.closeOnly ||
    VaultResultVariant.preSignRefusal => ResultTone.neutral,
  };

  Widget _badge({double size = 72}) => ResultBadge(
    tone: _tone,
    size: size,
    glyphDelay: variant == VaultResultVariant.notice
        ? VaultMotion.stagger
        : null,
    icon: switch (variant) {
      VaultResultVariant.retry => VaultIcons.alert,
      VaultResultVariant.notice => noticeIcon ?? VaultIcons.infoI,
      VaultResultVariant.closeOnly ||
      VaultResultVariant.preSignRefusal => VaultIcons.infoI,
      VaultResultVariant.recoveryBlocked => VaultIcons.close,
    },
  );

  List<Widget> get _actions => [
    if (primaryAction case final action?) action._primary(),
    for (final action in secondaryActions) action._secondary(),
  ];

  @override
  Widget build(BuildContext context) {
    if (variant == VaultResultVariant.notice) return _notice(context);
    final actions = _actions;
    return ResultScaffold(
      hero: _badge(),
      title: title,
      detail: detail,
      assurance: assurance,
      onClose: onClose,
      handlesSystemBack: handlesSystemBack,
      supplement: supportDetails == null
          ? supplement
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (supplement != null) ...[
                  supplement!,
                  const SizedBox(height: VaultSpace.md),
                ],
                VaultSupportDetails(details: supportDetails!),
              ],
            ),
      actions: actions,
    );
  }

  Widget _notice(BuildContext context) {
    final actions = _actions;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _badge(size: 40)),
        ...[
          const SizedBox(height: VaultSpace.md),
          LayoutBuilder(
            builder: (context, room) {
              final style = context.type.title2.copyWith(
                color: context.colors.ink,
              );
              final painter = TextPainter(
                text: TextSpan(
                  text: noticeTitleReservation ?? title,
                  style: style,
                ),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              )..layout(maxWidth: room.maxWidth);
              final height = painter.height;
              painter.dispose();
              return ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: Center(
                  child: Semantics(
                    header: true,
                    child: BalancedText(
                      title,
                      textAlign: TextAlign.center,
                      style: style,
                    ),
                  ),
                ),
              );
            },
          ),
        ],
        if (detail.isNotEmpty) ...[
          const SizedBox(height: VaultSpace.md),
          Semantics(
            liveRegion: true,
            child: BalancedText(
              detail,
              textAlign: TextAlign.center,
              style: context.type.body.copyWith(color: context.colors.ink),
            ),
          ),
        ],
        if (supplement case final supplement?) ...[
          const SizedBox(height: VaultSpace.md),
          supplement,
        ],
        if (supportDetails != null) ...[
          const SizedBox(height: VaultSpace.md),
          VaultSupportDetails(details: supportDetails!),
        ],
      ],
    );
    final paddedContent = Padding(
      padding: const EdgeInsets.fromLTRB(
        VaultSpace.page,
        VaultSheetTokens.top,
        VaultSpace.page,
        VaultSheetTokens.bottom,
      ),
      child: content,
    );
    return VaultSheetContents(
      title: ShellCopy.notice,
      showTitle: false,
      onClose: onClose,
      constrainBody: true,
      child: actions.isEmpty
          ? EdgeFade.whenScrollable(
              child: SingleChildScrollView(child: paddedContent),
            )
          : LayoutBuilder(
              builder: (context, room) {
                final dock = Dock(
                  children: [VaultSupportActions(actions: actions)],
                );
                // When full-scaled actions consume the sheet, scroll the entire
                // group instead of pinning a footer over an unusable body.
                if (room.maxHeight < _dockHeight(context, room.maxWidth) + 96) {
                  return EdgeFade.whenScrollable(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [paddedContent, dock],
                      ),
                    ),
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: EdgeFade.whenScrollable(
                        child: SingleChildScrollView(child: paddedContent),
                      ),
                    ),
                    dock,
                  ],
                );
              },
            ),
    );
  }

  double _dockHeight(BuildContext context, double width) {
    double labelHeight(
      String label,
      TextStyle style,
      double inset,
      double padding,
      double minimum,
    ) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(0, width - VaultSpace.page * 2 - inset));
      final height = math.max(minimum, painter.height + padding);
      painter.dispose();
      return height;
    }

    final quietStyle = context.type.callout.copyWith(
      fontWeight: FontWeight.w600,
    );
    return 4 +
        Dock.restingBottomFor(context) +
        (primaryAction == null
            ? 0
            : labelHeight(
                primaryAction!.label,
                context.type.headline,
                44,
                24,
                54,
              )) +
        secondaryActions.fold(
          0.0,
          (height, action) =>
              height + labelHeight(action.label, quietStyle, 16, 20, 44),
        ) +
        math.max(0, _actions.length - 1) * VaultSpace.sm;
  }
}
