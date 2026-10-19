import 'dart:async';

import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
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
  final _platformPresentation = PlatformQrPresentationService();
  String? _contentIdentity;

  @override
  void dispose() {
    _scroll.dispose();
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
    return QrCameraPreviewSemantics(
      child:
          widget.cameraBuilder?.call(handle, onResult) ??
          QrCamera(key: ValueKey(handle), handle: handle, onResult: onResult),
    );
  }

  Widget _scanPage(
    SharedRequestController controller,
    String? id,
    String? handle,
  ) {
    final receiving = handle != null && id != null;
    final verifying = controller.phase == RequestPhase.verifying;
    final pending = controller.busy || receiving;
    final refusal =
        controller.message == SharedRequestController.unsupportedAddressMessage;
    final estimate = controller.expectedFragments == 0
        ? null
        : (controller.uniqueFragments / controller.expectedFragments).clamp(
            0.0,
            0.95,
          );
    final largeScan =
        MediaQuery.textScalerOf(context).scale(16) >= 24 ||
        MediaQuery.sizeOf(context).height < 640;
    final viewport = HazeScanViewport(
      camera: receiving && !verifying
          ? _camera(id, handle)
          : const ColoredBox(color: Colors.black),
      verifying: verifying,
      progress: estimate,
      message: verifying
          ? 'Checking this request…'
          : controller.phase == RequestPhase.permission
          ? 'Allow camera access to scan.'
          : estimate == null
          ? 'Receiving request…'
          : 'Receiving request… ${(estimate * 100).floor()}% estimated',
    );
    return _ReviewPhaseSemantics(
      phase: controller.phase,
      child: Scaffold(
        appBar: hazeAppBar(context, title: const Text('Scan request')),
        body: SafeArea(
          child: HazePage(
            child: pending
                ? ScrollAffordance(
                    builder: (scroll) => ListView(
                      controller: scroll,
                      children: [
                        if (largeScan) ...[
                          viewport,
                          const SizedBox(height: 16),
                        ],
                        const Text('Step 1 of 2'),
                        const SizedBox(height: 12),
                        const Text(
                          'Scan the request shown in your wallet app.',
                        ),
                        if (!largeScan) ...[
                          const SizedBox(height: 24),
                          viewport,
                        ],
                      ],
                    ),
                  )
                : HazeStatusPanel(
                    icon: refusal
                        ? Icons.block_outlined
                        : Icons.qr_code_scanner,
                    title: refusal
                        ? "This payment can't be signed here"
                        : controller.message == null
                        ? 'Scan a request'
                        : 'Could not open this request',
                    message: controller.message ?? 'Show the request QR in your wallet app, then scan it here.',
                    primary: const SizedBox.shrink(),
                  ),
          ),
        ),
        bottomNavigationBar: HazeActionDock(
          child: pending
              ? HazeButton(
                  label: 'Cancel',
                  kind: HazeButtonKind.secondary,
                  onPressed: widget.onExit,
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (controller.canStart)
                      HazeButton(
                        label: 'Try again',
                        onPressed: controller.start,
                      ),
                    HazeButton(
                      label: 'Cancel',
                      kind: HazeButtonKind.secondary,
                      onPressed: widget.onExit,
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  void _qrUnavailable(String operationId, String displayId) {
    if (widget.controller.operationId != operationId ||
        widget.controller.response?.displayId != displayId) {
      return;
    }
    unawaited(
      widget.controller.close(
        message: 'The response is hidden. Check your wallet app before signing again.',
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
      final operationReady = frozen is SharedTransparentOperationReviewReady
          ? frozen
          : null;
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
      final totalDebit =
          (roundReview?.isPayment == true
              ? roundReview!.totalLeavingZat
              : null) ??
          operationReview?.totalDebitZat ??
          linkedReview?.totalDebitZat ??
          review?.externalDebitZat;
      final totalFee =
          (roundReview?.isPayment == true ? roundReview!.feeZat : null) ??
          operationReview?.totalFeeZat ??
          linkedReview?.totalFeeZat ??
          review?.feeZat;
      final responseAmount =
          votingRound?.delegatedAmountZat ??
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
      final largeDecision =
          MediaQuery.textScalerOf(context).scale(16) >= 24 ||
          MediaQuery.sizeOf(context).height < 620;
      final responseDestination = votingRound != null
          ? votingRound.roundName
          : operationReview != null
          ? operationReview.recipient == null
                ? '${widget.accountName.signingLabel} · Shielded balance'
                : compactReviewAddress(operationReview.recipient!.address)
          : linkedReview != null
          ? compactReviewAddress(linkedReview.recipientTexAddress)
          : batchRound
          ? '${roundReview.members.length} transactions'
          : presentationReview == null || presentationReview.payments.isEmpty
          ? 'This account'
          : presentationReview.payments.length == 1
          ? compactReviewAddress(presentationReview.payments.single.address)
          : '${presentationReview.payments.length} recipients';
      final contentIdentity = showingReview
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

      return Scaffold(
        appBar: hazeAppBar(
          context,
          title: Text(
            showingResponse
                ? 'Show to your wallet app'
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
                : 'Scan request',
          ),
          trailing: showingReview || showingResponse
              ? null
              : IconButton(
                  tooltip: 'Close request',
                  onPressed: widget.onExit,
                  icon: const Icon(Icons.close_rounded),
                ),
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
                      builder: (scroll) => SingleChildScrollView(
                        key: const ValueKey('shared-request-scroll'),
                        controller: scroll,
                        padding: EdgeInsets.fromLTRB(inset, 12, inset, 20),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: (bounds.maxHeight - 32).clamp(
                              0.0,
                              double.infinity,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisAlignment: showingResponse
                                ? MainAxisAlignment.center
                                : MainAxisAlignment.start,
                            children: [
                              if (showingResponse) ...[
                                const Text('Step 2 of 2'),
                                const SizedBox(height: 12),
                                Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 280,
                                    ),
                                    child: QrPresentationSurface(
                                      key: ValueKey(response.displayId),
                                      service:
                                          widget.presentationService ??
                                          _platformPresentation,
                                      id: response.displayId,
                                      onUnavailable: () => _qrUnavailable(
                                        response.id,
                                        response.displayId,
                                      ),
                                      preparing: LazyQrFramePlayer(
                                        source: source,
                                        label: 'Signed response QR',
                                        maxSide: 280,
                                        preparing: true,
                                        onUnavailable: () => _qrUnavailable(
                                          response.id,
                                          response.displayId,
                                        ),
                                      ),
                                      child: LazyQrFramePlayer(
                                        source: source,
                                        maxSide: 280,
                                        label: 'Signed response QR',
                                        onUnavailable: () => _qrUnavailable(
                                          response.id,
                                          response.displayId,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                const Text(
                                  'Scan this response with your wallet app.',
                                ),
                                const SizedBox(height: 12),
                                SizedBox(
                                  height:
                                      MediaQuery.textScalerOf(context)
                                          .scale(16) *
                                      1.5,
                                  child:
                                      controller.remaining <=
                                          const Duration(minutes: 1)
                                      ? _PhaseTime(
                                          label: 'QR closes in',
                                          remaining: controller.remaining,
                                        )
                                      : null,
                                ),
                                const SizedBox(height: 16),
                                if (frozen != null) ...[
                                  HazeFactRow(
                                    label: votingRound == null
                                        ? 'Amount'
                                        : 'Voting power',
                                    valueChild: HazeAmountText(responseAmount),
                                  ),
                                  HazeFactRow(
                                    label: votingRound == null ? 'To' : 'Round',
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
                                            accountName: widget.accountName,
                                          )
                                        else if (linkedReview != null)
                                          LinkedTexReviewBody(
                                            review: linkedReview,
                                            accountName: widget.accountName,
                                          )
                                        else if (operationReview != null)
                                          TransparentOperationReviewBody(
                                            review: operationReview,
                                            accountName: widget.accountName,
                                          )
                                        else
                                          SpendReviewBody(
                                            review: review!,
                                            accountName: widget.accountName,
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ] else if (showingReview) ...[
                                if (!authorizing) ...[
                                  _PhaseTime(
                                    label: 'Review closes in',
                                    remaining: controller.remaining,
                                  ),
                                  const SizedBox(height: 16),
                                ],
                                KeyedSubtree(
                                  key: const ValueKey('shared-bound-review'),
                                  child: roundReview != null
                                      ? SigningRoundReviewBody(
                                          review: roundReview,
                                          accountName: widget.accountName,
                                          showAggregate: false,
                                        )
                                      : linkedReview != null
                                      ? LinkedTexReviewBody(
                                          review: linkedReview,
                                          accountName: widget.accountName,
                                        )
                                      : operationReview != null
                                      ? TransparentOperationReviewBody(
                                          review: operationReview,
                                          accountName: widget.accountName,
                                        )
                                      : SpendReviewBody(
                                          review: review!,
                                          accountName: widget.accountName,
                                        ),
                                ),
                                if (largeDecision &&
                                    totalDebit != null &&
                                    totalFee != null) ...[
                                  const SizedBox(height: 24),
                                  _DecisionTotals(
                                    debit: totalDebit,
                                    fee: totalFee,
                                    account: widget.accountName.signingLabel,
                                    externalOutgoing:
                                        roundReview?.externalOutgoingZat,
                                  ),
                                ],
                                if (authorizing) ...[
                                  const SizedBox(height: 16),
                                  const LinearProgressIndicator(),
                                  const SizedBox(height: 12),
                                  Text(
                                    votingRound != null
                                        ? 'Follow the system prompt to sign this voting delegation.'
                                        : migrationOutput == null
                                        ? operationReview != null
                                              ? shielding
                                                    ? 'Follow the system prompt to shield these funds.'
                                                    : operationReview
                                                              .presentationKind ==
                                                          TransparentOperationPresentation
                                                              .linkedPayment
                                                    ? 'Follow the system prompt to sign both linked transactions.'
                                                    : 'Follow the system prompt to sign this payment.'
                                              : linkedReview == null
                                              ? 'Follow the system prompt to sign this payment.'
                                              : 'Follow the system prompt to sign both linked transactions.'
                                        : 'Follow the system prompt to sign this migration transaction.',
                                  ),
                                ],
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
        bottomNavigationBar: showingResponse
            ? HazeActionDock(
                child: HazeButton(
                  label: 'Done',
                  onPressed: widget.onResponseDone ?? widget.onExit,
                ),
              )
            : showingReview && id != null
            ? ReviewApprovalDock(
                binding:
                    '$id:${frozen.binding.toChannelValue().values.join(':')}',
                enabled: controller.canApprove,
                summary:
                    !largeDecision && totalDebit != null && totalFee != null
                    ? _DecisionTotals(
                        debit: totalDebit,
                        fee: totalFee,
                        account: widget.accountName.signingLabel,
                        externalOutgoing: roundReview?.externalOutgoingZat,
                      )
                    : null,
                onCompleted: () => _approve(id, frozen),
                onCancel: () => unawaited(widget.onExit()),
              )
            : controller.hasOwner || controller.phase == RequestPhase.permission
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
      );
    },
  );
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

/// The sole account debit for the active review; it moves between dock and body.
class _DecisionTotals extends StatelessWidget {
  const _DecisionTotals({
    required this.debit,
    required this.fee,
    required this.account,
    this.externalOutgoing,
  });
  final int debit;
  final int fee;
  final String account;
  final int? externalOutgoing;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      HazeFactRow(
        label: 'Total leaving $account',
        valueChild: HazeAmountText(debit, style: HazeType.value),
      ),
      if (externalOutgoing case final outgoing?) ...[
        const SizedBox(height: 4),
        HazeFactRow(
          label: 'External outgoing',
          valueChild: HazeAmountText(outgoing, style: HazeType.value),
        ),
      ],
      const SizedBox(height: 4),
      Text.rich(
        TextSpan(
          children: [
            const TextSpan(text: 'Includes '),
            ...hazeAmountSpans(context, fee),
            const TextSpan(text: ' network fee.'),
          ],
        ),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );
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
