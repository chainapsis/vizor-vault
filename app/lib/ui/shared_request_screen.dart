import 'dart:async';

import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/native_service.dart';
import '../data/presentation_preferences_service.dart';
import '../data/shared_spend_service.dart';
import '../data/spend_review.dart';
import '../data/signer_network.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/model_copy.dart';
import 'copy/controller_copy.dart';
import 'copy/controller_messages.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'independent_batch_review_body.dart';
import 'lazy_qr_frame_player.dart';
import 'qr_camera.dart';
import 'qr_presentation_surface.dart';
import 'request_controller.dart' show RequestPhase;
import 'review_presentation.dart';
import 'review_route.dart';
import 'scroll_affordance.dart';
import 'shared_scan_layout.dart';
import 'scan_presentation_commit.dart';
import 'scan_completion_motion.dart';
import 'shared_request_controller.dart';
import 'slide_to_approve.dart';
import 'spend_review_body.dart';
import 'spend_review_details.dart';
import 'signing_intent_review.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

/// The single native-owned signing flow. QR callbacks never supply a review.
class SharedRequestScreen extends StatefulWidget {
  const SharedRequestScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.onResponseDone,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.isPassphraseWallet = false,
    this.cameraBuilder,
    this.presentationService,
    this.onOpenVaultSettings,
    this.onOpenApplicationSettings,
  });

  final SharedRequestController controller;
  final Future<void> Function() onExit;
  final Future<void> Function()? onResponseDone;
  final AccountDisplayName accountName;
  final bool isPassphraseWallet;
  final CameraBuilder? cameraBuilder;
  final QrPresentationService? presentationService;
  final Future<void> Function()? onOpenVaultSettings;
  final Future<void> Function()? onOpenApplicationSettings;

  @override
  State<SharedRequestScreen> createState() => _SharedRequestScreenState();
}

