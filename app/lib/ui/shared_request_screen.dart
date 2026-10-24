import 'dart:async';

import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/native_service.dart';
import '../data/presentation_preferences_service.dart';
import '../data/shared_spend_service.dart';
import '../data/spend_review.dart';
import '../data/transparent_operation_review.dart';
import 'action_dock.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'lazy_qr_frame_player.dart';
import 'linked_tex_review_body.dart';
import 'qr_camera.dart';
import 'qr_presentation_surface.dart';
import 'request_controller.dart' show RequestPhase;
import 'review_presentation.dart';
import 'review_route.dart';
import 'scroll_affordance.dart';
import 'shared_request_controller.dart';
import 'slide_to_approve.dart';
import 'spend_review_body.dart';
import 'task_components.dart';
import 'transparent_operation_review_body.dart';

/// The single native-owned signing flow. QR callbacks never supply a review.
class SharedRequestScreen extends StatefulWidget {
  const SharedRequestScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.onResponseDone,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.cameraBuilder,
    this.presentationService,
  });

  final SharedRequestController controller;
  final Future<void> Function() onExit;
  final Future<void> Function()? onResponseDone;
  final AccountDisplayName accountName;
  final CameraBuilder? cameraBuilder;
  final QrPresentationService? presentationService;

  @override
  State<SharedRequestScreen> createState() => _SharedRequestScreenState();
}

class _SharedRequestScreenState extends State<SharedRequestScreen> {
  final _scroll = ScrollController();
  final _approvalProgress = ValueNotifier<double>(0);
  final _platformPresentation = PlatformQrPresentationService();
  String? _contentIdentity;

  @override
  void dispose() {
    _scroll.dispose();
    _approvalProgress.dispose();
    super.dispose();
  }

