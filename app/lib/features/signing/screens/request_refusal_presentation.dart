import 'package:material_ui/material_ui.dart';

import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../settings/screens/offline_update_screen.dart';
import '../../../core/design/widgets/task_components.dart'
    show VaultDetailsRow, VaultListRow, VaultInlineDetails;
import '../../../core/design/accessibility/vault_semantic_ids.dart';

enum RefusalAction { lock, settings, update, scanAgain }

typedef RequestRefusalPresentation = ({
  String title,
  ResultTone tone,
  String? detail,
  RefusalAction? action,
  bool showSupport,
  bool homeActions,
});

RequestRefusalPresentation _refusal(
  String title,
  ResultTone tone, {
  String? detail,
  RefusalAction? action,
  bool showSupport = false,
  bool homeActions = false,
}) => (
  title: title,
  tone: tone,
  detail: detail,
  action: action,
  showSupport: showSupport,
  homeActions: homeActions,
);

RequestRefusalPresentation? requestRefusalPresentation(
  ControllerMessage? message, {
  String? walletName,
  String? walletNetwork,
  required bool ios,
}) => switch (message?.code) {
  ControllerMessageCode.requestAccountMismatch => _refusal(
    ScreenCopy.otherWalletRefusal,
    ResultTone.danger,
    detail: ScreenCopy.otherWalletRefusalDetail,
    action: RefusalAction.lock,
    homeActions: true,
    showSupport: false,
  ),
  ControllerMessageCode.signingNetworkUnverified => _refusal(
    ScreenCopy.requestVerificationFailed,
    ResultTone.danger,
    detail: controllerMessageText(message!),
    showSupport: true,
  ),
  ControllerMessageCode.unifiedScanNetworkMismatch => _refusal(
    ScreenCopy.wrongNetwork,
    ResultTone.danger,
    detail: message?.network != null && walletNetwork != null
        ? ScreenCopy.wrongNetworkRefusal(
            requestNetwork: message!.network!.name,
            walletName: walletName ?? 'This vault',
            walletNetwork: walletNetwork,
          )
        : null,
    action: RefusalAction.scanAgain,
    homeActions: true,
    showSupport: false,
  ),
  ControllerMessageCode.unsupportedRequestVersion => _refusal(
    ScreenCopy.updateRequestRefusal,
    ResultTone.danger,
    detail: ios
        ? ScreenCopy.iosUpdateRequestRefusalDetail
        : ScreenCopy.androidUpdateRequestRefusalDetail,
    action: RefusalAction.update,
    homeActions: true,
    showSupport: false,
  ),
  ControllerMessageCode.oneTimeAddressVerificationDisabled => _refusal(
    ScreenCopy.oneTimeOffRefusal,
    ResultTone.warn,
    detail: ScreenCopy.oneTimeOffRefusalDetail,
    action: RefusalAction.settings,
    homeActions: true,
    showSupport: false,
  ),
  ControllerMessageCode.pqTransparentSigningDisabled => _refusal(
    ScreenCopy.pqTransparentOffRefusal,
    ResultTone.warn,
    detail: ScreenCopy.pqTransparentOffRefusalDetail,
    action: RefusalAction.settings,
    homeActions: true,
    showSupport: false,
  ),
  ControllerMessageCode.requestMalformed => _refusal(
    ScreenCopy.unreadableQrRefusal,
    ResultTone.danger,
    detail: ScreenCopy.unreadableQrRefusalDetail,
    action: RefusalAction.scanAgain,
  ),
  ControllerMessageCode.requestResourceLimit => _refusal(
    ScreenCopy.requestSizeRefusal,
    ResultTone.danger,
    detail: ScreenCopy.requestSizeRefusalDetail,
  ),
  ControllerMessageCode.externalSaplingRecipient => _refusal(
    ScreenCopy.externalSaplingRecipientRefusal,
    ResultTone.warn,
    detail: ScreenCopy.externalSaplingRecipientRefusalDetail,
    showSupport: false,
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
    ScreenCopy.saplingRefusal,
    ResultTone.warn,
    detail: ScreenCopy.saplingRefusalDetail,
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
    required this.closeIdentifier,
    required this.homeIdentifier,
    this.onPrimary,
    this.onUpdate,
    this.onOpenSupport,
    this.support,
    this.shellHandlesBack = false,
  });

  final RequestRefusalPresentation presentation;
  final String? detail;
  final VoidCallback close;
  final String closeIdentifier;
  final String homeIdentifier;
  final VoidCallback? onPrimary;
  final VoidCallback? onUpdate;
  final VoidCallback? onOpenSupport;
  final Widget? support;
  final bool shellHandlesBack;

  @override
  Widget build(BuildContext context) {
    if (context.dependOnInheritedWidgetOfExactType<VaultInlineDetails>() !=
        null) {
      return _currentBuild(context);
    }
    final action = presentation.action;
    final primary = action == RefusalAction.update
        ? onUpdate ?? () => _showUpdateGuide(context)
        : onPrimary;
    final primaryLabel = switch (action) {
      RefusalAction.lock => ScreenCopy.lockVault,
      RefusalAction.settings => ScreenCopy.refusalOpenSettings,
      RefusalAction.update => ScreenCopy.howToUpdate,
      RefusalAction.scanAgain => ScreenCopy.scanAgain,
      null => '',
    };
    final primaryIdentifier = switch (action) {
      RefusalAction.lock => VaultSemanticIds.settingsLockWallet,
      RefusalAction.settings => VaultSemanticIds.settingsEntry,
      RefusalAction.update => VaultSemanticIds.settingsOfflineUpdate,
      RefusalAction.scanAgain => VaultSemanticIds.actionRetry,
      null => null,
    };
    final supportRow =
        !presentation.showSupport || (onOpenSupport == null && support == null)
        ? null
        : ResultSupportAction(support: support, onOpen: onOpenSupport);
    return ResultScaffold(
      close: presentation.homeActions,
      closeIdentifier: closeIdentifier,
      onClose: close,
      handlesSystemBack: !shellHandlesBack,
      hero: action == RefusalAction.update
          ? const VaultLogoMetal(size: 176)
          : ResultBadge(tone: presentation.tone),
      title: presentation.title,
      detail: detail ?? '',
      assurance: ScreenCopy.nothingWasSigned,
      actions: [
        ?supportRow,
        if (action != null && primary != null)
          if (presentation.homeActions)
            VaultButton(
              label: primaryLabel,
              identifier: primaryIdentifier,
              onPressed: primary,
            )
          else
            ResultAction(
              label: primaryLabel,
              identifier: primaryIdentifier,
              onPressed: primary,
            ),
        if (presentation.homeActions)
          VaultButton.plain(
            label: ScreenCopy.backToHome,
            identifier: homeIdentifier,
            onPressed: close,
          )
        else
          VaultButton.secondary(
            label: ScreenCopy.close,
            identifier: homeIdentifier,
            onPressed: close,
          ),
      ],
    );
  }

  Widget _currentBuild(BuildContext context) {
    final action = presentation.action;
    final primary = action == RefusalAction.update
        ? onUpdate ?? () => _showUpdateGuide(context)
        : onPrimary;
    return StepScaffold(
      close: true,
      closeIdentifier: closeIdentifier,
      onClose: close,
      handlesSystemBack: !shellHandlesBack,
      centered: true,
      hero: Padding(
        padding: const EdgeInsets.only(top: 56),
        child: action == RefusalAction.update
            ? const VaultLogoMetal(size: 152)
            : ResultBadge(tone: presentation.tone),
      ),
      title: presentation.title,
      subtitle: detail,
      content: [
        const UnsignedRequestNote(),
        if (presentation.showSupport && onOpenSupport != null)
          VaultListRow(
            label: ScreenCopy.detailsForSupport,
            semanticsIdentifier: VaultSemanticIds.reviewSupportDetails,
            onTap: onOpenSupport,
          )
        else if (presentation.showSupport && support != null)
          VaultDetailsRow(
            label: ScreenCopy.detailsForSupport,
            semanticsIdentifier: VaultSemanticIds.reviewSupportDetails,
            child: support!,
          ),
      ],
      actions: [
        if (action != null && primary != null)
          VaultButton(
            label: switch (action) {
              RefusalAction.lock => ScreenCopy.lockVault,
              RefusalAction.settings => ScreenCopy.refusalOpenSettings,
              RefusalAction.update => ScreenCopy.howToUpdate,
              RefusalAction.scanAgain => ScreenCopy.scanAgain,
            },
            identifier: switch (action) {
              RefusalAction.lock => VaultSemanticIds.settingsLockWallet,
              RefusalAction.settings => VaultSemanticIds.settingsEntry,
              RefusalAction.update => VaultSemanticIds.settingsOfflineUpdate,
              RefusalAction.scanAgain => VaultSemanticIds.actionRetry,
            },
            onPressed: primary,
          ),
        if (action == null || primary == null)
          VaultButton(
            label: ScreenCopy.backToHome,
            identifier: homeIdentifier,
            onPressed: close,
          )
        else
          VaultButton.plain(
            label: ScreenCopy.backToHome,
            identifier: homeIdentifier,
            onPressed: close,
          ),
      ],
    );
  }

  void _showUpdateGuide(BuildContext context) {
    Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (guideContext, _, _) => OfflineUpdateScreen(
          onDone: () => Navigator.of(guideContext).pop(),
          handlesSystemBack: true,
        ),
      ),
    );
  }
}

class UnsignedRequestNote extends StatelessWidget {
  const UnsignedRequestNote({super.key});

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
                ScreenCopy.nothingWasSigned,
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