class _SharedRequestScreenState extends State<SharedRequestScreen>
    with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _approvalProgress = ValueNotifier<double>(0);
  final _platformPresentation = PlatformQrPresentationService();
  final _lastMinuteAnnouncements = <String>{};
  final _backgroundedTimedRequests = <String>{};
  String? _contentIdentity;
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
      : HazeCloseButton(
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
    final wrongNetwork =
        controller.message == SharedRequestController.wrongNetworkMessage;
    final cameraSettings =
        controller.message?.code ==
        ControllerMessageCode.cameraPermissionRequired;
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
        ownsScreenIdentifier: false,
        child: SharedScanPresentation(
          key: ValueKey(visual?.owner ?? id),
          camera: receiving && !nativeVerifying && !completing
              ? _camera(id, handle)
              : const ColoredBox(color: AppColors.darkBase),
          completionVisual: visual,
          message: scanMessage,
          contextLabel: roundLabel,
          progress: completing || nativeVerifying ? 1 : estimate,
          verifying: verifying,
          mutedCorners: nativeVerifying || completing,
          progressStrokeWidth: visual?.strokeWidth ?? 5,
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
          trailing:
              _remainingRoundClose(
                controller,
                label: controller.phase == RequestPhase.reviewing
                    ? ScreenCopy.cancelRequest
                    : ScreenCopy.cancelScan,
              ) ??
              HazeCloseButton(
                label: controller.phase == RequestPhase.reviewing
                    ? ScreenCopy.cancelRequest
                    : ScreenCopy.cancelScan,
                identifier: VaultSemanticIds.requestCancel,
                onPressed: () => unawaited(widget.onExit()),
              ),
          onCancel: widget.onExit,
        ),
      );
    }
    return _ReviewPhaseSemantics(
      phase: controller.phase,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: const Text(ScreenCopy.scanRequest),
          trailing:
              _remainingRoundClose(controller, label: ScreenCopy.cancelScan) ??
              HazeCloseButton(
                label: controller.phase == RequestPhase.scanning
                    ? ScreenCopy.cancelScan
                    : ScreenCopy.cancelRequest,
                identifier: VaultSemanticIds.requestCancel,
                onPressed: () => unawaited(widget.onExit()),
              ),
        ),
        body: SafeArea(
          child: HazePage(
            child: HazeStatusPanel(
              icon: _requestStatusPresentation(
                controller,
                refusal: refusal,
              ).icon,
              title: _requestStatusPresentation(
                controller,
                refusal: refusal,
              ).title,
              message: _requestStatusMessage(controller),
              centerContent: true,
              primary: const SizedBox.shrink(),
              supportDetails: _supportDetails(controller),
              supplement: wrongNetwork
                  ? HazeSurface(
                      padding: const EdgeInsets.all(16),
                      child: HazeRequestFactRow(
                        label: ScreenCopy.selectedOnPhone,
                        value: kSignerNetwork == 'mainnet'
                            ? ScreenCopy.zcashMainnet
                            : ScreenCopy.zcashTestnet,
                      ),
                    )
                  : experimentalFeatureOff
                  ? const HazeSurface(
                      child: HazeRequestFactRow(
                        label: ScreenCopy.verificationSetting,
                        value: ScreenCopy.settingOff,
                      ),
                    )
                  : null,
            ),
          ),
        ),
        bottomNavigationBar: HazeActionDock(
          child: Column(
            spacing: HazeSpacing.xs,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (experimentalFeatureOff && widget.onOpenVaultSettings != null)
                HazeButton(
                  label: ScreenCopy.openVaultSettings,
                  semanticsIdentifier: VaultSemanticIds.settingsEntry,
                  onPressed: widget.onOpenVaultSettings,
                ),
              if (wrongNetwork && widget.onOpenVaultSettings != null)
                HazeButton(
                  label: ScreenCopy.openVaultSettings,
                  semanticsIdentifier: VaultSemanticIds.settingsEntry,
                  onPressed: widget.onOpenVaultSettings,
                ),
              if (cameraSettings && widget.onOpenApplicationSettings != null)
                HazeButton(
                  label: ScreenCopy.openSettings,
                  semanticsIdentifier: VaultSemanticIds.actionOpenSettings,
                  onPressed: widget.onOpenApplicationSettings,
                ),
              if (controller.canStart &&
                  !_needsNewPreparation(controller) &&
                  !cameraSettings)
                HazeButton(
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
              HazeButton(
                label: ScreenCopy.closeRequest,
                semanticsIdentifier: VaultSemanticIds.actionCloseRequest,
                kind:
                    _needsNewPreparation(controller) &&
                        !((wrongNetwork || experimentalFeatureOff) &&
                            widget.onOpenVaultSettings != null)
                    ? HazeButtonKind.primary
                    : HazeButtonKind.secondary,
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
      final ordinaryReady = frozen is SharedSpendReviewReady ? frozen : null;
      final roundReady = frozen is SharedRoundReviewReady ? frozen : null;
      final batchReady = frozen is SharedIndependentBatchReviewReady
          ? frozen
          : null;
      final roundReview = roundReady?.review;
      final batchReview = batchReady?.review;
      final votingRound = roundReview?.voting;
      final singleRoundReview = switch (roundReview) {
        final value? when value.isPayment && value.members.length == 1 =>
          value.members.single.review.review,
        _ => null,
      };
      final singleSendRoundDetails =
          roundReview != null && isSingleSendRoundDetailsReview(roundReview);
      final review = ordinaryReady?.review.review;
      final response = controller.response;
      final source = controller.responseSource;
      final id = controller.operationId;
      final handle = controller.scanHandle;
      final showingResponse = response != null && source != null;
      final responseTimeLeft = controller.hasTimedResponseDeadline
          ? controller.responseRemaining
          : null;
      final showingReview = frozen != null && response == null;
      final roundLabel = _visibleRoundLabel(controller);
      final presentationReview = singleRoundReview ?? review;
      final migrationOutput = presentationReview?.orchardToIronwoodOutput;
      final roundShielding =
          singleRoundReview != null &&
          singleRoundReview.transparentInputs.isNotEmpty &&
          singleRoundReview.payments.isEmpty &&
          singleRoundReview.internalOutputs.any(
            (output) =>
                output.pool == SpendPool.orchard ||
                output.pool == SpendPool.ironwood,
          );
      final shielding = roundShielding;
      final batchRound =
          roundReview?.isPayment == true && roundReview!.members.length > 1;
      final internalMove =
          presentationReview != null &&
          presentationReview.payments.isEmpty &&
          presentationReview.internalOutputs.isNotEmpty;
      final privateRoundTransfer =
          roundReview != null &&
          roundReview.roundCount > 1 &&
          (migrationOutput != null || internalMove);
      final authorizing = controller.phase == RequestPhase.authorizing;
      final responseAmount =
          votingRound?.delegatedAmountZat ??
          batchReview?.totalRecipientZat ??
          (singleRoundReview == null
              ? null
              : roundShielding
              ? singleRoundReview.shieldedValueIncreaseZat
              : singleRoundReview.payments.isEmpty
              ? singleRoundReview.internalOutputs.fold<int>(
                  0,
                  (sum, output) => sum + output.amountZat,
                )
              : singleRoundReview.externalPaymentZat) ??
          (roundReview?.isPayment == true
              ? roundReview!.externalOutgoingZat
              : null) ??
          (review == null
              ? 0
              : review.payments.isEmpty
              ? review.internalOutputs.fold<int>(
                  0,
                  (sum, output) => sum + output.amountZat,
                )
              : review.externalPaymentZat);
      final approvalAmount = formatReviewZecAmount(responseAmount);
      final approvalAction = votingRound != null
          ? ScreenCopy.delegateAmountVerb(approvalAmount)
          : shielding
          ? ScreenCopy.protectAmountVerb(approvalAmount)
          : privateRoundTransfer
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : migrationOutput != null
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : batchRound && roundReview.externalOutgoingZat == 0
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : batchReview != null
          ? ScreenCopy.sendAmountVerb(approvalAmount)
          : presentationReview != null && presentationReview.payments.isEmpty
          ? ScreenCopy.moveAmountVerb(approvalAmount)
          : ScreenCopy.sendAmountVerb(approvalAmount);
      final pendingDescription = votingRound != null
          ? ScreenCopy.approvingAmount(
              ScreenCopy.votingPower.toLowerCase(),
              approvalAmount,
            )
          : batchRound && roundReview.externalOutgoingZat == 0
          ? ScreenCopy.approvingTransactions(roundReview.members.length)
          : shielding ||
                privateRoundTransfer ||
                migrationOutput != null ||
                internalMove
          ? ScreenCopy.approvingAmount(
              shielding ? ScreenCopy.shieldVerb : ScreenCopy.moveFundsVerb,
              approvalAmount,
            )
          : ScreenCopy.approvingPayment(
              approvalAmount,
              batchReview?.items.length ??
                  (batchRound
                      ? roundReview.members.fold<int>(
                          0,
                          (sum, member) =>
                              sum + member.review.review.payments.length,
                        )
                      : presentationReview?.payments.length ?? 1),
            );
      final contentIdentity = showingReview
          ? 'review:${frozen.binding.reviewHash}'
          : '${controller.phase.name}:${response?.displayId ?? handle ?? ''}';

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

      final pageTitle = showingResponse
          ? roundLabel != null
                ? ScreenCopy.showResponse
                : ScreenCopy.stepTwoOfTwo
          : showingReview
          ? votingRound != null
                ? (roundReview!.roundIndex > 0
                      ? ScreenCopy.continueVotingDelegation
                      : ScreenCopy.delegateVotingPower)
                : shielding
                ? ScreenCopy.reviewShielding
                : batchRound
                ? ScreenCopy.reviewTransactions
                : batchReview != null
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
              appBar: hazeAppBar(
                context,
                title: Text(
                  showingResponse ? ScreenCopy.scanResponse : pageTitle,
                ),
                trailing: showingResponse
                    ? _remainingRoundClose(controller)
                    : HazeCloseButton(
                        label: ScreenCopy.cancelRequest,
                        identifier: VaultSemanticIds.requestCancel,
                        onPressed: () => unawaited(widget.onExit()),
                      ),
              ),
              body: AnimatedOpacity(
                duration: showingReview && !HazeMotion.reduced(context)
                    ? HazeMotion.feedback
                    : Duration.zero,
                opacity: authorizing ? .55 : 1,
                child: AbsorbPointer(
                  absorbing: controller.presentationPending,
                  child: _ReviewPhaseSemantics(
                    phase: controller.phase,
                    child: SafeArea(
                      child: LayoutBuilder(
                        builder: (context, bounds) {
                          final inset = HazeSpacing.pageInset(
                            MediaQuery.sizeOf(context).width,
                          );
                          final contentPadding = EdgeInsets.fromLTRB(
                            inset,
                            20,
                            inset,
                            showingResponse
                                ? 16
                                : showingReview && votingRound == null
                                ? 0
                                : 20,
                          );
                          return Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: HazeSizing.contentWidth,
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
                                        ? HazeQrPlate.groupAlignment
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
                                        if (showingResponse) ...[
                                          if (roundLabel != null) ...[
                                            Text(
                                              roundLabel,
                                              textAlign: TextAlign.center,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall
                                                  ?.copyWith(
                                                    color:
                                                        context.secondaryText,
                                                    fontSize: 14,
                                                    height: 21 / 14,
                                                  ),
                                            ),
                                            const SizedBox(height: 8),
                                          ],
                                          Text(
                                            votingRound != null
                                                ? ScreenCopy
                                                      .responseDelegatingInstruction
                                                : internalMove ||
                                                      migrationOutput != null ||
                                                      privateRoundTransfer ||
                                                      shielding
                                                ? ScreenCopy
                                                      .responseRequestInstruction
                                                : ScreenCopy
                                                      .responseSendingInstruction,
                                            textAlign: TextAlign.center,
                                          ),
                                          const SizedBox(height: 16),
                                          QrPresentationSurface(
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
                                              source: source,
                                              label:
                                                  ScreenCopy.signedResponseQr,
                                              maximumFrameCount:
                                                  response.isSigningRound
                                                  ? 32
                                                  : 12,
                                              frameInterval: Duration(
                                                milliseconds:
                                                    response.isSigningRound
                                                    ? 250
                                                    : 500,
                                              ),
                                              maxSide: double.infinity,
                                              platePadding: 20,
                                              preparing: true,
                                              semanticsIdentifierForPosition:
                                                  VaultSemanticIds
                                                      .qrResponseFrame,
                                              timeLeft: responseTimeLeft,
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
                                              source: source,
                                              maxSide: double.infinity,
                                              platePadding: 20,
                                              label:
                                                  ScreenCopy.signedResponseQr,
                                              maximumFrameCount:
                                                  response.isSigningRound
                                                  ? 32
                                                  : 12,
                                              frameInterval: Duration(
                                                milliseconds:
                                                    response.isSigningRound
                                                    ? 250
                                                    : 500,
                                              ),
                                              semanticsIdentifierForPosition:
                                                  VaultSemanticIds
                                                      .qrResponseFrame,
                                              timeLeft: responseTimeLeft,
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
                                        ] else if (showingReview) ...[
                                          if (_authenticationRecoveryMessage(
                                                controller.message,
                                              )
                                              case final authenticationMessage?) ...[
                                            HazeNotice(
                                              tone: HazeNoticeTone.caution,
                                              title: controllerMessageText(
                                                authenticationMessage,
                                              ),
                                            ),
                                            const SizedBox(height: 16),
                                          ],
                                          if (roundLabel != null ||
                                              (roundReview?.isPayment == true &&
                                                  roundReview!
                                                      .intermediates
                                                      .isNotEmpty)) ...[
                                            Column(
                                              key: const ValueKey(
                                                'review-request-context',
                                              ),
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                if (roundLabel != null)
                                                  Text(
                                                    roundLabel,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                          color: context
                                                              .secondaryText,
                                                          fontSize: 14,
                                                          height: 21 / 14,
                                                        ),
                                                  ),
                                                if (roundReview?.isPayment ==
                                                        true &&
                                                    roundReview!
                                                        .intermediates
                                                        .isNotEmpty)
                                                  Text(
                                                    ScreenCopy.linkedSequence,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                          color: context
                                                              .secondaryText,
                                                          fontSize: 14,
                                                          height: 21 / 14,
                                                        ),
                                                  ),
                                              ],
                                            ),
                                            const SizedBox(height: 16),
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
                                            const SizedBox(height: 16),
                                          ],
                                          KeyedSubtree(
                                            key: const ValueKey(
                                              'shared-bound-review',
                                            ),
                                            child: SigningIntentReview(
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
                                                            roundReview
                                                                    .externalOutgoingZat ==
                                                                0))
                                                  ? ScreenCopy.youMove
                                                  : ScreenCopy.youSend,
                                              accountName: widget.accountName,
                                              roundReview: roundReview,
                                              batchReview: batchReview,
                                              review: review,
                                              detailsIncludeAccount: false,
                                              detailsContent:
                                                  singleSendRoundDetails
                                                  ? SpendReviewDetails(
                                                      changeIndexUnusualOverride:
                                                          roundReview
                                                              .changeIndexUnusual,
                                                      isPassphraseWallet: widget
                                                          .isPassphraseWallet,
                                                      review:
                                                          singleRoundReview!,
                                                      outputs:
                                                          verifiedSpendOutputs(
                                                            singleRoundReview,
                                                            widget.accountName,
                                                          ),
                                                      singleSendAccountLabel:
                                                          widget
                                                              .isPassphraseWallet
                                                          ? ModelCopy.account0
                                                          : widget
                                                                .accountName
                                                                .signingLabel,
                                                    )
                                                  : roundReview != null
                                                  ? SigningRoundReviewBody(
                                                      isPassphraseWallet: widget
                                                          .isPassphraseWallet,
                                                      review: roundReview,
                                                      accountName:
                                                          widget.accountName,
                                                      showSigningAccount: true,
                                                      detailsSemanticsIdentifier:
                                                          votingRound == null
                                                          ? VaultSemanticIds
                                                                .reviewTransactionDetails
                                                          : VaultSemanticIds
                                                                .reviewDelegationDetails,
                                                    )
                                                  : batchReview != null
                                                  ? IndependentBatchTransactionDetails(
                                                      isPassphraseWallet: widget
                                                          .isPassphraseWallet,
                                                      review: batchReview,
                                                    )
                                                  : isSingleSendDetailsReview(
                                                      review!,
                                                    )
                                                  ? SpendReviewDetails(
                                                      isPassphraseWallet: widget
                                                          .isPassphraseWallet,
                                                      review: review,
                                                      outputs:
                                                          verifiedSpendOutputs(
                                                            review,
                                                            widget.accountName,
                                                          ),
                                                      singleSendAccountLabel:
                                                          widget
                                                              .isPassphraseWallet
                                                          ? ModelCopy.account0
                                                          : widget
                                                                .accountName
                                                                .signingLabel,
                                                    )
                                                  : SpendReviewBody(
                                                      isPassphraseWallet: widget
                                                          .isPassphraseWallet,
                                                      review: review,
                                                      accountName:
                                                          widget.accountName,
                                                      showSigningAccount: true,
                                                      detailsSemanticsIdentifier:
                                                          VaultSemanticIds
                                                              .reviewTransactionDetails,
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
                  ? HazeActionDock(
                      child: HazeButton(
                        label: controller.responseHasNextRound
                            ? ScreenCopy.scanNextRequest
                            : ScreenCopy.done,
                        onPressed: widget.onResponseDone ?? widget.onExit,
                        semanticsIdentifier: controller.responseHasNextRound
                            ? VaultSemanticIds.actionScanNextRequest
                            : VaultSemanticIds.responseDone,
                      ),
                    )
                  : showingReview && id != null
                  ? ReviewApprovalDock(
                      showCancel: false,
                      binding:
                          '$id:${frozen.binding.toChannelValue().values.join(':')}:${controller.approvalAttempt}',
                      enabled: presentationReady && controller.canApprove,
                      progressLabel: authorizing
                          ? ScreenCopy.confirmWithScreenLock
                          : null,
                      progressDescription: authorizing
                          ? pendingDescription
                          : null,
                      label: ScreenCopy.slideTo(approvalAction),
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
  if (message == SharedRequestController.wrongNetworkMessage) {
    return ScreenCopy.wrongNetworkCause;
  }
  if (message == SharedRequestController.expiredMessage ||
      message.code == ControllerMessageCode.requestVerificationRetry ||
      message.code == ControllerMessageCode.requestNotApproved ||
      message.code == ControllerMessageCode.signingNotApproved ||
      message.code == ControllerMessageCode.cameraPermissionRequired ||
      message.code == ControllerMessageCode.requestStopped ||
      message.code == ControllerMessageCode.requestClosed) {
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

Widget? _supportDetails(SharedRequestController controller) {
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
        Text(ScreenCopy.signingPhase(diagnostic.phase)),
        Text(ScreenCopy.failureReason(diagnostic.reason)),
        if (diagnostic.osStatus case final status?)
          Text(ScreenCopy.keychainStatus(status)),
        if (diagnostic.nativeStatus case final status?)
          Text(ScreenCopy.nativeStatus(status)),
        if (diagnostic.keystoreStatus case final status?)
          Text(ScreenCopy.keystoreStatus(status)),
      ],
    ],
  );
}

bool _needsNewPreparation(SharedRequestController controller) =>
    {
      SharedRequestController.wrongNetworkMessage,
      SharedRequestController.bindingMismatchMessage,
      SharedRequestController.signingFailedMessage,
      SharedRequestController.resourceLimitMessage,
      SharedRequestController.unsupportedAddressMessage,
      SharedRequestController.oneTimeAddressVerificationDisabledMessage,
      SharedRequestController.consensusBranchExpiryMessage,
      const ControllerMessage(ControllerMessageCode.unsupportedRequest),
      const ControllerMessage(ControllerMessageCode.unsupportedRequestVersion),
    }.contains(controller.message) ||
    controller.signedResponseExpired;

ControllerMessage? _authenticationRecoveryMessage(ControllerMessage? message) =>
    switch (message?.code) {
      ControllerMessageCode.signingAuthenticationFailed ||
      ControllerMessageCode.signingAuthenticationLocked ||
      ControllerMessageCode.signingAuthenticationTimeout ||
      ControllerMessageCode.signingAuthenticationUnavailable => message,
      _ => null,
    };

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
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.signedResponseExpired);
  }
  if (controller.hasUnconfirmedResponse) {
    return (icon: VaultGlyph.qr, title: ScreenCopy.signedResponseUnavailable);
  }
  if (message == SharedRequestController.expiredMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.reviewExpired);
  }
  if (message == SharedRequestController.wrongNetworkMessage) {
    return (icon: VaultGlyph.swap, title: ScreenCopy.wrongNetwork);
  }
  if (message ==
      SharedRequestController.oneTimeAddressVerificationDisabledMessage) {
    return (icon: VaultGlyph.flask, title: ScreenCopy.experimentalFeatureIsOff);
  }
  if (message.code == ControllerMessageCode.cameraPermissionRequired ||
      message.code == ControllerMessageCode.cameraAccessReturnAndRetry ||
      message.code == ControllerMessageCode.cameraAccessRetry) {
    return (icon: VaultGlyph.cameraOff, title: ScreenCopy.cameraAccessNeeded);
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
  if (message == SharedRequestController.resourceLimitMessage) {
    return (icon: VaultGlyph.warning, title: ScreenCopy.requestExceedsLimits);
  }
  if (message == SharedRequestController.consensusBranchExpiryMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.expiryTooEarly);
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
  return (icon: VaultGlyph.info, title: ScreenCopy.requestUnavailable);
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
    this.ownsScreenIdentifier = true,
  });
  final RequestPhase phase;
  final Widget child;
  final bool ownsScreenIdentifier;

  @override
  Widget build(BuildContext context) {
    final announcement = switch (phase) {
      RequestPhase.verifying => ScreenCopy.verifyingRequestAnnouncement,
      RequestPhase.reviewing => ScreenCopy.reviewReadyAnnouncement,
      RequestPhase.authorizing => ScreenCopy.authenticationAnnouncement,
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