  void _approve(String operationId, SharedReviewReady frozen) {
    final controller = widget.controller;
    if (controller.operationId == operationId &&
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
    final controller = widget.controller;
    if (controller.operationId != operationId ||
        controller.scanHandle != handle) {
      return;
    }
    // Only sharedSpendEvent can advance the native preflight/review. The
    // preview channel remains a failure signal, never signing authority.
    if (result['ok'] == false) {
      unawaited(
        controller.close(
          message:
              result.length == 2 && result['error'] == 'camera_resource_limit'
                  ? SharedRequestController.resourceLimitMessage
                  : 'Camera access is unavailable. Try scanning again.',
        ),
      );
    }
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

  Widget? _remainingRoundClose(SharedRequestController controller) =>
      controller.remainingRoundExitFence == null
          ? null
          : IconButton(
            tooltip: 'Close',
            onPressed: widget.onExit,
            icon: const Icon(Icons.close),
          );

  Widget _scanPage(
    SharedRequestController controller,
    String? id,
    String? handle,
  ) {
    final receiving = handle != null && id != null;
    final verifying = controller.phase == RequestPhase.verifying;
    final roundLabel = _visibleRoundLabel(controller);
    final pending = controller.busy || receiving;
    final refusal =
        controller.message == SharedRequestController.unsupportedAddressMessage;
    final estimate =
        controller.expectedFragments == 0
            ? null
            : (controller.uniqueFragments / controller.expectedFragments).clamp(
              0.0,
              0.95,
            );
    final largeScan =
        MediaQuery.textScalerOf(context).scale(16) >= 24 ||
        MediaQuery.sizeOf(context).height < 640;
    final scanMessage =
        verifying
            ? 'Checking this request…'
            : controller.phase == RequestPhase.permission
            ? 'Allow camera access to scan.'
            : estimate == null
            ? 'Point your camera at the request'
            : 'Receiving request… ${(estimate * 100).floor()}% estimated';
    Widget viewport(double maxSide) => HazeScanViewport(
      maxSide: maxSide,
      camera:
          receiving && !verifying
              ? _camera(id, handle)
              : const ColoredBox(color: Colors.black),
      verifying: verifying,
      progress: estimate,
      message: scanMessage,
    );
    return _ReviewPhaseSemantics(
      phase: controller.phase,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: const Text('Step 1 of 2'),
          trailing: _remainingRoundClose(controller),
        ),
        body: SafeArea(
          child: HazePage(
            child: LayoutBuilder(
              builder: (context, bounds) {
                double textHeight(String text) {
                  final painter = TextPainter(
                    text: TextSpan(
                      text: text,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                  )..layout(maxWidth: bounds.maxWidth);
                  final height = painter.height;
                  painter.dispose();
                  return height;
                }

                final cameraSide = (bounds.maxHeight -
                        textHeight(scanMessage) -
                        34 -
                        (roundLabel == null ? 0 : textHeight(roundLabel) + 12))
                    .clamp(0.0, bounds.maxWidth);
                return pending
                    ? ScrollAffordance(
                      fadeEnabled: false,
                      builder:
                          (scroll) => SingleChildScrollView(
                            controller: scroll,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: bounds.maxHeight,
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (roundLabel != null) ...[
                                    Text(roundLabel),
                                    const SizedBox(height: 12),
                                  ],
                                  if (largeScan) ...[
                                    viewport(cameraSide),
                                    const SizedBox(height: 16),
                                  ],
                                  if (!largeScan)
                                    const Text(
                                      'Scan the request shown in your wallet app.',
                                    ),
                                  if (!largeScan) ...[
                                    const SizedBox(height: 24),
                                    viewport(cameraSide),
                                  ],
                                ],
                              ),
                            ),
                          ),
                    )
                    : HazeStatusPanel(
                      icon:
                          _requestStatusPresentation(
                            controller,
                            refusal: refusal,
                          ).icon,
                      title:
                          _requestStatusPresentation(
                            controller,
                            refusal: refusal,
                          ).title,
                      message:
                          controller.message ??
                          'Show the request QR in your wallet app, then scan it here.',
                      centerContent: true,
                      primary: const SizedBox.shrink(),
                      supportDetails: _supportDetails(controller),
                    );
              },
            ),
          ),
        ),
        bottomNavigationBar: HazeActionDock(
          child:
              pending
                  ? HazeButton(
                    label: 'Cancel',
                    kind: HazeButtonKind.secondary,
                    onPressed: widget.onExit,
                  )
                  : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (controller.canStart &&
                          !_needsNewPreparation(controller))
                        HazeButton(
                          label:
                              controller.message ==
                                      SharedRequestController.expiredMessage
                                  ? 'Scan new request'
                                  : 'Try again',
                          onPressed: controller.start,
                        ),
                      HazeButton(
                        label: 'Close request',
                        kind:
                            _needsNewPreparation(controller)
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
        return const Scaffold(body: Center(child: Text('Request hidden')));
      }
      final frozen = controller.review;
      final ordinaryReady = frozen is SharedSpendReviewReady ? frozen : null;
      final roundReady = frozen is SharedRoundReviewReady ? frozen : null;
      final linkedReady = frozen is SharedLinkedTexReviewReady ? frozen : null;
      final operationReady =
          frozen is SharedTransparentOperationReviewReady ? frozen : null;
      final roundReview = roundReady?.review;
      final votingRound = roundReview?.voting;
      final singleRoundReview = switch (roundReview) {
        final value? when value.isPayment && value.members.length == 1 =>
          value.members.single.review.review,
        _ => null,
      };
      final review = ordinaryReady?.review.review;
      final linkedReview = linkedReady?.review;
      final operationReview = operationReady?.review;
      final response = controller.response;
      final source = controller.responseSource;
      final id = controller.operationId;
      final handle = controller.scanHandle;
      final showingResponse = response != null && source != null;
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
      final shielding =
          operationReview?.presentationKind ==
              TransparentOperationPresentation.shielding ||
          roundShielding;
      final batchRound =
          roundReview?.isPayment == true && roundReview!.members.length > 1;
      final authorizing = controller.phase == RequestPhase.authorizing;
      final signingInstruction =
          votingRound != null
              ? 'Approve voting delegation'
              : shielding
              ? 'Approve shielding'
              : migrationOutput != null
              ? 'Approve migration'
              : batchRound
              ? 'Approve ${roundReview.members.length} transactions'
              : linkedReview != null ||
                  operationReview?.presentationKind ==
                      TransparentOperationPresentation.linkedPayment
              ? 'Approve linked transactions'
              : 'Approve payment';
      final responseAmount =
          votingRound?.delegatedAmountZat ??
          (singleRoundReview == null
              ? null
              : singleRoundReview.payments.isEmpty
              ? singleRoundReview.internalOutputs.fold<int>(
                0,
                (sum, output) => sum + output.amountZat,
              )
              : singleRoundReview.externalPaymentZat) ??
          (roundReview?.isPayment == true
              ? roundReview!.externalOutgoingZat
              : null) ??
          operationReview?.amountZat ??
          linkedReview?.recipientValueZat ??
          (review == null
              ? 0
              : review.payments.isEmpty
              ? review.internalOutputs.fold<int>(
                0,
                (sum, output) => sum + output.amountZat,
              )
              : review.externalPaymentZat);
      final responseDestination =
          votingRound != null
              ? votingRound.roundName
              : operationReview != null
              ? operationReview.recipient == null
                  ? '${widget.accountName.signingLabel} · Shielded balance'
                  : compactReviewAddress(operationReview.recipient!.address)
              : linkedReview != null
              ? compactReviewAddress(linkedReview.recipientTexAddress)
              : batchRound
              ? '${roundReview.members.length} transactions'
              : presentationReview == null ||
                  presentationReview.payments.isEmpty
              ? 'This account'
              : presentationReview.payments.length == 1
              ? compactReviewAddress(presentationReview.payments.single.address)
              : '${presentationReview.payments.length} recipients';
      final contentIdentity =
          showingReview
              ? 'review:${frozen.binding.reviewHash}'
              : '${controller.phase.name}:${response?.displayId ?? handle ?? ''}';
      if (contentIdentity != _contentIdentity) {
        _contentIdentity = contentIdentity;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
        });
      }

