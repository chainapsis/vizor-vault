import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../state/account_display_name_controller.dart';
import '../native/account_avatar_client.dart';
import 'account_avatar_picker.dart';
import '../../../app/app_controller.dart';
import '../../../app/storage/vault_problem.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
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
  ({Object context, String name, AccountAvatar? avatar})? _profile;
  // Keep the public result copy stable while the native receipt is pending.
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
      _profile = null;
      _presentation = (outcome: false, canCheck: false, message: null);
    }
  }

  Future<void> _approve() async {
    await controller.launchRetirement();
    if (mounted) setState(() => _attempt++);
  }

  @override
  Widget build(BuildContext context) {
    // Pending removal closes live wallet access. Keep only the already
    // painted profile, scoped to this confirmation and this selection.
    final token = controller.walletDisplayContextToken;
    final busy = controller.retirementBusy;
    final name = widget.accountName.customLabel ?? controller.homeWalletName;
    if (!controller.isActive || !controller.hasViewingContext) {
      _profile = null;
    } else if (!busy && controller.hasLockedVault) {
      _profile = (context: token, name: name, avatar: controller.accountAvatar);
    } else if (!busy || _profile?.context != token) {
      _profile = null;
    }
    final walletName = _profile?.name ?? name;
    final diagnostic = controller.retirementDiagnostic;
    final support = diagnostic == null
        ? null
        : VaultProblemDetails.content(
            VaultProblem.cleanup(retirementDiagnostic: diagnostic),
          );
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

  Widget _accountCard(BuildContext context, String walletName) {
    const inset = 18.0;
    const leading = 44.0;
    const gap = 12.0;
    const rowPadding = EdgeInsets.symmetric(horizontal: inset, vertical: 12);
    return GroupCard(
      dividerIndent: inset + leading + gap,
      children: [
        Padding(
          padding: rowPadding,
          child: Row(
            mainAxisAlignment: widget.showRecoveryGuidance
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              AccountAvatarImage(avatar: _profile?.avatar, size: leading),
              if (walletName.isNotEmpty) const SizedBox(width: gap),
              Flexible(child: Text(walletName, style: context.type.headline)),
            ],
          ),
        ),
        if (widget.showRecoveryGuidance) ...[
          Padding(
            padding: rowPadding,
            child: Row(
              children: [
                SizedBox(
                  width: leading,
                  child: Center(
                    child: VaultIcon(
                      VaultGlyph.document,
                      size: 18,
                      color: context.colors.inkSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: gap),
                const Expanded(
                  child: Text(ScreenCopy.confirmRecoveryWordsFirst),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: inset),
            child: VaultListRow(
              label: ScreenCopy.exposedWordsMoveFunds,
              reviewNavigation: true,
              leading: const SizedBox(
                width: leading,
                child: Center(child: VaultIcon(VaultGlyph.warning)),
              ),
              semanticsIdentifier: VaultSemanticIds.recoveryExposure,
              onTap: controller.canOpenRecoveryGuide
                  ? () => controller.openRecoveryGuide(
                      topic: RecoveryTopic.phraseExposure,
                    )
                  : null,
            ),
          ),
        ],
      ],
    );
  }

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
          child: LayoutBuilder(
            builder: (context, constraints) {
              const topPadding = 16.0;
              final bottomPadding =
                  controller.canLaunchRetirement || controller.retirementBusy
                  ? 40.0
                  : StepScaffold.scrollBottomFor(context);
              return EdgeFade.whenScrollable(
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    top: topPadding,
                    bottom: bottomPadding,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(
                        0,
                        constraints.maxHeight - topPadding - bottomPadding,
                      ),
                    ),
                    child: Column(
                      key: const ValueKey('retirement-decision-content'),
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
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
                        _accountCard(context, walletName),
                      ],
                    ),
                  ),
                ),
              );
            },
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
              binding:
                  'wallet-removal-$_attempt-${controller.retirementBusy ? 'pending' : 'ready'}',
              enabled: !controller.retirementBusy,
              label: controller.retirementBusy
                  ? ScreenCopy.removingWallet
                  : ScreenCopy.slideToRemove,
              tone: ApprovalTone.destructive,
              onCompleted: _approve,
              approvalSemanticsIdentifier: VaultSemanticIds.retirementApprove,
            ),
          )
        : null,
  );
}
