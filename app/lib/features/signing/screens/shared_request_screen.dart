import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../core/native/native_client.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/native/presentation_preferences_client.dart';
import '../native/signing_round_client.dart';
import '../../../core/wallet/signer_network_client.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/review/review_memo.dart';
import '../../../core/design/widgets/action_dock.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../app/storage/vault_problem_details.dart'
    show VaultSupportEnvironmentDetails;
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/qr/widgets/lazy_qr_frame_player.dart';
import '../../../core/qr/widgets/qr_frame_player.dart';
import '../review/payment_details_screen.dart';
import '../review/pq_transparent_details_screen.dart';
import '../review/pq_transparent_review.dart';
import '../review/round_details_screen.dart';
import '../review/payment_collection_review.dart';
import '../../scanning/widgets/qr_camera.dart';
import '../../../core/qr/widgets/qr_presentation_surface.dart';
import '../state/request_phase.dart' show RequestPhase;
import 'request_refusal_presentation.dart';
import '../review/review_presentation.dart';
import '../review/review_route.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../scanning/widgets/shared_scan_layout.dart';
import '../../../core/native/widgets/scan_presentation_commit.dart';
import '../../scanning/widgets/scan_completion_motion.dart';
import '../state/shared_request_controller.dart';
import '../../../core/design/widgets/slide_to_approve.dart';
import '../review/spend_review_body.dart';
import '../review/special_request_review.dart';
import '../review/spend_review_details.dart';
import '../review/signing_intent_review.dart';
import '../review/owned_move_presentation.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/balanced_text.dart';

/// The single native-owned signing flow. QR callbacks never supply a review.
class SharedRequestScreen extends StatefulWidget {
  const SharedRequestScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.onResponseDone,
    this.responsePlateKey,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.walletName,
    this.accountAvatar,
    this.isPassphraseWallet = false,
    this.cameraBuilder,
    this.presentationService,
    this.onOpenVaultSettings,
    this.connectionWarning,
    this.connectionOnline = false,
    this.onOpenApplicationSettings,
  });

  final SharedRequestController controller;
  final Future<void> Function() onExit;
  final Future<void> Function()? onResponseDone;
  final Key? responsePlateKey;
  final Widget? connectionWarning;
  final bool connectionOnline;
  final AccountDisplayName accountName;
  final String? walletName;
  final Widget? accountAvatar;
  final bool isPassphraseWallet;
  final CameraBuilder? cameraBuilder;
  final QrPresentationClient? presentationService;
  final Future<void> Function()? onOpenVaultSettings;
  final Future<void> Function()? onOpenApplicationSettings;

  @override
  State<SharedRequestScreen> createState() => _SharedRequestScreenState();
}

/// Noninteractive response chrome for the exit. The QR and its playback state
/// cannot be rebuilt here, even while the native owner is still draining.
class ResponseExitSurface extends StatelessWidget {
  const ResponseExitSurface({super.key, required this.plateBounds});

  final Rect? plateBounds;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Scaffold(
            appBar: vaultAppBar(context, title: const SizedBox.shrink()),
            bottomNavigationBar: const VaultActionDock(
              child: VaultButton(label: ScreenCopy.done, onPressed: null),
            ),
          ),
          if (plateBounds case final bounds?)
            Positioned.fromRect(
              rect: bounds,
              child: VaultQrPlate(
                size: bounds.width,
                padding: 20,
                child: const SizedBox.expand(),
              ),
            ),
        ],
      ),
    ),
  );
}

