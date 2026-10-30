import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'action_dock.dart';
import 'copy/app_copy.dart';
import 'copy/app_messages.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'haze_components.dart';
import 'design_tokens.dart';
import 'slide_to_approve.dart';
import 'task_components.dart';
import 'vault_problem.dart';
import 'vault_problem_details.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

class RetirementScreen extends StatefulWidget {
  const RetirementScreen({
    super.key,
    required this.controller,
    required this.accountName,
  });
  final AppController controller;
  final AccountDisplayName accountName;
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
    final title = controller.retirementBusy
        ? ScreenCopy.removingWallet
        : controller.canCheckRetirement
        ? ScreenCopy.checkWalletRemoval
        : ScreenCopy.removeThisWallet;
    final description = controller.retirementBusy
        ? ScreenCopy.removingWalletDescription(widget.accountName.signingLabel)
        : controller.canCheckRetirement
        ? ScreenCopy.removalUnconfirmed
        : ScreenCopy.removeWalletDescription(widget.accountName.signingLabel);
    return Semantics(
      identifier: VaultSemanticIds.screenRetirement,
      container: true,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: Text(
            ScreenCopy.settings,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(fontSize: 15),
          ),
          trailing: HazeCloseButton(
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
          child: HazePage(
            child: HazeShortStatusLayout(
              child: Column(
                key: const ValueKey('retirement-decision-content'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Theme.of(context).colorScheme.surface,
                      ),
                      child: VaultIcon(
                        VaultGlyph.trash,
                        size: 28,
                        color: context.plumForeground,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: HazeType.status.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    description,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  if (!controller.retirementBusy) ...[
                    const SizedBox(height: 20),
                    HazeSurface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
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
                          HazeSettingsRow(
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
                      ),
                    ),
                  ],
                  if (controller.retirementBusy) ...[
                    const SizedBox(height: 16),
                    const LinearProgressIndicator(),
                  ],
                  if (controller.retirementMessage case final message?) ...[
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: message == AppMessage.removalCancelled
                          ? const HazeNotice(
                              tone: HazeNoticeTone.info,
                              title: ScreenCopy.removalCancelled,
                              body: ScreenCopy.walletRemains,
                            )
                          : HazeNotice(
                              tone: HazeNoticeTone.caution,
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
                    HazeButton(
                      label: ScreenCopy.checkRemovalAgain,
                      semanticsIdentifier: VaultSemanticIds.retirementRecheck,
                      kind: HazeButtonKind.secondary,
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
                onCompleted: _approve,
                onCancel: controller.closeRetirement,
                approvalSemanticsIdentifier: VaultSemanticIds.retirementApprove,
                cancelSemanticsIdentifier: VaultSemanticIds.retirementKeep,
              )
            : HazeActionDock(
                key: const ValueKey('retirement-primary-action-dock'),
                child: HazeButton(
                  label: ScreenCopy.close,
                  kind: HazeButtonKind.secondary,
                  onPressed: controller.closeRetirement,
                  semanticsIdentifier: VaultSemanticIds.actionPageClose,
                ),
              ),
      ),
    );
  }
}
