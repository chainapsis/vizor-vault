import '../../../core/design/motion/vault_motion.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/distribution/android_distribution.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_text_action.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/widgets/task_components.dart'
    show VaultInlineDetails;
import '../../settings/screens/offline_update_screen.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

enum RefusalAction { update, scanAgain }

typedef RequestRefusalPresentation = ({
  String title,
  ResultTone tone,
  String? detail,
  RefusalAction? action,
  bool homeActions,
});

RequestRefusalPresentation _refusal(
  String title,
  ResultTone tone, {
  String? detail,
  RefusalAction? action,
  bool homeActions = false,
}) => (
  title: title,
  tone: tone,
  detail: detail,
  action: action,
  homeActions: homeActions,
);

RequestRefusalPresentation? requestRefusalPresentation(
  ControllerMessage? message, {
  String? walletName,
  String? walletNetwork,
  required bool ios,
  AndroidDistribution android = buildAndroidDistribution,
}) => switch (message?.code) {
  ControllerMessageCode.requestMixedPurpose => _refusal(
    ScreenCopy.requestVerificationFailed,
    ResultTone.danger,
    detail: '',
  ),
  ControllerMessageCode.requestAccountMismatch => _refusal(
    ScreenCopy.otherWalletRefusal,
    ResultTone.danger,
    detail: ScreenCopy.otherWalletRefusalDetail,
    homeActions: true,
  ),
  ControllerMessageCode.signingNetworkUnverified => _refusal(
    ScreenCopy.requestVerificationFailed,
    ResultTone.danger,
    detail: controllerMessageText(message!),
  ),
  ControllerMessageCode.unifiedScanNetworkMismatch => _refusal(
    ScreenCopy.wrongNetwork,
    ResultTone.danger,
    detail: switch (message?.network) {
      null || ControllerNetworkLabel.unknown => ScreenCopy.wrongNetworkCause,
      final network when walletNetwork != null =>
        ScreenCopy.wrongNetworkRefusal(
          requestNetwork: network.name,
          walletName: walletName ?? 'This vault',
          walletNetwork: walletNetwork,
        ),
      _ => ScreenCopy.wrongNetworkCause,
    },
    action: RefusalAction.scanAgain,
    homeActions: true,
  ),
  ControllerMessageCode.unsupportedRequestVersion => _refusal(
    ScreenCopy.updateRequestRefusal,
    ResultTone.danger,
    detail: ScreenCopy.updateCopy(ios: ios, android: android).refusalDetail,
    action: RefusalAction.update,
    homeActions: true,
  ),
  ControllerMessageCode.oneTimeAddressVerificationDisabled => _refusal(
    ScreenCopy.oneTimeOffRefusal,
    ResultTone.warn,
    detail: ScreenCopy.oneTimeOffRefusalDetail,
    homeActions: true,
  ),
  ControllerMessageCode.requestMalformed => _refusal(
    ScreenCopy.unreadableQrRefusal,
    ResultTone.danger,
    detail: ScreenCopy.unreadableQrRefusalDetail,
    action: RefusalAction.scanAgain,
  ),
  ControllerMessageCode.unsupportedRequest => _refusal(
    ScreenCopy.unsupportedRequestRefusal,
    ResultTone.danger,
    detail: ScreenCopy.prepareNewRequest,
  ),
  ControllerMessageCode.roundContinuationUnavailable => _refusal(
    ScreenCopy.roundContinuationRefusal,
    ResultTone.danger,
    detail: controllerMessageText(message!),
  ),
  ControllerMessageCode.requestResourceLimit => _refusal(
    ScreenCopy.requestSizeRefusal,
    ResultTone.danger,
    detail: ScreenCopy.requestSizeRefusalDetail,
  ),
  ControllerMessageCode.mainnetBlockedPendingAudit => _refusal(
    ScreenCopy.mainnetBlockedPendingAuditTitle,
    ResultTone.warn,
    detail: ScreenCopy.mainnetBlockedPendingAuditDetail,
  ),
  ControllerMessageCode.hybridNotSupported => _refusal(
    ScreenCopy.hybridNotSupportedTitle,
    ResultTone.warn,
    detail: ScreenCopy.hybridNotSupportedDetail,
  ),
  ControllerMessageCode.feeExceedsMinimum => _refusal(
    ScreenCopy.feeExceedsMinimumTitle,
    ResultTone.warn,
    detail: ScreenCopy.feeExceedsMinimumDetail,
  ),
  ControllerMessageCode.unreviewableMemo => _refusal(
    ScreenCopy.unreviewableMemoRefusal,
    ResultTone.warn,
    detail: ScreenCopy.unreviewableMemoRefusalDetail,
  ),
  ControllerMessageCode.externalSaplingRecipient => _refusal(
    ScreenCopy.externalSaplingRecipientRefusal,
    ResultTone.warn,
    detail: ScreenCopy.externalSaplingRecipientRefusalDetail,
  ),
  ControllerMessageCode.orchardInflow => _refusal(
    ScreenCopy.orchardInflowRefusal,
    ResultTone.warn,
    detail: ScreenCopy.orchardInflowRefusalDetail,
  ),
  ControllerMessageCode.saplingNewFunds => _refusal(
    ScreenCopy.saplingNewFundsRefusal,
    ResultTone.warn,
    detail: ScreenCopy.saplingNewFundsRefusalDetail,
  ),
  ControllerMessageCode.saplingUnsupported => _refusal(
    ScreenCopy.saplingNewFundsRefusal,
    ResultTone.warn,
    detail: ScreenCopy.saplingNewFundsRefusalDetail,
  ),
  ControllerMessageCode.consensusBranchExpiry => _refusal(
    ScreenCopy.upgradeExpiryRefusal,
    ResultTone.warn,
    detail: ScreenCopy.upgradeExpiryRefusalDetail,
  ),
  ControllerMessageCode.expiryOutOfRange => _refusal(
    ScreenCopy.expiryOutOfRangeRefusal,
    ResultTone.warn,
    detail: ScreenCopy.expiryOutOfRangeRefusalDetail,
  ),
  _ => null,
};

