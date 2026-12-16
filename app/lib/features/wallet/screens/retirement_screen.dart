import 'package:material_ui/material_ui.dart';

import '../state/account_display_name_controller.dart';
import 'account_avatar_picker.dart';
import '../../../app/app_controller.dart';
import '../../../app/storage/vault_problem.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultPage, vaultAppBar;
import '../../../core/design/widgets/step_scaffold.dart'
    show BackChevron, StepScaffold;
import '../../../core/design/widgets/slide_to_approve.dart';
import '../../../core/design/widgets/task_components.dart' show VaultListRow;
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';
import '../../../core/design/widgets/vault_window_layout.dart';

class RetirementScreen extends StatefulWidget {
  const RetirementScreen({
    super.key,
    required this.controller,
    required this.accountName,
    this.showRecoveryGuidance = false,
  });
  final AppController controller;
  final AccountDisplayName accountName;
  final bool showRecoveryGuidance;
  @override
  State<RetirementScreen> createState() => _RetirementScreenState();
}

class _RetirementScreenState extends State<RetirementScreen> {
  int _attempt = 0;
  // Only public result copy is retained while the exact native receipt is pending.
  ({bool outcome, bool canCheck, AppMessage? message}) _presentation = (
    outcome: false,
    canCheck: false,
    message: null,
  );
  AppController get controller => widget.controller;