class _SharedRequestScreenState extends State<SharedRequestScreen>
    with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _approvalProgress = ValueNotifier<double>(0);
  final _platformPresentation = PlatformQrPresentationClient();
  final _lastMinuteAnnouncements = <String>{};
  final _backgroundedTimedRequests = <String>{};
  String? _contentIdentity;
  String? _responseHelpDisplayId;
  late AppLifecycleState _lifecycleState;
  final _scanCompletion = GlobalKey<RequestScanCompletionState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycleState =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    _approvalProgress.dispose();
    super.dispose();
  }

  String get _reviewWalletName =>
      widget.walletName ??
      (widget.isPassphraseWallet
          ? ScreenCopy.walletLabel
          : widget.accountName.customLabel ?? ScreenCopy.walletLabel);

  Future<void> _openPaymentDetails(
    SharedReviewReady frozen,
    SpendReview review, {
    int? moveZat,
    String? kindLabel,
  }) async {
    await _openBoundReviewPage(
      frozen,
      (onBack) => PaymentDetailsScreen(
        review: review,
        account: _reviewWalletName,
        isPassphraseWallet: widget.isPassphraseWallet,
        moveZat: moveZat,
        kindLabel: kindLabel,
        onBack: onBack,
      ),
    );
  }

  Future<void> _openSpecialReviewDetails(
    SharedReviewReady frozen,
    NativeSigningRoundReview round,
    SpecialRequestKind kind,
  ) {
    if (round.voting == null && round.members.length == 1) {
      final review = round.members.single.review.review;
      return _openPaymentDetails(
        frozen,
        review,
        moveZat: kind == SpecialRequestKind.shielding
            ? round.shieldedValueIncreaseZat
            : round.internalOutputZat,
        kindLabel: kind == SpecialRequestKind.shielding
            ? 'Shielding'
            : kind == SpecialRequestKind.saplingConsolidation
            ? ScreenCopy.move
            : 'Migration',
      );
    }
    return _openBoundReviewPage(
      frozen,
      (back) => RoundDetailsScreen(
        round: round,
        walletName: _reviewWalletName,
        isPassphraseWallet: widget.isPassphraseWallet,
        onBack: back,
      ),
    );
  }

  Future<void> _openBoundReviewPage(
    SharedReviewReady frozen,
    Widget Function(VoidCallback onBack) page,
  ) async {
    final owner = widget.controller;
    bool current() =>
        mounted &&
        identical(widget.controller, owner) &&
        identical(owner.review, frozen) &&
        owner.phase == RequestPhase.reviewing &&
        !owner.covered;
    if (!current()) return;

    final navigator = Navigator.of(context);
    final route = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (context, _, _) => ListenableBuilder(
        listenable: owner,
        builder: (context, _) => current()
            ? page(() => Navigator.of(context).pop())
            : const Scaffold(),
      ),
    );
    void retire() {
      if (current()) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (navigator.mounted && route.isActive && !current()) {
          navigator.removeRoute(route);
        }
      });
    }

    owner.addListener(retire);
    try {
      await navigator.push(route);
    } finally {
      owner.removeListener(retire);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    final controller = widget.controller;
    final operationId = controller.operationId;
    if (operationId != null && controller.hasTimedBudget) {
      if (state == AppLifecycleState.resumed) {
        if (_backgroundedTimedRequests.remove(operationId) &&
            controller.remaining > Duration.zero &&
            controller.remaining <= const Duration(minutes: 1)) {
          _lastMinuteAnnouncements.add(operationId);
        }
      } else {
        _backgroundedTimedRequests.add(operationId);
      }
    }
    if (mounted) setState(() {});
  }

  bool _claimLastMinuteAnnouncement(SharedRequestController controller) {
    final operationId = controller.operationId;
    return _lifecycleState == AppLifecycleState.resumed &&
        operationId != null &&
        controller.phase == RequestPhase.reviewing &&
        controller.hasTimedBudget &&
        controller.remaining > Duration.zero &&
        controller.remaining <= const Duration(minutes: 1) &&
        _lastMinuteAnnouncements.add(operationId);
  }

  void _approve(String operationId, SharedReviewReady frozen) {
    final controller = widget.controller;
    if (_scanCompletion.currentState?.approvalReady == true &&
        controller.operationId == operationId &&
        identical(controller.review, frozen) &&
        controller.canApprove) {
      unawaited(controller.approve());
    }
  }

  void _cameraResult(
    String operationId,
    String handle,
    Map<String, dynamic> result,
  ) {
    // Only sharedSpendEvent can advance the native preflight/review. The
    // preview channel remains a failure signal, never signing authority.
    widget.controller.acceptSelectedCameraResult(operationId, handle, result);
  }

  Widget _camera(String id, String handle) {
    void onResult(Map<String, dynamic> result) =>
        _cameraResult(id, handle, result);
    return QrCameraSurface(
      handle: handle,
      onResult: onResult,
      builder: widget.cameraBuilder,
    );
  }

  Widget? _remainingRoundClose(
    SharedRequestController controller, {
    String label = ScreenCopy.closeRequest,
  }) => controller.remainingRoundExitFence == null
      ? null
      : VaultCloseButton(
          padding: const EdgeInsets.only(right: 16),
          label: label,
          identifier: VaultSemanticIds.actionClose,
          onPressed: () => unawaited(widget.onExit()),
        );

  Widget _scanPage(
    SharedRequestController controller,
    String? id,
    String? handle, {
    ScanCompletionVisual? visual,
  }) {
    final receiving = handle != null && id != null;
    final nativeVerifying = controller.phase == RequestPhase.verifying;
    final completing = visual?.received ?? false;
    final verifying = visual?.verifyingOverlay ?? nativeVerifying;
    final roundLabel = _visibleRoundLabel(controller);
    final pending = controller.busy || receiving || completing;
    final refusal =
        controller.message == SharedRequestController.unsupportedAddressMessage;
    final experimentalFeatureOff =
        controller.message ==
        SharedRequestController.oneTimeAddressVerificationDisabledMessage;
    final cameraNotice = controller.message;
    final cameraSettings =
        cameraNotice?.code == ControllerMessageCode.cameraPermissionRequired;
    if (!pending &&
        cameraNotice != null &&
        isScanPermissionNotice(cameraNotice.code)) {
      final roundClose = controller.remainingRoundExitFence != null;
      return _ReviewPhaseSemantics(
        phase: controller.phase,
        ownsScreenIdentifier: false,
        child: SharedScanPresentation(
          connectionOnline: widget.connectionOnline,
          permissionRequired: true,
          requestViewfinder: true,
          cameraDenied: cameraSettings,
          title: ScreenCopy.scanRequest,
          message: controllerMessageText(cameraNotice),
          camera: const SizedBox.shrink(),
          onCancel: widget.onExit,
          cancelLabel: roundClose || controller.phase == RequestPhase.scanning
              ? ScreenCopy.cancelScan
              : ScreenCopy.cancelRequest,
          cancelIdentifier: roundClose
              ? VaultSemanticIds.actionClose
              : VaultSemanticIds.requestCancel,
          bottomNavigationBar: cameraSettings
              ? widget.onOpenApplicationSettings == null
                    ? null
                    : ScanPermissionAction(
                        label: ScreenCopy.openSettings,
                        identifier: VaultSemanticIds.actionOpenSettings,
                        onPressed: widget.onOpenApplicationSettings,
                      )
              : controller.canStart
              ? ScanPermissionAction(
                  label: ScreenCopy.tryAgain,
                  identifier: VaultSemanticIds.actionRetry,
                  onPressed: controller.start,
                )
              : null,
        ),
      );
    }
    final estimate = controller.expectedFragments == 0
        ? null
        : (controller.uniqueFragments / controller.expectedFragments).clamp(
            0.0,
            0.95,
          );
    final scanMessage = verifying
        ? ScreenCopy.checkingRequest
        : completing || nativeVerifying
        ? ScreenCopy.receivingRequest(100)
        : controller.phase == RequestPhase.permission
        ? ScreenCopy.allowCameraAccess
        : estimate == null
        ? ScreenCopy.pointCameraAtRequest
        : ScreenCopy.receivingRequest((estimate * 100).floor());
    if (pending) {
      return _ReviewPhaseSemantics(
        phase: completing ? RequestPhase.verifying : controller.phase,
        sharesKeys: controller.sharesPublicKeys,
        ownsScreenIdentifier: false,
        child: SharedScanPresentation(
          connectionOnline: widget.connectionOnline,
          requestViewfinder: true,
          permissionPending: controller.phase == RequestPhase.permission,
          key: ValueKey(visual?.owner ?? id),
          camera: receiving && !nativeVerifying && !completing
              ? _camera(id, handle)
              : const ColoredBox(color: Colors.black),
          completionVisual: visual,
          message: scanMessage,
          contextLabel: roundLabel,
          progress: completing || nativeVerifying ? 1 : estimate,
          fragmentCounts: estimate == null
              ? null
              : (
                  received: controller.uniqueFragments,
                  expected: controller.expectedFragments,
                ),
          verifying: verifying,
          mutedCorners: nativeVerifying || completing,
          progressStrokeWidth: visual?.strokeWidth ?? 4,
          onProgressComplete: visual == null
              ? null
              : () {
                  final owner = visual.owner;
                  if (owner == null ||
                      controller.covered ||
                      controller.operationId != owner.$1 ||
                      (controller.phase != RequestPhase.verifying &&
                          controller.phase != RequestPhase.reviewing) ||
                      (controller.stableScanHandle != null &&
                          controller.stableScanHandle != owner.$2)) {
                    return;
                  }
                  visual.onProgressComplete();
                },
          cancelLabel: controller.phase == RequestPhase.reviewing
              ? ScreenCopy.cancelRequest
              : ScreenCopy.cancelScan,
          cancelIdentifier: controller.remainingRoundExitFence != null
              ? VaultSemanticIds.actionClose
              : VaultSemanticIds.requestCancel,
          onCancel: widget.onExit,
        ),
      );
    }
    final status = _requestStatusPresentation(controller, refusal: refusal);
    final beforeApproval =
        controller.phase == RequestPhase.idle &&
        controller.approvalAttempt == 0 &&
        (controller.visibleRoundIndex ?? 0) == 0 &&
        !controller.hasUnconfirmedResponse &&
        !controller.signedResponseExpired;
    final refusalPresentation = beforeApproval
        ? requestRefusalPresentation(
            controller.message,
            walletName: widget.walletName,
            walletNetwork: kSignerNetwork,
            ios: Theme.of(context).platform == TargetPlatform.iOS,
          )
        : null;
    if (refusalPresentation != null) {
      final action = switch (refusalPresentation.action) {
        RefusalAction.settings => widget.onOpenVaultSettings,
        RefusalAction.scanAgain
            when controller.canStart && !_needsNewPreparation(controller) =>
          controller.start,
        _ => null,
      };
      return _ReviewPhaseSemantics(
        phase: controller.phase,
        child: RequestRefusalPage(
          presentation: refusalPresentation,
          detail:
              refusalPresentation.detail ?? _requestStatusMessage(controller),
          close: widget.onExit,
          exitIdentifier: VaultSemanticIds.actionCloseRequest,
          closeIdentifier: VaultSemanticIds.requestCancel,
          shellHandlesBack: true,
          onPrimary: action,
        ),
      );
    }

    if (controller.message != null && !experimentalFeatureOff) {
      final support = _requestStatusShowsSupport(controller)
          ? _supportDetails(controller)
          : null;
      final canRetry = controller.canStart && !_needsNewPreparation(controller);
      final close = VaultResultAction(
        label: ScreenCopy.close,
        identifier: VaultSemanticIds.actionCloseRequest,
        onPressed: widget.onExit,
      );
      return _ReviewPhaseSemantics(
        phase: controller.phase,
        child: VaultResult(
          variant: controller.hasCleanupFault
              ? VaultResultVariant.recoveryBlocked
              : canRetry
              ? VaultResultVariant.retry
              : VaultResultVariant.closeOnly,
          title: status.title,
          detail: _requestStatusMessage(controller) ?? '',
          onClose: () => unawaited(widget.onExit()),
          handlesSystemBack: false,
          supportDetails: support,
          primaryAction: canRetry
              ? VaultResultAction(
                  label:
                      controller.message ==
                          SharedRequestController.expiredMessage
                      ? ScreenCopy.scanNewRequest
                      : ScreenCopy.tryAgain,
                  identifier:
                      controller.message ==
                          SharedRequestController.expiredMessage
                      ? VaultSemanticIds.actionScanNewRequest
                      : VaultSemanticIds.actionRetry,
                  onPressed: controller.start,
                )
              : close,
          secondaryActions: [if (canRetry) close],
        ),
      );
    }

    return _ReviewPhaseSemantics(
      phase: controller.phase,
      child: Scaffold(
        appBar: vaultAppBar(
          context,
          leadingWidth: 68,
          leadingPadding: const EdgeInsets.symmetric(horizontal: 10),
          title: const Text(ScreenCopy.scanRequest),
          trailing:
              _remainingRoundClose(controller, label: ScreenCopy.cancelScan) ??
              VaultCloseButton(
                padding: const EdgeInsets.only(right: 16),
                label: controller.phase == RequestPhase.scanning
                    ? ScreenCopy.cancelScan
                    : ScreenCopy.cancelRequest,
                identifier: VaultSemanticIds.requestCancel,
                onPressed: () => unawaited(widget.onExit()),
              ),
        ),
        body: SafeArea(
          child: VaultPage(
            horizontalInset: 16,
            child: VaultStatusPanel(
              icon: status.icon,
              title: status.title,
              message: _requestStatusMessage(controller),
              centerContent: true,
              primary: const SizedBox.shrink(),
              supportDetails: _supportDetails(controller),
              supplement: experimentalFeatureOff
                  ? const VaultSurface(
                      child: VaultRequestFactRow(
                        label: ScreenCopy.verificationSetting,
                        value: ScreenCopy.settingOff,
                      ),
                    )
                  : null,
            ),
          ),
        ),
        bottomNavigationBar: VaultActionDock(
          child: Column(
            spacing: VaultSpacing.xs,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (experimentalFeatureOff && widget.onOpenVaultSettings != null)
                VaultButton(
                  label: ScreenCopy.openVaultSettings,
                  semanticsIdentifier: VaultSemanticIds.settingsEntry,
                  onPressed: widget.onOpenVaultSettings,
                ),
              if (controller.canStart && !_needsNewPreparation(controller))
                VaultButton(
                  label:
                      controller.message ==
                          SharedRequestController.expiredMessage
                      ? ScreenCopy.scanNewRequest
                      : ScreenCopy.tryAgain,
                  onPressed: controller.start,
                  semanticsIdentifier:
                      controller.message ==
                          SharedRequestController.expiredMessage
                      ? VaultSemanticIds.actionScanNewRequest
                      : VaultSemanticIds.actionRetry,
                ),
              VaultButton(
                label: ScreenCopy.closeRequest,
                semanticsIdentifier: VaultSemanticIds.actionCloseRequest,
                kind:
                    _needsNewPreparation(controller) &&
                        !(experimentalFeatureOff &&
                            widget.onOpenVaultSettings != null)
                    ? VaultButtonKind.primary
                    : VaultButtonKind.secondary,
                onPressed: widget.onExit,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _qrUnavailable(
    String operationId,
    String displayId,
    ResponseFailureBoundary boundary,
    NativeFailure failure,
  ) {
    if (widget.controller.operationId != operationId ||
        widget.controller.response?.displayId != displayId) {
      return;
    }
    unawaited(
      widget.controller.responsePresentationUnavailable(
        operationId: operationId,
        displayId: displayId,
        boundary: boundary,
        failure: failure,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      if (controller.covered) {
        return const Scaffold(
          body: Center(child: Text(ScreenCopy.requestHidden)),
        );
      }
      final frozen = controller.review;
      final roundReady = frozen is SharedRoundReviewReady ? frozen : null;
      final roundReview = roundReady?.review;
      final votingRound = roundReview?.voting;
      final pqTransparent = roundReview?.pqTransparent;
      final pqKeys = roundReview?.pqKeys;
      final singleRoundReview = switch (roundReview) {
        final value? when value.isPayment && value.members.length == 1 =>
          value.members.single.review.review,
        _ => null,
      };
      final singleSendRoundDetails =
          roundReview != null && isSingleSendRoundDetailsReview(roundReview);
      final fidelitySinglePayment =
          singleSendRoundDetails &&
          singleRoundReview!.paymentDestinations.length == 1 &&
          (singleRoundReview.paymentDestinations.single.role ==
                  SpendOutputRole.externalPayment ||
              (singleRoundReview.hasSaplingSpends &&
                  singleRoundReview.paymentDestinations.single.pool ==
                      SpendPool.transparent));
      final collection =
          roundReview?.isPayment == true &&
              reviewProvesOwnedDestinations(
                roundReview!.members.map((member) => member.review.review),
              )
          ? null
          : CollectionReviewKind.fromRound(roundReview);
      final specialReview = SpecialRequestKind.fromRound(roundReview);
      final fidelityReview =
          fidelitySinglePayment || collection != null || specialReview != null;
      final designedReview =
          specialReview != null ||
          (fidelitySinglePayment &&
              !singleRoundReview.paymentDestinations.any(
                (output) => output.memo?.kind == ReviewMemoKind.arbitrary,
              )) ||
          collection != null;
      final response = controller.response;
      final source = controller.responseSource;
      final id = controller.operationId;
      final handle = controller.scanHandle;
      final showingResponse = response != null && source != null;
      if (!showingResponse) {
        _responseHelpDisplayId = null;
      }
      final addedReviewDesign =
          !showingResponse &&
          specialReview == null &&
          (pqTransparent != null ||
              pqKeys != null ||
              roundReview?.isPayment == true);
      final familyReview = fidelityReview || addedReviewDesign;
      final currentPresentation =
          !showingResponse && !(designedReview || addedReviewDesign);
      final responseTimeLeft = controller.hasTimedResponseDeadline
          ? controller.responseRemaining
          : null;
      final responseHelpOpen =
          response != null && _responseHelpDisplayId == response.displayId;
      void openResponseHelp() {
        if (response == null || _responseHelpDisplayId == response.displayId) {
          return;
        }
        setState(() => _responseHelpDisplayId = response.displayId);
        controller.advanceResponseQrDensity();
      }

      final showingReview = frozen != null && response == null;
      final roundLabel = _visibleRoundLabel(controller);
      final presentationReview = singleRoundReview;
      final migrationOutput = presentationReview?.orchardToIronwoodOutput;
      final roundShielding = roundReview?.allMembersShielding ?? false;
      final shielding = roundShielding || (pqTransparent?.isShielding ?? false);
      final batchRound =
          roundReview?.isPayment == true && roundReview!.members.length > 1;
      final internalMove =
          pqTransparent?.isMove ?? roundReview?.allMembersInternalMove ?? false;
      final linkedInternalMove =
          roundReview?.isPayment == true &&
          roundReview!.intermediates.isNotEmpty &&
          roundReview.members.every(
            (member) => member.review.review.paymentDestinations.every(
              (output) => roundReview.isIntermediateOutput(
                member.globalOrdinal,
                output,
              ),
            ),
          );
      final privateRoundTransfer =
          roundReview != null &&
          roundReview.roundCount > 1 &&
          (migrationOutput != null || internalMove);
      final authorizing = controller.phase == RequestPhase.authorizing;
      final responseAmount =
          votingRound?.delegatedAmountZat ??
          pqTransparent?.amountZat ??
          (roundReview?.isPayment == true
              ? roundShielding
                    ? roundReview!.shieldedValueIncreaseZat
                    : internalMove || linkedInternalMove
                    ? roundReview!.internalOutputZat
                    : roundReview!.paymentOutputZat
              : null) ??
          0;
      final approvalAmount = formatReviewZecAmount(responseAmount);
      final approvalAction = pqKeys != null
          ? ScreenCopy.sharePublicKeysVerb
          : votingRound != null
          ? ScreenCopy.delegateAmountVerb(approvalAmount)
          : shielding
          ? ScreenCopy.protectAmountVerb(approvalAmount)
          : privateRoundTransfer
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : migrationOutput != null
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : batchRound && !roundReview.hasPaymentRecipient
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : internalMove ||
                (presentationReview != null &&
                    presentationReview.paymentDestinations.isEmpty)
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : ScreenCopy.sendAmountVerb(approvalAmount);
      final pendingDescription = pqKeys != null
          ? null
          : votingRound != null
          ? ScreenCopy.approvingAmount(
              ScreenCopy.votingPower.toLowerCase(),
              approvalAmount,
            )
          : shielding ||
                privateRoundTransfer ||
                migrationOutput != null ||
                internalMove
          ? ScreenCopy.approvingAmount(
              shielding ? ScreenCopy.shieldVerb : ScreenCopy.moveFundsVerb,
              approvalAmount,
            )
          : batchRound && !roundReview.hasPaymentRecipient
          ? ScreenCopy.approvingTransactions(roundReview.members.length)
          : ScreenCopy.approvingPayment(
              approvalAmount,
              (batchRound
                  ? roundReview.members.fold<int>(
                      0,
                      (sum, member) =>
                          sum + member.review.review.paymentDestinations.length,
                    )
                  : pqTransparent?.payments.length ??
                        presentationReview?.paymentDestinations.length ??
                        1),
            );
      final contentIdentity = showingReview
          ? 'review:${frozen.binding.reviewHash}'
          : '${controller.phase.name}:${response?.displayId ?? handle ?? ''}';

      Widget responseInstructionLabel() => BalancedText(
        ScreenCopy.responseInstruction,
        textAlign: TextAlign.center,
        style: context.type.body.copyWith(color: context.secondaryText),
      );

      Widget transition(Widget Function(bool) contentBuilder) =>
          RequestScanCompletion(
            key: _scanCompletion,
            operationId: id,
            scanHandle: controller.stableScanHandle,
            phase: controller.phase,
            reviewIdentity: showingReview ? frozen : null,
            scanBuilder: (visual) =>
                _scanPage(controller, id, handle, visual: visual),
            contentBuilder: contentBuilder,
          );
      if (!showingReview && !showingResponse) {
        return transition((_) => _scanPage(controller, id, handle));
      }

      final pageTitle = showingReview
          ? specialReview != null
                ? specialReview.title
                : pqKeys != null
                ? ScreenCopy.sharePublicKeys
                : pqTransparent != null
                ? (!pqTransparent.isMove
                      ? ScreenCopy.sendFromQuantumStorage
                      : pqTransparent.isMoveOut
                      ? ScreenCopy.withdrawFromQuantumStorage
                      : ScreenCopy.moveToQuantumStorage)
                : collection != null
                ? collection.title(roundReview!)
                : votingRound != null
                ? (roundReview!.roundIndex > 0
                      ? ScreenCopy.continueVotingDelegation
                      : ScreenCopy.delegateVotingPower)
                : shielding
                ? ScreenCopy.reviewShielding
                : batchRound
                ? ScreenCopy.reviewTransactions
                : privateRoundTransfer
                ? ScreenCopy.reviewTransfer
                : internalMove && migrationOutput == null
                ? ScreenCopy.reviewInternalMove
                : (migrationOutput == null
                      ? ScreenCopy.reviewPayment
                      : ScreenCopy.reviewMigration)
          : ScreenCopy.scanRequest;
      return transition((presentationReady) {
        if (contentIdentity != _contentIdentity) {
          _contentIdentity = contentIdentity;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
          });
        }

        return ScanPresentationCommit(
          binding:
              showingReview &&
                  presentationReady &&
                  controller.presentationPending
              ? frozen
              : null,
          onRendered: () => controller.acknowledgeRenderedReview(frozen!),
          child: ReviewMotion(
            progress: _approvalProgress,
            child: Scaffold(
              appBar: vaultAppBar(
                context,
                leadingWidth: currentPresentation ? 68 : 58,
                leadingPadding: currentPresentation
                    ? const EdgeInsets.symmetric(horizontal: 10)
                    : const EdgeInsets.only(left: 10),
                title: currentPresentation && (showingResponse || familyReview)
                    ? const SizedBox.shrink()
                    : Text(
                        showingResponse ? ScreenCopy.scanResponse : pageTitle,
                      ),
                leading: showingReview && familyReview
                    ? VaultCloseButton(
                        padding: EdgeInsets.zero,
                        label: ScreenCopy.cancelRequest,
                        identifier: VaultSemanticIds.requestCancel,
                        onPressed: () => unawaited(widget.onExit()),
                      )
                    : null,
                trailing: showingResponse || familyReview
                    ? null
                    : VaultCloseButton(
                        padding: EdgeInsets.only(
                          right: currentPresentation ? 16 : 10,
                        ),
                        label: ScreenCopy.cancelRequest,
                        identifier: VaultSemanticIds.requestCancel,
                        onPressed: () => unawaited(widget.onExit()),
                      ),
              ),
              body: AnimatedOpacity(
                duration: showingReview && !VaultMotion.reduced(context)
                    ? VaultMotion.feedback
                    : Duration.zero,
                opacity: authorizing ? .55 : 1,
                child: AbsorbPointer(
                  absorbing: controller.presentationPending,
                  child: _ReviewPhaseSemantics(
                    phase: controller.phase,
                    sharesKeys: pqKeys != null,
                    child: SafeArea(
                      child: LayoutBuilder(
                        builder: (context, bounds) {
                          final inset = showingResponse
                              ? 24.0
                              : currentPresentation
                              ? 16.0
                              : VaultSpacing.pageInset(
                                  MediaQuery.sizeOf(context).width,
                                );
                          final contentPadding = EdgeInsets.fromLTRB(
                            inset,
                            showingResponse ||
                                    (showingReview &&
                                        roundLabel != null &&
                                        votingRound == null)
                                ? 8
                                : showingReview && familyReview
                                ? currentPresentation
                                      ? 6
                                      : 16
                                : 20,
                            inset,
                            showingResponse
                                ? 8
                                : showingReview
                                ? 40
                                : 20,
                          );
                          const responseMaxSide = 327.0;
                          Widget? responseHeading;
                          if (showingResponse) {
                            final responseLabel =
                                votingRound != null && roundReview != null
                                ? ScreenCopy.voteResponseStep(
                                    roundReview.roundIndex + 1,
                                    roundReview.roundCount,
                                  )
                                : controller.sharesPublicKeys
                                ? ScreenCopy.shared
                                : _signedResponseLabel(controller);
                            final labelStyle = context.type.headline.copyWith(
                              fontWeight: MediaQuery.boldTextOf(context)
                                  ? FontWeight.bold
                                  : FontWeight.w600,
                              color: context.colors.ok,
                            );
                            responseHeading = Column(
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    ExcludeSemantics(
                                      child: Icon(
                                        VaultIcons.okFill,
                                        size: 24,
                                        color: context.colors.ok,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: BalancedText(
                                        responseLabel,
                                        textAlign: TextAlign.center,
                                        style: labelStyle,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                              ],
                            );
                          }
                          return Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    !currentPresentation &&
                                        (familyReview || showingResponse)
                                    ? double.infinity
                                    : VaultSizing.contentWidth,
                              ),
                              child: ScrollAffordance(
                                controller: _scroll,
                                fadeEnabled: showingReview,
                                builder: (scroll) => SingleChildScrollView(
                                  key: const ValueKey('shared-request-scroll'),
                                  controller: scroll,
                                  padding: contentPadding,
                                  child: Container(
                                    alignment: showingResponse
                                        ? Alignment.topCenter
                                        : null,
                                    constraints: BoxConstraints(
                                      minHeight:
                                          (bounds.maxHeight -
                                                  contentPadding.vertical)
                                              .clamp(0.0, double.infinity),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      mainAxisAlignment:
                                          MainAxisAlignment.start,
                                      children: [
                                        if (showingResponse)
                                          _ResponseQrContent(
                                            availableHeight:
                                                bounds.maxHeight -
                                                contentPadding.vertical,
                                            controlsHeight:
                                                QrHelpPlayback.extentFor(
                                                  context,
                                                  bounds.maxWidth - inset * 2,
                                                ),
                                            fitDetails:
                                                responseTimeLeft != null &&
                                                roundReview
                                                        ?.disclosesSaplingViewing ==
                                                    true &&
                                                MediaQuery.textScalerOf(context)
                                                        .scale(16) <=
                                                    20,
                                            heading: responseHeading!,
                                            qr: QrPresentationSurface(
                                              boostBrightness: true,
                                              key: ValueKey(response.displayId),
                                              service:
                                                  widget.presentationService ??
                                                  _platformPresentation,
                                              id: response.displayId,
                                              onUnavailable: (failure) =>
                                                  _qrUnavailable(
                                                    response.id,
                                                    response.displayId,
                                                    ResponseFailureBoundary
                                                        .presentationLease,
                                                    failure,
                                                  ),
                                              preparing: LazyQrFramePlayer(
                                                helpOpen: responseHelpOpen,
                                                onHelp: openResponseHelp,
                                                source: source,

                                                label: pqKeys != null
                                                    ? ScreenCopy.responseQr
                                                    : ScreenCopy
                                                          .signedResponseQr,
                                                maximumFrameCount:
                                                    response.isSigningRound
                                                    ? 128
                                                    : 12,
                                                frameInterval: Duration(
                                                  milliseconds:
                                                      response.isSigningRound
                                                      ? 167
                                                      : 500,
                                                ),
                                                maxSide: responseMaxSide,
                                                platePadding: 16,
                                                preparing: true,
                                                semanticsIdentifierForPosition:
                                                    VaultSemanticIds
                                                        .qrResponseFrame,
                                                onUnavailable: (failure) =>
                                                    _qrUnavailable(
                                                      response.id,
                                                      response.displayId,
                                                      ResponseFailureBoundary
                                                          .responseFrame,
                                                      failure,
                                                    ),
                                              ),
                                              child: LazyQrFramePlayer(
                                                helpOpen: responseHelpOpen,
                                                onHelp: openResponseHelp,
                                                plateKey:
                                                    widget.responsePlateKey,
                                                source: source,

                                                maxSide: responseMaxSide,
                                                platePadding: 16,
                                                label: pqKeys != null
                                                    ? ScreenCopy.responseQr
                                                    : ScreenCopy
                                                          .signedResponseQr,
                                                maximumFrameCount:
                                                    response.isSigningRound
                                                    ? 128
                                                    : 12,
                                                frameInterval: Duration(
                                                  milliseconds:
                                                      response.isSigningRound
                                                      ? 167
                                                      : 500,
                                                ),
                                                semanticsIdentifierForPosition:
                                                    VaultSemanticIds
                                                        .qrResponseFrame,
                                                onUnavailable: (failure) =>
                                                    _qrUnavailable(
                                                      response.id,
                                                      response.displayId,
                                                      ResponseFailureBoundary
                                                          .responseFrame,
                                                      failure,
                                                    ),
                                              ),
                                            ),
                                            details: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                const SizedBox(height: 8),
                                                responseInstructionLabel(),
                                                if (responseTimeLeft !=
                                                    null) ...[
                                                  const SizedBox(height: 12),
                                                  Center(
                                                    child: ResponseQrTimeLeft(
                                                      remaining:
                                                          responseTimeLeft,
                                                    ),
                                                  ),
                                                ],
                                                if (roundReview
                                                        ?.disclosesSaplingViewing ==
                                                    true) ...[
                                                  const SizedBox(height: 12),
                                                  const Note(
                                                    ScreenCopy
                                                        .saplingResponseViewingWarning,
                                                    tone: NoteTone.warn,
                                                  ),
                                                ],
                                              ],
                                            ),
                                          )
                                        else if (showingReview) ...[
                                          if (currentPresentation &&
                                              familyReview) ...[
                                            Semantics(
                                              header: true,
                                              child: Text(
                                                pageTitle,
                                                textAlign: TextAlign.center,
                                                style: context.type.title,
                                              ),
                                            ),
                                            const SizedBox(height: 12),
                                          ],
                                          if (votingRound != null &&
                                              roundReview != null) ...[
                                            BalancedText(
                                              'Voting power · Round ${roundReview.roundIndex + 1} of ${roundReview.roundCount}',
                                              textAlign: TextAlign.center,
                                              style: context.type.footnote
                                                  .copyWith(
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                            ),
                                            const SizedBox(height: 8),
                                          ],
                                          if (roundLabel != null &&
                                              votingRound == null) ...[
                                            BalancedText(
                                              roundLabel,
                                              key: const ValueKey(
                                                'review-request-subtitle',
                                              ),
                                              textAlign: TextAlign.center,
                                              style: context.type.headline
                                                  .copyWith(
                                                    fontWeight:
                                                        MediaQuery.boldTextOf(
                                                          context,
                                                        )
                                                        ? FontWeight.bold
                                                        : FontWeight.w600,
                                                    color: context.colors.ink,
                                                  ),
                                            ),
                                            const SizedBox(height: 12),
                                          ],
                                          if (controller.hasTimedBudget &&
                                              controller.remaining <=
                                                  const Duration(
                                                    minutes: 1,
                                                  )) ...[
                                            if (_claimLastMinuteAnnouncement(
                                              controller,
                                            ))
                                              Semantics(
                                                key: ValueKey(
                                                  'review-last-minute-${controller.operationId}',
                                                ),
                                                container: true,
                                                liveRegion: true,
                                                label: ScreenCopy
                                                    .reviewOneMinuteAnnouncement,
                                                child: const SizedBox.shrink(),
                                              ),
                                            _PhaseTime(
                                              label: ScreenCopy.reviewClosesIn,
                                              remaining: controller.remaining,
                                            ),
                                            SizedBox(
                                              height: fidelitySinglePayment
                                                  ? 8
                                                  : 16,
                                            ),
                                          ],
                                          if (specialReview != null)
                                            SpecialRequestReview(
                                              isPassphraseWallet:
                                                  widget.isPassphraseWallet,
                                              connectionWarning:
                                                  widget.connectionWarning,
                                              kind: specialReview,
                                              round: roundReview!,
                                              walletName: _reviewWalletName,
                                              accountAvatar:
                                                  widget.accountAvatar,
                                              openDetails: () => unawaited(
                                                _openSpecialReviewDetails(
                                                  frozen,
                                                  roundReview,
                                                  specialReview,
                                                ),
                                              ),
                                            )
                                          else if (pqTransparent != null)
                                            PqTransparentReview(
                                              review: pqTransparent,
                                              isPassphraseWallet:
                                                  widget.isPassphraseWallet,
                                              connectionWarning:
                                                  widget.connectionWarning,
                                              onOpenDetails: () => unawaited(
                                                _openBoundReviewPage(
                                                  frozen,
                                                  (
                                                    back,
                                                  ) => PqTransparentDetailsScreen(
                                                    review: pqTransparent,
                                                    walletName:
                                                        _reviewWalletName,
                                                    isPassphraseWallet: widget
                                                        .isPassphraseWallet,
                                                    onBack: back,
                                                  ),
                                                ),
                                              ),
                                            )
                                          else if (pqKeys != null)
                                            PqKeysReview(
                                              review: pqKeys,
                                              walletName: _reviewWalletName,
                                              isPassphraseWallet:
                                                  widget.isPassphraseWallet,
                                              connectionWarning:
                                                  widget.connectionWarning,
                                            )
                                          else if (collection != null)
                                            PaymentCollectionReview(
                                              accountName: widget.accountName,
                                              walletName: _reviewWalletName,
                                              isPassphraseWallet:
                                                  widget.isPassphraseWallet,
                                              connectionWarning:
                                                  widget.connectionWarning,
                                              round: roundReview!,
                                              kind: collection,
                                              openPage: (page) => unawaited(
                                                _openBoundReviewPage(
                                                  frozen,
                                                  page,
                                                ),
                                              ),
                                              openDetails: () {
                                                if (collection ==
                                                    CollectionReviewKind
                                                        .payments) {
                                                  unawaited(
                                                    _openPaymentDetails(
                                                      frozen,
                                                      singleRoundReview!,
                                                    ),
                                                  );
                                                } else {
                                                  unawaited(
                                                    _openBoundReviewPage(
                                                      frozen,
                                                      (
                                                        back,
                                                      ) => RoundDetailsScreen(
                                                        round: roundReview,
                                                        walletName:
                                                            _reviewWalletName,
                                                        isPassphraseWallet: widget
                                                            .isPassphraseWallet,
                                                        fromBatchSummary: true,
                                                        onBack: back,
                                                      ),
                                                    ),
                                                  );
                                                }
                                              },
                                            )
                                          else
                                            KeyedSubtree(
                                              key: const ValueKey(
                                                'shared-bound-review',
                                              ),
                                              child: SigningIntentReview(
                                                connectionWarning:
                                                    widget.connectionWarning,
                                                key: ValueKey(contentIdentity),
                                                isPassphraseWallet:
                                                    widget.isPassphraseWallet,
                                                amountZat: responseAmount,
                                                action: votingRound != null
                                                    ? ScreenCopy.youDelegate
                                                    : shielding
                                                    ? ScreenCopy.youShield
                                                    : (internalMove ||
                                                          migrationOutput !=
                                                              null ||
                                                          privateRoundTransfer ||
                                                          (batchRound &&
                                                              !roundReview
                                                                  .hasPaymentRecipient))
                                                    ? ScreenCopy.youMove
                                                    : ScreenCopy.youSend,
                                                accountName: widget.accountName,
                                                roundReview: roundReview,
                                                detailsIncludeAccount: false,
                                                walletName:
                                                    widget.walletName ??
                                                    widget
                                                        .accountName
                                                        .signingLabel,
                                                onOpenDetails: (contents) => unawaited(
                                                  roundReview.members.length ==
                                                              1 &&
                                                          roundReview
                                                              .intermediates
                                                              .isEmpty
                                                      ? _openPaymentDetails(
                                                          frozen,
                                                          roundReview
                                                              .members
                                                              .single
                                                              .review
                                                              .review,
                                                          moveZat:
                                                              roundReview
                                                                  .allMembersInternalMove
                                                              ? roundReview
                                                                    .internalOutputZat
                                                              : null,
                                                          kindLabel:
                                                              roundReview
                                                                  .allMembersInternalMove
                                                              ? ScreenCopy.move
                                                              : null,
                                                        )
                                                      : _openBoundReviewPage(
                                                          frozen,
                                                          (
                                                            back,
                                                          ) => RoundDetailsScreen(
                                                            round: roundReview,
                                                            walletName:
                                                                _reviewWalletName,
                                                            isPassphraseWallet:
                                                                widget
                                                                    .isPassphraseWallet,
                                                            onBack: back,
                                                          ),
                                                        ),
                                                ),
                                                detailsContent:
                                                    singleSendRoundDetails
                                                    ? SpendReviewDetails(
                                                        isPassphraseWallet: widget
                                                            .isPassphraseWallet,
                                                        review:
                                                            singleRoundReview!,
                                                        outputs:
                                                            verifiedSpendOutputs(
                                                              singleRoundReview,
                                                              widget
                                                                  .accountName,
                                                              walletName:
                                                                  _reviewWalletName,
                                                            ),
                                                        walletName:
                                                            _reviewWalletName,
                                                      )
                                                    : SigningRoundReviewBody(
                                                        isPassphraseWallet: widget
                                                            .isPassphraseWallet,
                                                        review: roundReview!,
                                                        accountName:
                                                            widget.accountName,
                                                        walletName:
                                                            _reviewWalletName,
                                                        showSigningAccount:
                                                            true,
                                                        detailsSemanticsIdentifier:
                                                            votingRound == null
                                                            ? VaultSemanticIds
                                                                  .reviewTransactionDetails
                                                            : VaultSemanticIds
                                                                  .reviewDelegationDetails,
                                                      ),
                                              ),
                                            ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              bottomNavigationBar: showingResponse
                  ? Dock(
                      children: [
                        if (controller.responseHasNextRound) ...[
                          foundation.VaultButton(
                            label: votingRound != null
                                ? ScreenCopy.signNextRound
                                : ScreenCopy.scanNextRequest,
                            identifier: VaultSemanticIds.actionScanNextRequest,
                            onPressed: widget.onResponseDone ?? widget.onExit,
                          ),
                          foundation.VaultButton.secondary(
                            label: ScreenCopy.done,
                            identifier: VaultSemanticIds.actionClose,
                            onPressed: widget.onExit,
                          ),
                        ] else
                          foundation.VaultButton(
                            label: ScreenCopy.done,
                            identifier: VaultSemanticIds.responseDone,
                            onPressed: widget.onResponseDone ?? widget.onExit,
                          ),
                      ],
                    )
                  : showingReview && id != null
                  ? ReviewApprovalDock(
                      showCancel: false,
                      binding:
                          '$id:${frozen.binding.toChannelValue().values.join(':')}:${controller.approvalAttempt}',
                      enabled: presentationReady && controller.canApprove,
                      progressLabel: !authorizing
                          ? null
                          : pqKeys != null
                          ? ScreenCopy.sharingPublicKeys
                          : ScreenCopy.signingRequest,
                      progressDescription: authorizing
                          ? pendingDescription
                          : null,
                      label: ScreenCopy.slideTo(approvalAction),
                      presentationLabel: pqKeys != null
                          ? ScreenCopy.slideToShare
                          : familyReview
                          ? ScreenCopy.slideToSign
                          : null,
                      foundationAppearance: familyReview,
                      currentReviewAppearance:
                          familyReview && currentPresentation,
                      compactLabel:
                          approvalAction.startsWith(ScreenCopy.sendVerbPrefix)
                          ? ScreenCopy.slideTo(approvalAction)
                          : ScreenCopy.capitalizedAction(approvalAction),
                      onProgressChanged: (value) {
                        if (mounted) _approvalProgress.value = value;
                      },
                      onCompleted: () => _approve(id, frozen),
                      onCancel: () => unawaited(widget.onExit()),
                      approvalSemanticsIdentifier:
                          VaultSemanticIds.reviewApprove,
                      cancelSemanticsIdentifier: VaultSemanticIds.requestCancel,
                    )
                  : null,
            ),
          ),
        );
      });
    },
  );
}

/// Allocate the QR after measuring the actual heading and optional footer.
class _ResponseQrContent extends MultiChildRenderObjectWidget {
  _ResponseQrContent({
    required this.availableHeight,
    required this.controlsHeight,
    required this.fitDetails,
    required Widget heading,
    required Widget qr,
    required Widget details,
  }) : super(children: [heading, qr, details]);
  final double availableHeight, controlsHeight;
  final bool fitDetails;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ResponseQrContentBox(availableHeight, controlsHeight, fitDetails);

  @override
  void updateRenderObject(BuildContext context, _ResponseQrContentBox box) =>
      box.update(availableHeight, controlsHeight, fitDetails);
}

class _ResponseQrParentData extends ContainerBoxParentData<RenderBox> {}

class _ResponseQrContentBox extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        >,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  _ResponseQrContentBox(
    this._availableHeight,
    this._controlsHeight,
    this._fitDetails,
  );
  double _availableHeight, _controlsHeight;
  bool _fitDetails;

  void update(double height, double controls, bool fit) {
    if (_availableHeight == height &&
        _controlsHeight == controls &&
        _fitDetails == fit) {
      return;
    }
    _availableHeight = height;
    _controlsHeight = controls;
    _fitDetails = fit;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ContainerBoxParentData<RenderBox>) {
      child.parentData = _ResponseQrParentData();
    }
  }

  @override
  void performLayout() {
    final heading = firstChild!,
        qr = childAfter(firstChild!)!,
        details = lastChild!;
    final width = constraints.maxWidth;
    final columnWidth = BoxConstraints.tightFor(width: width);
    heading.layout(columnWidth, parentUsesSize: true);
    details.layout(columnWidth, parentUsesSize: true);
    final remaining =
        _availableHeight -
        heading.size.height -
        (_fitDetails ? _controlsHeight + details.size.height : 0);
    final largest = math.min(327.0, width);
    final minimum = math.min(VaultQrPlate.responseSide, largest);
    final side = remaining.clamp(minimum, largest).toDouble();
    qr.layout(
      BoxConstraints.tightFor(width: width, height: side + _controlsHeight),
      parentUsesSize: true,
    );
    (heading.parentData! as ContainerBoxParentData<RenderBox>).offset =
        Offset.zero;
    (qr.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      0,
      heading.size.height,
    );
    (details.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      0,
      heading.size.height + qr.size.height,
    );
    size = constraints.constrain(
      Size(width, heading.size.height + qr.size.height + details.size.height),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

String? _requestStatusMessage(SharedRequestController controller) {
  if (controller.signedResponseExpired) {
    return ScreenCopy.signedResponseExpiredBody;
  }
  final message = controller.message;
  if (message == null) {
    return ScreenCopy.requestScanGuidance;
  }
  if (message == SharedRequestController.bindingMismatchMessage) {
    return ScreenCopy.checkRequestAccount;
  }
  if (message == SharedRequestController.invalidInputMessage) {
    return ScreenCopy.retryUnreadableRequest;
  }
  if (message == SharedRequestController.signingFailedMessage) {
    return ScreenCopy.prepareNewRequest;
  }
  if (message == SharedRequestController.wrongNetworkMessage ||
      message == SharedRequestController.requestNetworkMismatchMessage) {
    return controllerMessageText(message);
  }
  if (message.code == ControllerMessageCode.requestClosed) {
    return ScreenCopy.requestClosedNextStep;
  }
  if (message.code == ControllerMessageCode.requestVerificationRetry) {
    return ScreenCopy.requestVerificationRetryNextStep;
  }
  if (message.code == ControllerMessageCode.signingStopped) {
    return ScreenCopy.signingStoppedNextStep;
  }
  if (message == SharedRequestController.expiredMessage ||
      message.code == ControllerMessageCode.requestNotApproved ||
      message.code == ControllerMessageCode.signingNotApproved) {
    return null;
  }
  if (message == SharedRequestController.resourceLimitMessage) {
    return ScreenCopy.prepareNewRequest;
  }
  if (message.code == ControllerMessageCode.signedResponseUnavailable) {
    return ScreenCopy.checkWalletBeforeSigning;
  }
  return controllerMessageText(message);
}

String? _visibleRoundLabel(SharedRequestController controller) {
  final index = controller.visibleRoundIndex;
  final count = controller.visibleRoundCount;
  if (index == null || count == null || count <= 1 || index >= count) {
    return null;
  }
  return ScreenCopy.requestOf(index + 1, count);
}

String _signedResponseLabel(SharedRequestController controller) {
  final index = controller.visibleRoundIndex;
  final count = controller.visibleRoundCount;
  return index == null || count == null || count <= 1 || index >= count
      ? ScreenCopy.signed
      : ScreenCopy.signedOf(index + 1, count);
}

Widget? _supportDetails(SharedRequestController controller) {
  if (isBiometricPolicyChangeControllerMessage(controller.message)) return null;
  final boundary = controller.responseFailureBoundary;
  final code = controller.responseFailureCode;
  final diagnostic = controller.supportDiagnostic;
  if (boundary == null && code == null && diagnostic == null) return null;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (boundary != null)
        Text(ScreenCopy.responseBoundary(boundary.supportLabel)),
      if (code != null) Text(ScreenCopy.failureCode(code)),
      if (diagnostic != null) ...[
        Text(
          controller.sharesPublicKeys
              ? ScreenCopy.sharingPhase(diagnostic.phase)
              : ScreenCopy.signingPhase(diagnostic.phase),
        ),
        Text(ScreenCopy.failureReason(diagnostic.reason)),
        if (diagnostic.osStatus case final status?)
          Text(ScreenCopy.keychainStatus(status)),
        if (diagnostic.nativeStatus case final status?)
          Text(ScreenCopy.nativeStatus(status)),
        if (diagnostic.keystoreStatus case final status?)
          Text(ScreenCopy.keystoreStatus(status)),
      ],
      const VaultSupportEnvironmentDetails(),
    ],
  );
}

bool _needsNewPreparation(SharedRequestController controller) =>
    isBiometricPolicyChangeControllerMessage(controller.message) ||
    (controller.message ==
            SharedRequestController.requestNetworkMismatchMessage &&
        controller.hasOwner) ||
    {
      SharedRequestController.wrongNetworkMessage,
      SharedRequestController.bindingMismatchMessage,
      SharedRequestController.signingFailedMessage,
      SharedRequestController.quantumStorageNotOwnedMessage,
      SharedRequestController.publicKeysNotSharedMessage,
      SharedRequestController.resourceLimitMessage,
      SharedRequestController.unsupportedAddressMessage,
      SharedRequestController.oneTimeAddressVerificationDisabledMessage,
      SharedRequestController.pqTransparentSigningDisabledMessage,
      SharedRequestController.consensusBranchExpiryMessage,
      SharedRequestController.expiryOutOfRangeMessage,
      const ControllerMessage(ControllerMessageCode.unsupportedRequest),
      const ControllerMessage(ControllerMessageCode.unsupportedRequestVersion),
      const ControllerMessage(
        ControllerMessageCode.roundContinuationUnavailable,
      ),
    }.contains(controller.message) ||
    controller.signedResponseExpired;

({VaultGlyph icon, String title}) _requestStatusPresentation(
  SharedRequestController controller, {
  required bool refusal,
}) {
  final message = controller.message;
  if (refusal) {
    return (icon: VaultGlyph.blocked, title: ScreenCopy.paymentCannotBeSigned);
  }
  if (message == null) {
    return (icon: VaultGlyph.qrScan, title: ScreenCopy.scanARequest);
  }
  if (controller.signedResponseExpired) {
    return (
      icon: VaultGlyph.timerOff,
      title: controller.sharesPublicKeys
          ? ScreenCopy.responseUnavailable
          : ScreenCopy.signedResponseExpired,
    );
  }
  if (controller.hasUnconfirmedResponse) {
    return (
      icon: VaultGlyph.qr,
      title: controller.sharesPublicKeys
          ? ScreenCopy.responseUnavailable
          : ScreenCopy.signedResponseUnavailable,
    );
  }
  if (message == SharedRequestController.expiredMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.reviewExpired);
  }
  if (message == SharedRequestController.wrongNetworkMessage) {
    return (
      icon: VaultGlyph.shieldAlert,
      title: ScreenCopy.requestVerificationFailed,
    );
  }
  if (message == SharedRequestController.requestNetworkMismatchMessage) {
    return (icon: VaultGlyph.shieldAlert, title: ScreenCopy.wrongNetwork);
  }
  if (message ==
          SharedRequestController.oneTimeAddressVerificationDisabledMessage ||
      message == SharedRequestController.pqTransparentSigningDisabledMessage) {
    return (icon: VaultGlyph.flask, title: ScreenCopy.experimentalFeatureIsOff);
  }
  if (message == SharedRequestController.cleanupMessage) {
    return (icon: VaultGlyph.retry, title: ScreenCopy.restartVault);
  }
  if (message == SharedRequestController.walletAccessMessage) {
    return (icon: VaultGlyph.wallet, title: ScreenCopy.walletAccessUnavailable);
  }
  if (message == SharedRequestController.invalidInputMessage) {
    return (icon: VaultGlyph.qr, title: ScreenCopy.requestMalformed);
  }
  if (message == SharedRequestController.bindingMismatchMessage) {
    return (icon: VaultGlyph.wallet, title: ScreenCopy.requestAccountMismatch);
  }
  if (message == SharedRequestController.signingFailedMessage) {
    return (icon: VaultGlyph.warning, title: ScreenCopy.requestSigningFailed);
  }
  if (message == SharedRequestController.quantumStorageNotOwnedMessage) {
    return (
      icon: VaultGlyph.poolQuantumSafe,
      title: ScreenCopy.quantumStorageNotOwnedTitle,
    );
  }
  if (message == SharedRequestController.resourceLimitMessage) {
    return (icon: VaultGlyph.warning, title: ScreenCopy.requestExceedsLimits);
  }
  if (message == SharedRequestController.consensusBranchExpiryMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.expiryTooEarly);
  }
  if (message == SharedRequestController.expiryOutOfRangeMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.expiryOutOfRange);
  }
  if (message.code == ControllerMessageCode.requestVerificationRetry) {
    return (
      icon: VaultGlyph.shieldAlert,
      title: ScreenCopy.requestVerificationFailed,
    );
  }
  if (message.code == ControllerMessageCode.signedResponseUnavailable) {
    return (icon: VaultGlyph.qr, title: ScreenCopy.signedResponseUnavailable);
  }
  if (message.code == ControllerMessageCode.requestNotApproved) {
    return (icon: VaultGlyph.lock, title: ScreenCopy.requestNotApproved);
  }
  if (message.code == ControllerMessageCode.signingNotApproved) {
    return (icon: VaultGlyph.lock, title: ScreenCopy.signingNotApproved);
  }
  if (message.code == ControllerMessageCode.signingStopped) {
    return (icon: VaultGlyph.stopCircle, title: ScreenCopy.signingStopped);
  }
  if (message.code == ControllerMessageCode.requestStopped) {
    return (icon: VaultGlyph.close, title: ScreenCopy.requestCancelled);
  }
  if (message.code == ControllerMessageCode.requestClosed) {
    return (icon: VaultGlyph.close, title: ScreenCopy.requestClosed);
  }
  if ({
    ControllerMessageCode.unsupportedRequest,
    ControllerMessageCode.unsupportedRequestVersion,
    ControllerMessageCode.roundContinuationUnavailable,
  }.contains(message.code)) {
    return (icon: VaultGlyph.blocked, title: ScreenCopy.paymentCannotBeSigned);
  }
  return (icon: VaultGlyph.info, title: ScreenCopy.requestUnavailable);
}

bool _requestStatusShowsSupport(SharedRequestController controller) {
  if (controller.signedResponseExpired) return false;
  if (controller.hasUnconfirmedResponse) return true;
  return {
    ControllerMessageCode.requestSigningFailed,
    ControllerMessageCode.publicKeysNotShared,
    ControllerMessageCode.sharedCleanupUnconfirmed,
    ControllerMessageCode.requestCleanupUnconfirmed,
    ControllerMessageCode.walletAccessFailed,
    ControllerMessageCode.signingNetworkUnverified,
    ControllerMessageCode.unifiedScanNetworkMismatch,
    ControllerMessageCode.qrRequestRejected,
    ControllerMessageCode.requestVerificationRetry,
    ControllerMessageCode.signedResponseUnavailable,
    ControllerMessageCode.unconfirmedSigningResponse,
    ControllerMessageCode.unconfirmedVotingSignature,
    ControllerMessageCode.unconfirmedPublicKeys,
  }.contains(controller.message?.code);
}

class _PhaseTime extends StatelessWidget {
  const _PhaseTime({required this.label, required this.remaining});
  final String label;
  final Duration remaining;

  @override
  Widget build(BuildContext context) {
    final seconds = (remaining.inMilliseconds / 1000).ceil();
    return Text(ScreenCopy.phaseTime(label, seconds ~/ 60, seconds % 60));
  }
}

class _ReviewPhaseSemantics extends StatelessWidget {
  const _ReviewPhaseSemantics({
    required this.phase,
    required this.child,
    this.sharesKeys = false,
    this.ownsScreenIdentifier = true,
  });
  final RequestPhase phase;
  final bool sharesKeys;
  final Widget child;
  final bool ownsScreenIdentifier;

  @override
  Widget build(BuildContext context) {
    final announcement = switch (phase) {
      RequestPhase.verifying => ScreenCopy.verifyingRequestAnnouncement,
      RequestPhase.reviewing when sharesKeys =>
        ScreenCopy.keysReviewReadyAnnouncement,
      RequestPhase.authorizing when sharesKeys => ScreenCopy.sharingPublicKeys,
      RequestPhase.responded when sharesKeys => ScreenCopy.responseAnnouncement,
      RequestPhase.reviewing => ScreenCopy.reviewReadyAnnouncement,
      RequestPhase.authorizing => ScreenCopy.signingRequest,
      RequestPhase.responded => ScreenCopy.signedResponseAnnouncement,
      _ => null,
    };
    final identifier = switch (phase) {
      RequestPhase.reviewing ||
      RequestPhase.authorizing => VaultSemanticIds.screenReview,
      RequestPhase.responded => VaultSemanticIds.screenResponse,
      _ => VaultSemanticIds.screenRequestScan,
    };
    if (announcement == null) {
      return Semantics(
        identifier: ownsScreenIdentifier ? identifier : null,
        container: true,
        child: child,
      );
    }
    if (phase == RequestPhase.responded) {
      return Stack(
        children: [
          Semantics(
            container: true,
            identifier: ownsScreenIdentifier ? identifier : null,
            child: child,
          ),
          Semantics(
            key: ValueKey('shared-request-phase-${phase.name}'),
            container: true,
            liveRegion: true,
            label: announcement,
            child: const SizedBox.shrink(),
          ),
        ],
      );
    }
    return Semantics(
      key: ValueKey('shared-request-phase-${phase.name}'),
      container: true,
      liveRegion: true,
      explicitChildNodes: true,
      label: announcement,
      identifier: ownsScreenIdentifier ? identifier : null,
      child: child,
    );
  }
}
