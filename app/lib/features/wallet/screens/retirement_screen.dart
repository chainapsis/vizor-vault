import 'package:material_ui/material_ui.dart';

import '../state/account_display_name_controller.dart';
import 'account_avatar_picker.dart';
import '../../../app/app_controller.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/vault_status_title.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/step_scaffold.dart' show BackChevron;
import '../../../core/design/widgets/slide_to_approve.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../app/storage/vault_problem.dart';
import '../../../app/storage/vault_problem_details.dart';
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
    if (controller.retirementBusy ||
        controller.canCheckRetirement ||
        (controller.retirementMessage != null &&
            !isVaultToastCode(controller.retirementMessage)) ||
        controller.retirementDiagnostic != null) {
      return _currentBuild(context);
    }
    final walletName =
        widget.accountName.customLabel ?? controller.homeWalletName;
    final title = controller.retirementBusy
        ? ScreenCopy.removingWallet
        : controller.canCheckRetirement
        ? ScreenCopy.checkWalletRemoval
        : ScreenCopy.removeThisWallet;
    final description = controller.retirementBusy
        ? ScreenCopy.removingWalletDescription(walletName)
        : controller.canCheckRetirement
        ? ScreenCopy.removalUnconfirmed
        : ScreenCopy.removeWalletDescription(walletName);
    return Semantics(
      identifier: VaultSemanticIds.screenRetirement,
      container: true,
      child: Scaffold(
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
                        title,
                        textAlign: TextAlign.center,
                        style: context.type.title,
                      ),
                      const SizedBox(height: 10),
                      BalancedText(
                        description,
                        textAlign: TextAlign.center,
                        style: context.type.body.copyWith(
                          color: context.colors.inkSecondary,
                        ),
                      ),
                      if (!controller.retirementBusy) ...[
                        const SizedBox(height: 28),
                        GroupCard(
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 12,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      AccountAvatarImage(
                                        avatar: controller.accountAvatar,
                                        size: 44,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          walletName,
                                          style: context.type.headline,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (widget.showRecoveryGuidance) ...[
                                    const Divider(height: 24),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        VaultIcon(
                                          VaultGlyph.document,
                                          size: 18,
                                          color: context.secondaryText,
                                        ),
                                        const SizedBox(width: 12),
                                        const Expanded(
                                          child: Text(
                                            ScreenCopy
                                                .confirmRecoveryWordsFirst,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const Divider(height: 24),
                                    VaultListRow(
                                      label: ScreenCopy.exposedWordsMoveFunds,
                                      reviewNavigation: true,
                                      leading: const VaultIcon(
                                        VaultGlyph.warning,
                                      ),
                                      semanticsIdentifier:
                                          VaultSemanticIds.recoveryExposure,
                                      onTap: controller.canOpenRecoveryGuide
                                          ? () => controller.openRecoveryGuide(
                                              topic:
                                                  RecoveryTopic.phraseExposure,
                                            )
                                          : null,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (controller.retirementBusy) ...[
                        const SizedBox(height: 16),
                        LinearProgressIndicator(color: context.plumForeground),
                      ],
                      if (controller.retirementMessage case final message?
                          when !isVaultToastCode(message)) ...[
                        const SizedBox(height: 16),
                        Semantics(
                          liveRegion: true,
                          child: message == AppMessage.removalCancelled
                              ? VaultSurface(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 14,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      VaultIcon(
                                        VaultGlyph.info,
                                        size: 20,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: DefaultTextStyle.merge(
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodyMedium
                                              ?.copyWith(
                                                fontSize: 16,
                                                height: 22 / 16,
                                                fontWeight: FontWeight.w500,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurface,
                                              ),
                                          child: const Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(ScreenCopy.removalCancelled),
                                              SizedBox(height: 4),
                                              Text(ScreenCopy.walletRemains),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : VaultNotice(
                                  tone: VaultNoticeTone.caution,
                                  title: ScreenCopy.removalNeedsAttention,
                                  body: AppCopy.message(message),
                                ),
                        ),
                      ],
                      if (controller.retirementDiagnostic
                          case final diagnostic?)
                        VaultProblemDetails(
                          problem: VaultProblem.cleanup(
                            retirementDiagnostic: diagnostic,
                          ),
                        ),
                      if (controller.canCheckRetirement)
                        VaultButton(
                          label: ScreenCopy.checkRemovalAgain,
                          semanticsIdentifier:
                              VaultSemanticIds.retirementRecheck,
                          kind: VaultButtonKind.secondary,
                          onPressed: controller.checkRetirementAgain,
                        ),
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
      ),
    );
  }

  Widget _currentBuild(BuildContext context) {
    final walletName =
        widget.accountName.customLabel ?? controller.homeWalletName;
    final title = controller.retirementBusy
        ? ScreenCopy.removingWallet
        : controller.canCheckRetirement
        ? ScreenCopy.checkWalletRemoval
        : ScreenCopy.removeThisWallet;
    final description = controller.retirementBusy
        ? ScreenCopy.removingWalletDescription(walletName)
        : controller.canCheckRetirement
        ? ScreenCopy.removalUnconfirmed
        : ScreenCopy.removeWalletDescription(walletName);
    return Semantics(
      identifier: VaultSemanticIds.screenRetirement,
      container: true,
      child: Scaffold(
        backgroundColor: context.colors.canvas,
        appBar: vaultAppBar(
          context,
          leadingWidth: 68,
          leadingPadding: const EdgeInsets.symmetric(horizontal: 10),
          title: const SizedBox.shrink(),
          trailing: VaultCloseButton(
            padding: const EdgeInsets.only(right: 16),
            onPressed: controller.closeRetirement,
            label: controller.canLaunchRetirement
                ? ScreenCopy.keepWallet
                : ScreenCopy.close,
            identifier: controller.canLaunchRetirement
                ? VaultSemanticIds.retirementKeep
                : VaultSemanticIds.actionClose,
          ),
        ),
        body: SafeArea(
          child: VaultPage(
            horizontalInset: 16,
            child: VaultShortStatusLayout(
              child: Column(
                key: const ValueKey('retirement-decision-content'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(
                    child: ResultBadge(tone: ResultTone.danger, size: 72),
                  ),
                  const SizedBox(height: 24),
                  VaultStatusTitle(title, textStyle: context.type.title),
                  const SizedBox(height: 16),
                  Text(
                    description,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  if (!controller.retirementBusy) ...[
                    const SizedBox(height: 20),
                    VaultSurface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              AccountAvatarImage(
                                avatar: controller.accountAvatar,
                                size: 44,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  walletName,
                                  style: context.type.headline,
                                ),
                              ),
                            ],
                          ),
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
                                  child: Text(
                                    ScreenCopy.confirmRecoveryWordsFirst,
                                  ),
                                ),
                              ],
                            ),
                            const Divider(height: 24),
                            VaultListRow(
                              label: ScreenCopy.exposedWordsMoveFunds,
                              reviewNavigation: true,
                              leading: const VaultIcon(VaultGlyph.warning),
                              semanticsIdentifier:
                                  VaultSemanticIds.recoveryExposure,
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
                  if (controller.retirementBusy) ...[
                    const SizedBox(height: 16),
                    LinearProgressIndicator(color: context.plumForeground),
                  ],
                  if (controller.retirementMessage case final message?
                      when !isVaultToastCode(message)) ...[
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: message == AppMessage.removalCancelled
                          ? VaultSurface(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 14,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  VaultIcon(
                                    VaultGlyph.info,
                                    size: 20,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: DefaultTextStyle.merge(
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            fontSize: 16,
                                            height: 22 / 16,
                                            fontWeight: FontWeight.w500,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSurface,
                                          ),
                                      child: const Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(ScreenCopy.removalCancelled),
                                          SizedBox(height: 4),
                                          Text(ScreenCopy.walletRemains),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : VaultNotice(
                              tone: VaultNoticeTone.caution,
                              title: ScreenCopy.removalNeedsAttention,
                              body: AppCopy.message(message),
                            ),
                    ),
                  ],
                  if (controller.retirementDiagnostic case final diagnostic?)
                    VaultProblemDetails(
                      problem: VaultProblem.cleanup(
                        retirementDiagnostic: diagnostic,
                      ),
                    ),
                  if (controller.canCheckRetirement)
                    VaultButton(
                      label: ScreenCopy.checkRemovalAgain,
                      semanticsIdentifier: VaultSemanticIds.retirementRecheck,
                      kind: VaultButtonKind.secondary,
                      onPressed: controller.checkRetirementAgain,
                    ),
                ],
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
      ),
    );
  }
}
