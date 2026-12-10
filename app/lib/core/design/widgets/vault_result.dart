import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../copy/screen_copy.dart';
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
import 'task_components.dart' show VaultSupportActions, VaultSupportDetails;
import 'vault_button.dart';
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
    this.showNoticeHeader = true,
  }) : assert(
         variant != VaultResultVariant.preSignRefusal || supportDetails == null,
       ),
       assert(variant == VaultResultVariant.notice || noticeIcon == null),
       assert(variant == VaultResultVariant.notice || showNoticeHeader);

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
  final bool showNoticeHeader;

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
      supplement: supplement,
      actions: [
        if (supportDetails != null || actions.isNotEmpty)
          VaultSupportActions(details: supportDetails, actions: actions),
      ],
    );
  }

  Widget _notice(BuildContext context) {
    final actions = _actions;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _badge(size: 40)),
        if (title != ShellCopy.notice) ...[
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
        if (actions.isEmpty && supportDetails != null) ...[
          const SizedBox(height: VaultSpace.md),
          VaultSupportDetails(details: supportDetails!),
        ],
      ],
    );
    return VaultSheetContents(
      title: ShellCopy.notice,
      showTitle: showNoticeHeader,
      onClose: onClose,
      constrainBody: actions.isNotEmpty || !showNoticeHeader,
      child: actions.isEmpty
          ? showNoticeHeader
                ? content
                : EdgeFade.whenScrollable(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(
                        VaultSheetTokens.side,
                        VaultSheetTokens.top,
                        VaultSheetTokens.side,
                        VaultSheetTokens.bottom,
                      ),
                      child: content,
                    ),
                  )
          : LayoutBuilder(
              builder: (context, room) {
                final dock = Dock(
                  children: [
                    VaultSupportActions(
                      details: supportDetails,
                      actions: actions,
                    ),
                  ],
                );
                final paddedContent = Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: VaultSpace.page,
                    vertical: VaultSpace.sm,
                  ),
                  child: content,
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
        math.max(0, _actions.length - 1) * VaultSpace.sm +
        (supportDetails == null
            ? 0
            : labelHeight(
                    ScreenCopy.detailsForSupport,
                    quietStyle,
                    38,
                    20,
                    44,
                  ) +
                  VaultSpace.md);
  }
}