class RequestRefusalPage extends StatelessWidget {
  const RequestRefusalPage({
    super.key,
    required this.presentation,
    required this.detail,
    required this.close,
    required this.exitIdentifier,
    this.closeIdentifier = VaultSemanticIds.actionClose,
    this.onPrimary,
    this.onUpdate,
    this.shellHandlesBack = false,
    this.hasRetainedResponse = false,
  });

  final RequestRefusalPresentation presentation;
  final String? detail;
  final VoidCallback close;
  final String exitIdentifier;
  final String closeIdentifier;
  final VoidCallback? onPrimary;
  final VoidCallback? onUpdate;
  final bool shellHandlesBack;
  final bool hasRetainedResponse;

  String get _assurance => hasRetainedResponse
      ? ScreenCopy.thisRequestWasNotSigned
      : ScreenCopy.nothingWasSigned;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the bar, a two-action dock and one visible line of guidance.
    minimum: VaultTaskMinimum.withContent(
      context,
      22,
      fixedHeight: VaultTaskMinimum.barAndTwoActions,
    ),
    child: _buildRefusal(context),
  );

  Widget _buildRefusal(BuildContext context) {
    final action = presentation.action;
    if (action == RefusalAction.update) return _updateBuild(context);
    final correction = action == RefusalAction.update
        ? onUpdate ?? () => _showUpdateGuide(context)
        : onPrimary;
    return VaultResult(
      variant: VaultResultVariant.preSignRefusal,
      title: presentation.title,
      detail: detail ?? '',
      assurance: _assurance,
      onClose: close,
      handlesSystemBack: !shellHandlesBack,
      primaryAction: VaultResultAction(
        label: ScreenCopy.close,
        identifier: exitIdentifier,
        onPressed: close,
      ),
      secondaryActions: [
        if (action != null && correction != null)
          VaultResultAction(
            label: switch (action) {
              RefusalAction.update => ScreenCopy.howToUpdate,
              RefusalAction.scanAgain => ScreenCopy.scanAgain,
            },
            identifier: switch (action) {
              RefusalAction.update => VaultSemanticIds.settingsOfflineUpdate,
              RefusalAction.scanAgain => VaultSemanticIds.actionRetry,
            },
            onPressed: correction,
          ),
      ],
    );
  }

  Widget _updateBuild(BuildContext context) {
    final update = onUpdate ?? () => _showUpdateGuide(context);
    if (context.dependOnInheritedWidgetOfExactType<VaultInlineDetails>() !=
        null) {
      return StepScaffold(
        close: true,
        closeIdentifier: closeIdentifier,
        onClose: close,
        handlesSystemBack: !shellHandlesBack,
        centered: true,
        hero: const Padding(
          padding: EdgeInsets.only(top: 56),
          child: VaultLogoMetal(size: 152),
        ),
        title: presentation.title,
        subtitle: detail,
        content: [_UnsignedRequestNote(_assurance)],
        actions: [
          VaultButton(
            label: ScreenCopy.howToUpdate,
            identifier: VaultSemanticIds.settingsOfflineUpdate,
            onPressed: update,
          ),
          VaultTextAction(
            label: ScreenCopy.backToHome,
            identifier: exitIdentifier,
            onPressed: close,
          ),
        ],
      );
    }
    return ResultScaffold(
      close: true,
      closeIdentifier: closeIdentifier,
      onClose: close,
      handlesSystemBack: !shellHandlesBack,
      hero: const VaultLogoMetal(size: 176),
      title: presentation.title,
      detail: detail ?? '',
      assurance: _assurance,
      actions: [
        VaultButton(
          label: ScreenCopy.howToUpdate,
          identifier: VaultSemanticIds.settingsOfflineUpdate,
          onPressed: update,
        ),
        VaultTextAction(
          label: ScreenCopy.backToHome,
          identifier: exitIdentifier,
          onPressed: close,
        ),
      ],
    );
  }

  void _showUpdateGuide(BuildContext context) {
    Navigator.of(context).push<void>(
      VaultBackPageRoute(
        pageBuilder: (guideContext, _, _) => OfflineUpdateScreen(
          onDone: () => Navigator.of(guideContext).pop(),
          handlesSystemBack: true,
        ),
      ),
    );
  }
}

class _UnsignedRequestNote extends StatelessWidget {
  const _UnsignedRequestNote(this.assurance);

  final String assurance;

  @override
  Widget build(BuildContext context) => Center(
    child: DecoratedBox(
      decoration: ShapeDecoration(
        color: context.colors.surfaceSunken,
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 9, 18, 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(VaultIcons.shield, size: 20, color: context.colors.ink),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                assurance,
                textAlign: TextAlign.center,
                style: context.type.callout.copyWith(
                  color: context.colors.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