  @override
  void didUpdateWidget(RetirementScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      _attempt = 0;
      _presentation = (outcome: false, canCheck: false, message: null);
    }
  }

  Future<void> _approve() async {
    await controller.launchRetirement();
    if (mounted) setState(() => _attempt++);
  }

  @override
  Widget build(BuildContext context) {
    final walletName =
        widget.accountName.customLabel ?? controller.homeWalletName;
    final diagnostic = controller.retirementDiagnostic;
    final support = diagnostic == null
        ? null
        : VaultProblemDetails.content(
            VaultProblem.cleanup(retirementDiagnostic: diagnostic),
          );
    final busy = controller.retirementBusy;
    if (!busy) {
      final message = controller.retirementMessage;
      _presentation = (
        outcome:
            controller.canCheckRetirement ||
            (message != null &&
                message != AppMessage.removalCancelled &&
                !isVaultToastCode(message)) ||
            (diagnostic != null && message != AppMessage.removalCancelled),
        canCheck: controller.canCheckRetirement,
        message: message,
      );
    }
    final message = _presentation.message;
    return Semantics(
      identifier: VaultSemanticIds.screenRetirement,
      container: true,
      child: ExcludeFocus(
        excluding: busy,
        child: AbsorbPointer(
          absorbing: busy,
          child: _presentation.outcome
              ? VaultTaskFrame(
                  backgroundColor: context.colors.canvas,
                  // Reserve the bar, available actions and one line of guidance.
                  minimum: VaultTaskMinimum.withContent(
                    context,
                    22,
                    fixedHeight:
                        VaultTaskMinimum.barAndDock +
                        (_presentation.canCheck
                            ? VaultTaskMinimum.extraAction
                            : 0) +
                        (support == null ? 0 : 48 + 16),
                  ),
                  child: VaultResult(
                    variant: _presentation.canCheck
                        ? VaultResultVariant.retry
                        : VaultResultVariant.closeOnly,
                    title: _presentation.canCheck
                        ? ScreenCopy.checkWalletRemoval
                        : ScreenCopy.removalNeedsAttention,
                    detail: message == null
                        ? ScreenCopy.removalUnconfirmed
                        : AppCopy.message(message),
                    handlesSystemBack: false,
                    supportDetails: support,
                    primaryAction: _presentation.canCheck
                        ? VaultResultAction(
                            label: ScreenCopy.checkRemovalAgain,
                            identifier: VaultSemanticIds.retirementRecheck,
                            onPressed: busy
                                ? null
                                : controller.checkRetirementAgain,
                          )
                        : VaultResultAction(
                            label: ScreenCopy.close,
                            identifier: VaultSemanticIds.actionClose,
                            onPressed: busy ? null : controller.closeRetirement,
                          ),
                    secondaryActions: [
                      if (_presentation.canCheck)
                        VaultResultAction(
                          label: ScreenCopy.close,
                          identifier: VaultSemanticIds.actionClose,
                          onPressed: busy ? null : controller.closeRetirement,
                        ),
                    ],
                  ),
                )
              : VaultTaskFrame(
                  backgroundColor: context.colors.canvas,
                  // Reserve the Back bar, approval dock and a line of guidance.
                  minimum: VaultTaskMinimum.withContent(
                    context,
                    54,
                    fixedHeight: VaultTaskMinimum.bar + 84,
                  ),
                  child: Builder(
                    builder: (context) =>
                        _confirmation(context, walletName, support),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _accountCard(
    BuildContext context,
    String walletName, {
    required bool confirmation,
  }) => GroupCard(
    children: [
      Padding(
        padding: confirmation
            ? const EdgeInsets.symmetric(horizontal: 18, vertical: 12)
            : const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (confirmation)
              Row(
                children: [
                  AccountAvatarImage(
                    avatar: controller.accountAvatar,
                    size: 44,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(walletName, style: context.type.headline),
                  ),
                ],
              )
            else
              Text(walletName),
            if (widget.showRecoveryGuidance) ...[
              const Divider(height: 24),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  VaultIcon(
                    VaultGlyph.document,
                    size: 18,
                    color: context.secondaryText,
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(ScreenCopy.confirmRecoveryWordsFirst),
                  ),
                ],
              ),
              const Divider(height: 24),
              VaultListRow(
                label: ScreenCopy.exposedWordsMoveFunds,
                reviewNavigation: true,
                leading: const VaultIcon(VaultGlyph.warning),
                semanticsIdentifier: VaultSemanticIds.recoveryExposure,
                onTap: controller.canOpenRecoveryGuide
                    ? () => controller.openRecoveryGuide(
                        topic: RecoveryTopic.phraseExposure,
                      )
                    : null,
              ),
            ],
          ],
        ),
      ),
    ],
  );

  Widget _confirmation(
    BuildContext context,
    String walletName,
    Widget? support,
  ) => Scaffold(
    backgroundColor: context.colors.canvas,
    appBar: vaultAppBar(
      context,
      title: const SizedBox.shrink(),
      leading: BackChevron(
        onPressed: controller.closeRetirement,
        semanticLabel:
            controller.canLaunchRetirement ||
                controller.retirementBusy ||
                _presentation.message == AppMessage.removalCancelled
            ? ScreenCopy.keepWallet
            : ScreenCopy.close,
        identifier:
            controller.canLaunchRetirement ||
                controller.retirementBusy ||
                _presentation.message == AppMessage.removalCancelled
            ? VaultSemanticIds.retirementKeep
            : VaultSemanticIds.actionClose,
      ),
    ),
    body: SafeArea(
      bottom: false,
      child: VaultPage(
        maxWidth: double.infinity,
        verticalInset: 0,
        child: SizedBox.expand(
          child: EdgeFade.whenScrollable(
            child: SingleChildScrollView(
              padding: EdgeInsets.only(
                top: 16,
                bottom:
                    controller.canLaunchRetirement || controller.retirementBusy
                    ? 40
                    : StepScaffold.scrollBottomFor(context),
              ),
              child: Column(
                key: const ValueKey('retirement-decision-content'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(
                    child: ResultBadge(tone: ResultTone.danger, size: 72),
                  ),
                  const SizedBox(height: 24),
                  BalancedText(
                    ScreenCopy.removeThisWallet,
                    textAlign: TextAlign.center,
                    style: context.type.title,
                  ),
                  const SizedBox(height: 10),
                  BalancedText(
                    ScreenCopy.removeWalletDescription(walletName),
                    textAlign: TextAlign.center,
                    style: context.type.body.copyWith(
                      color: context.colors.inkSecondary,
                    ),
                  ),
                  const SizedBox(height: 28),
                  _accountCard(context, walletName, confirmation: true),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    bottomNavigationBar:
        controller.canLaunchRetirement || controller.retirementBusy
        ? Semantics(
            liveRegion: controller.retirementBusy,
            child: ReviewApprovalDock(
              key: const ValueKey('retirement-primary-action-dock'),
              supportDetails: support,
              showCancel: false,
              binding:
                  'wallet-removal-$_attempt-${controller.retirementBusy ? 'pending' : 'ready'}',
              enabled: !controller.retirementBusy,
              label: controller.retirementBusy
                  ? ScreenCopy.removingWallet
                  : ScreenCopy.slideToRemove,
              compactLabel: controller.retirementBusy
                  ? ScreenCopy.removingWallet
                  : ScreenCopy.removeWallet,
              cancelLabel: ScreenCopy.keepWallet,
              tone: ApprovalTone.destructive,
              foundationAppearance: true,
              onCompleted: _approve,
              onCancel: controller.closeRetirement,
              approvalSemanticsIdentifier: VaultSemanticIds.retirementApprove,
              cancelSemanticsIdentifier: VaultSemanticIds.retirementKeep,
            ),
          )
        : null,
  );
}