      if (!showingReview && !showingResponse) {
        return _scanPage(controller, id, handle);
      }

      final compactReview = showingReview && usesCompactConsentLayout(context);
      final pageTitle =
          showingResponse
              ? 'Step 2 of 2'
              : showingReview
              ? votingRound != null
                  ? 'Delegate voting power'
                  : shielding
                  ? 'Review shielding'
                  : batchRound
                  ? 'Review transactions'
                  : (migrationOutput == null
                      ? 'Review payment'
                      : 'Review migration')
              : 'Scan request';
      return ReviewMotion(
        progress: _approvalProgress,
        child: Scaffold(
          appBar:
              compactReview
                  ? null
                  : hazeAppBar(
                    context,
                    title: Text(pageTitle),
                    trailing: _remainingRoundClose(controller),
                  ),
          body: _ReviewPhaseSemantics(
            phase: controller.phase,
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final inset = HazeSpacing.pageInset(
                    MediaQuery.sizeOf(context).width,
                  );
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: HazeSizing.contentWidth,
                      ),
                      child: ScrollAffordance(
                        controller: _scroll,
                        fadeEnabled: showingReview,
                        builder:
                            (scroll) => SingleChildScrollView(
                              key: const ValueKey('shared-request-scroll'),
                              controller: scroll,
                              padding: EdgeInsets.fromLTRB(
                                inset,
                                showingReview && votingRound == null ? 8 : 12,
                                inset,
                                showingReview && votingRound == null ? 4 : 20,
                              ),
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: (bounds.maxHeight - 32).clamp(
                                    0.0,
                                    double.infinity,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  mainAxisAlignment:
                                      showingResponse
                                          ? MainAxisAlignment.center
                                          : MainAxisAlignment.start,
                                  children: [
                                    if (compactReview) ...[
                                      Text(
                                        pageTitle,
                                        style:
                                            Theme.of(
                                              context,
                                            ).textTheme.headlineMedium,
                                      ),
                                      const SizedBox(height: 12),
                                    ],
                                    if (roundLabel != null &&
                                        showingReview) ...[
                                      Text(roundLabel),
                                      const SizedBox(height: 12),
                                    ],
                                    if (showingResponse) ...[
                                      Center(
                                        child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxWidth: 280,
                                            maxHeight: (bounds.maxHeight - 32)
                                                .clamp(0.0, double.infinity),
                                          ),
                                          child: QrPresentationSurface(
                                            key: ValueKey(response.displayId),
                                            service:
                                                widget.presentationService ??
                                                _platformPresentation,
                                            id: response.displayId,
                                            onUnavailable:
                                                (failure) => _qrUnavailable(
                                                  response.id,
                                                  response.displayId,
                                                  ResponseFailureBoundary
                                                      .presentationLease,
                                                  failure,
                                                ),
                                            preparing: LazyQrFramePlayer(
                                              source: source,
                                              label: 'Signed response QR',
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
                                              maxSide: 280,
                                              preparing: true,
                                              onUnavailable:
                                                  (failure) => _qrUnavailable(
                                                    response.id,
                                                    response.displayId,
                                                    ResponseFailureBoundary
                                                        .responseFrame,
                                                    failure,
                                                  ),
                                            ),
                                            child: LazyQrFramePlayer(
                                              source: source,
                                              maxSide: 280,
                                              label: 'Signed response QR',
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
                                              onUnavailable:
                                                  (failure) => _qrUnavailable(
                                                    response.id,
                                                    response.displayId,
                                                    ResponseFailureBoundary
                                                        .responseFrame,
                                                    failure,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 16),
                                      Text(
                                        controller.responseHasNextRound
                                            ? 'Scan this response with your wallet app. When it shows the next code, tap Scan next request.'
                                            : 'Scan this response with your wallet app.',
                                      ),
                                      if (roundLabel != null) ...[
                                        const SizedBox(height: 12),
                                        Text(roundLabel),
                                      ],
                                      const SizedBox(height: 12),
                                      SizedBox(
                                        height:
                                            MediaQuery.textScalerOf(
                                              context,
                                            ).scale(16) *
                                            1.5,
                                        child:
                                            controller.hasTimedBudget &&
                                                    controller.remaining <=
                                                        const Duration(
                                                          minutes: 1,
                                                        )
                                                ? _PhaseTime(
                                                  label: 'QR closes in',
                                                  remaining:
                                                      controller.remaining,
                                                )
                                                : null,
                                      ),
                                      const SizedBox(height: 16),
                                      if (frozen != null) ...[
                                        HazeFactRow(
                                          label:
                                              votingRound == null
                                                  ? 'Amount'
                                                  : 'Voting power',
                                          valueChild: HazeAmountText(
                                            responseAmount,
                                          ),
                                        ),
                                        HazeFactRow(
                                          label:
                                              votingRound == null
                                                  ? 'To'
                                                  : 'Round',
                                          value: responseDestination,
                                        ),
                                        HazeDetailsRow(
                                          label: 'Details',
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Text(
                                                'Hiding this QR does not erase a response already copied to your wallet app. Check your wallet app before signing again.',
                                              ),
                                              const SizedBox(height: 16),
                                              if (roundReview != null)
                                                SigningRoundReviewBody(
                                                  review: roundReview,
                                                  accountName:
                                                      widget.accountName,
                                                )
                                              else if (linkedReview != null)
                                                LinkedTexReviewBody(
                                                  review: linkedReview,
                                                  accountName:
                                                      widget.accountName,
                                                )
                                              else if (operationReview != null)
                                                TransparentOperationReviewBody(
                                                  review: operationReview,
                                                  accountName:
                                                      widget.accountName,
                                                )
                                              else
                                                SpendReviewBody(
                                                  review: review!,
                                                  accountName:
                                                      widget.accountName,
                                                ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ] else if (showingReview) ...[
                                      HazeScopeLine(
                                        labels: [
                                          widget.accountName.signingLabel,
                                          (roundReview?.network ??
                                                      linkedReview?.network ??
                                                      operationReview
                                                          ?.network ??
                                                      review!.network) ==
                                                  SpendNetwork.mainnet
                                              ? 'Zcash mainnet'
                                              : 'Zcash testnet',
                                        ],
                                        cautionLabels: const {'Zcash testnet'},
                                      ),
                                      const SizedBox(height: 12),
                                      if (controller.hasTimedBudget &&
                                          controller.remaining <=
                                              const Duration(minutes: 1)) ...[
                                        _PhaseTime(
                                          label: 'Review closes in',
                                          remaining: controller.remaining,
                                        ),
                                        const SizedBox(height: 16),
                                      ],
                                      KeyedSubtree(
                                        key: const ValueKey(
                                          'shared-bound-review',
                                        ),
                                        child:
                                            roundReview != null
                                                ? SigningRoundReviewBody(
                                                  review: roundReview,
                                                  accountName:
                                                      widget.accountName,
                                                  showSigningAccount: false,
                                                )
                                                : linkedReview != null
                                                ? LinkedTexReviewBody(
                                                  review: linkedReview,
                                                  accountName:
                                                      widget.accountName,
                                                  showSigningAccount: false,
                                                )
                                                : operationReview != null
                                                ? TransparentOperationReviewBody(
                                                  review: operationReview,
                                                  accountName:
                                                      widget.accountName,
                                                  showSigningAccount: false,
                                                )
                                                : SpendReviewBody(
                                                  review: review!,
                                                  accountName:
                                                      widget.accountName,
                                                  showSigningAccount: false,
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
          bottomNavigationBar:
              showingResponse
                  ? HazeActionDock(
                    child: HazeButton(
                      label:
                          controller.responseHasNextRound
                              ? 'Scan next request'
                              : 'Done',
                      onPressed: widget.onResponseDone ?? widget.onExit,
                    ),
                  )
                  : showingReview && id != null
                  ? ReviewApprovalDock(
                    binding:
                        '$id:${frozen.binding.toChannelValue().values.join(':')}:${controller.approvalAttempt}',
                    enabled: controller.canApprove,
                    progressLabel: authorizing ? signingInstruction : null,
                    label:
                        votingRound != null
                            ? 'Slide to delegate'
                            : shielding
                            ? 'Slide to shield'
                            : migrationOutput != null
                            ? 'Slide to move funds'
                            : batchRound && roundReview.externalOutgoingZat == 0
                            ? 'Slide to move funds'
                            : presentationReview != null &&
                                presentationReview.payments.isEmpty
                            ? 'Slide to keep in wallet'
                            : 'Slide to send ${formatReviewZecAmount(responseAmount)} ZEC',
                    onProgressChanged: (value) {
                      if (mounted) _approvalProgress.value = value;
                    },
                    onCompleted: () => _approve(id, frozen),
                    onCancel: () => unawaited(widget.onExit()),
                  )
                  : controller.hasOwner ||
                      controller.phase == RequestPhase.permission
                  ? HazeActionDock(
                    child: OutlinedButton(
                      onPressed: widget.onExit,
                      child: Text(
                        controller.phase == RequestPhase.scanning
                            ? 'Cancel scan'
                            : 'Cancel request',
                      ),
                    ),
                  )
                  : null,
        ),
      );
    },
  );
}

String? _visibleRoundLabel(SharedRequestController controller) {
  final index = controller.visibleRoundIndex;
  final count = controller.visibleRoundCount;
  if (index == null || count == null || count <= 1 || index >= count) {
    return null;
  }
  return 'Request ${index + 1} of $count';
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
      if (boundary != null) Text('Response boundary: ${boundary.supportLabel}'),
      if (code != null) Text('Failure code: $code'),
      if (diagnostic != null) ...[
        Text('Signing phase: ${diagnostic.phase}'),
        Text('Failure reason: ${diagnostic.reason}'),
        if (diagnostic.osStatus case final status?)
          Text('Keychain OSStatus: $status'),
        if (diagnostic.nativeStatus case final status?)
          Text('Native status: $status'),
        if (diagnostic.keystoreStatus case final status?)
          Text('Keystore status: $status'),
      ],
    ],
  );
}

bool _needsNewPreparation(SharedRequestController controller) => {
  SharedRequestController.wrongNetworkMessage,
  SharedRequestController.resourceLimitMessage,
  SharedRequestController.unsupportedAddressMessage,
  SharedRequestController.consensusBranchExpiryMessage,
}.contains(controller.message);

({IconData icon, String title}) _requestStatusPresentation(
  SharedRequestController controller, {
  required bool refusal,
}) {
  final message = controller.message;
  if (refusal) {
    return (
      icon: Icons.block_outlined,
      title: "This payment can't be signed here",
    );
  }
  if (message == null) {
    return (icon: Icons.qr_code_scanner, title: 'Scan a request');
  }
  if (controller.signedResponseExpired) {
    return (icon: Icons.timer_off_outlined, title: 'Signed response expired');
  }
  if (controller.hasUnconfirmedResponse) {
    return (
      icon: Icons.qr_code_2_outlined,
      title: 'Signed response unavailable',
    );
  }
  if (message == SharedRequestController.expiredMessage) {
    return (icon: Icons.timer_off_outlined, title: 'Review expired');
  }
  if (message == SharedRequestController.wrongNetworkMessage) {
    return (icon: Icons.swap_horiz_rounded, title: 'Wrong network');
  }
  if (message.startsWith('Camera permission') ||
      message.startsWith('Camera access')) {
    return (icon: Icons.no_photography_outlined, title: 'Camera access needed');
  }
  if (message == SharedRequestController.cleanupMessage) {
    return (icon: Icons.restart_alt_rounded, title: 'Restart Vizor Vault');
  }
  if (message == SharedRequestController.walletAccessMessage) {
    return (icon: Icons.wallet_outlined, title: 'Wallet access unavailable');
  }
  if (message == SharedRequestController.resourceLimitMessage) {
    return (
      icon: Icons.warning_amber_rounded,
      title: 'Request exceeds supported limits',
    );
  }
  if (message == SharedRequestController.consensusBranchExpiryMessage) {
    return (
      icon: Icons.event_busy_outlined,
      title: 'Expiry height is too early',
    );
  }
  if (message == 'The request could not be verified. Try scanning again.') {
    return (
      icon: Icons.gpp_maybe_outlined,
      title: "Couldn't verify this request",
    );
  }
  if (message ==
      'Signed response unavailable. Check your wallet app before signing again.') {
    return (
      icon: Icons.qr_code_2_outlined,
      title: 'Signed response unavailable',
    );
  }
  if (message.startsWith('This request was not approved.')) {
    return (icon: Icons.lock_outline, title: 'Request not approved');
  }
  if (message.startsWith('Signing was not approved.')) {
    return (icon: Icons.lock_outline, title: 'Signing not approved');
  }
  if (message.startsWith('Signing stopped.')) {
    return (icon: Icons.stop_circle_outlined, title: 'Signing stopped');
  }
  if (message.startsWith('This request was stopped.') ||
      message.startsWith('Request closed.')) {
    return (icon: Icons.close_rounded, title: 'Request closed');
  }
  return (icon: Icons.info_outline_rounded, title: 'Request unavailable');
}

class _PhaseTime extends StatelessWidget {
  const _PhaseTime({required this.label, required this.remaining});
  final String label;
  final Duration remaining;

  @override
  Widget build(BuildContext context) {
    final seconds = (remaining.inMilliseconds / 1000).ceil();
    return Text(
      '$label ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
    );
  }
}

class _ReviewPhaseSemantics extends StatelessWidget {
  const _ReviewPhaseSemantics({required this.phase, required this.child});
  final RequestPhase phase;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final announcement = switch (phase) {
      RequestPhase.verifying => 'Verifying the request before review.',
      RequestPhase.reviewing =>
        'Request ready for review. Check the request details before signing.',
      RequestPhase.authorizing =>
        'Signing authentication requested. Confirm the system prompt to sign.',
      RequestPhase.responded =>
        'Signed response ready. Scan it with your wallet app.',
      _ => null,
    };
    if (announcement == null) return child;
    return Semantics(
      key: ValueKey('shared-request-phase-${phase.name}'),
      container: true,
      liveRegion: true,
      explicitChildNodes: true,
      label: announcement,
      child: child,
    );
  }
}
