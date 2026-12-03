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
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultPage, vaultAppBar;
import '../../../core/design/widgets/step_scaffold.dart'
    show BackChevron, StepScaffold;
import '../../../core/design/widgets/slide_to_approve.dart';
import '../../../core/design/widgets/task_components.dart' show VaultListRow;
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';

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
  AppController get controller => widget.controller;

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
    final message = controller.retirementMessage;
    final outcome =
        controller.canCheckRetirement ||
        (message != null && !isVaultToastCode(message)) ||
        (diagnostic != null && message != AppMessage.removalCancelled);
    return Semantics(
      identifier: VaultSemanticIds.screenRetirement,
      container: true,
      child: controller.retirementBusy
          ? StepScaffold(
              showBack: false,
              handlesSystemBack: false,
              centered: true,
              hero: const SizedBox.square(
                dimension: 72,
                child: Center(child: CircularProgressIndicator()),
              ),
              title: ScreenCopy.removingWallet,
              subtitle: ScreenCopy.removingWalletDescription(walletName),
            )
          : outcome
          ? ResultScaffold(
              hero: const ResultBadge(tone: ResultTone.warn),
              title: controller.canCheckRetirement
                  ? ScreenCopy.checkWalletRemoval
                  : ScreenCopy.removalNeedsAttention,
              detail: message == null
                  ? ScreenCopy.removalUnconfirmed
                  : AppCopy.message(message),
              handlesSystemBack: false,
              supplement: _accountCard(
                context,
                walletName,
                confirmation: false,
              ),
              actions: [
                if (support != null) ResultSupportAction(support: support),
                if (controller.canCheckRetirement)
                  foundation.VaultButton(
                    label: ScreenCopy.checkRemovalAgain,
                    identifier: VaultSemanticIds.retirementRecheck,
                    onPressed: controller.checkRetirementAgain,
                  ),
                if (controller.canCheckRetirement)
                  ResultAction(
                    label: ScreenCopy.close,
                    identifier: VaultSemanticIds.actionClose,
                    onPressed: controller.closeRetirement,
                  )
                else
                  foundation.VaultButton(
                    label: ScreenCopy.close,
                    identifier: VaultSemanticIds.actionClose,
                    onPressed: controller.closeRetirement,
                  ),
              ],
            )
          : _confirmation(context, walletName, support),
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
        semanticLabel: controller.canLaunchRetirement
            ? ScreenCopy.keepWallet
            : ScreenCopy.close,
        identifier: controller.canLaunchRetirement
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
              padding: const EdgeInsets.only(top: 16, bottom: 40),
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
                  // A typed cancellation failure has more context than the
                  // ordinary cancellation toast; retain its support disclosure.
                  if (support != null) ResultSupportAction(support: support),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    bottomNavigationBar: controller.canLaunchRetirement
        ? ReviewApprovalDock(
            key: const ValueKey('retirement-primary-action-dock'),
            showCancel: false,
            binding: 'wallet-removal-$_attempt',
            label: ScreenCopy.slideToRemove,
            compactLabel: ScreenCopy.removeWallet,
            cancelLabel: ScreenCopy.keepWallet,
            tone: ApprovalTone.destructive,
            foundationAppearance: true,
            onCompleted: _approve,
            onCancel: controller.closeRetirement,
            approvalSemanticsIdentifier: VaultSemanticIds.retirementApprove,
            cancelSemanticsIdentifier: VaultSemanticIds.retirementKeep,
          )
        : null,
  );
}
