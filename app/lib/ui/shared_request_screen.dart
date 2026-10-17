import 'dart:async';

import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/presentation_preferences_service.dart';
import '../data/shared_spend_service.dart';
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
import 'transparent_operation_review_body.dart';

/// The single native-owned signing flow. QR callbacks never supply a review.
class SharedRequestScreen extends StatefulWidget {
  const SharedRequestScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.cameraBuilder,
    this.presentationService,
  });

  final SharedRequestController controller;
  final Future<void> Function() onExit;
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

  Widget _camera(String id, String handle, double extent) {
    void onResult(Map<String, dynamic> result) =>
        _cameraResult(id, handle, result);
    final camera = widget.cameraBuilder?.call(handle, onResult);
    return SizedBox(
      height: extent,
      child: QrCameraPreviewSemantics(
        child:
            camera ??
            QrCamera(key: ValueKey(handle), handle: handle, onResult: onResult),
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
        message: 'The response is hidden. Check Vizor before signing again.',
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
      final linkedReady = frozen is SharedLinkedTexReviewReady ? frozen : null;
      final operationReady = frozen is SharedTransparentOperationReviewReady
          ? frozen
          : null;
      final review = ordinaryReady?.review.review;
      final linkedReview = linkedReady?.review;
      final operationReview = operationReady?.review;
      final response = controller.response;
      final source = controller.responseSource;
      final id = controller.operationId;
      final handle = controller.scanHandle;
      final showingResponse =
          frozen != null && response != null && source != null;
      final showingReview = frozen != null && response == null;
      final migrationOutput = review?.orchardToIronwoodOutput;
      final shielding =
          operationReview?.presentationKind ==
          TransparentOperationPresentation.shielding;
      final authorizing = controller.phase == RequestPhase.authorizing;
      final contentIdentity = showingReview
          ? 'review:${frozen.binding.reviewHash}'
          : '${controller.phase.name}:${response?.displayId ?? handle ?? ''}';
      if (contentIdentity != _contentIdentity) {
        _contentIdentity = contentIdentity;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
        });
      }

      return Scaffold(
        appBar: hazeAppBar(
          context,
          title: Text(
            showingResponse
                ? 'Show to Vizor'
                : showingReview
                ? shielding
                      ? 'Review shielding'
                      : (migrationOutput == null
                            ? 'Review send'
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
        body: SafeArea(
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
                    builder: (scroll) => ListView(
                      key: const ValueKey('shared-request-scroll'),
                      controller: scroll,
                      padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
                      children: [
                        if (showingResponse) ...[
                          const Text('Step 2 of 2'),
                          const SizedBox(height: 12),
                          Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    (bounds.maxHeight -
                                            56 -
                                            MediaQuery.textScalerOf(context)
                                                    .scale(14) *
                                                1.5)
                                        .clamp(0.0, 300.0),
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
                                child: LazyQrFramePlayer(
                                  source: source,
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
                            'On Vizor, tap Next step, then scan this code.',
                          ),
                          const SizedBox(height: 12),
                          _PhaseTime(
                            label: 'QR closes in',
                            remaining: controller.remaining,
                          ),
                          const SizedBox(height: 16),
                          HazeSurface(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                HazeFactRow(
                                  label: 'Amount',
                                  value:
                                      '${formatReviewZecAmount(operationReview?.amountZat ?? linkedReview?.recipientValueZat ?? migrationOutput?.amountZat ?? review!.externalPaymentZat)} ZEC',
                                ),
                                HazeFactRow(
                                  label: 'To',
                                  value: operationReview != null
                                      ? operationReview.recipient == null
                                            ? '${widget.accountName.signingLabel} · Shielded balance'
                                            : compactReviewAddress(
                                                operationReview
                                                    .recipient!
                                                    .address,
                                              )
                                      : linkedReview != null
                                      ? compactReviewAddress(
                                          linkedReview.recipientTexAddress,
                                        )
                                      : review!.payments.length == 1
                                      ? compactReviewAddress(
                                          review.payments.single.address,
                                        )
                                      : review.payments.isEmpty
                                      ? 'This account'
                                      : '${review.payments.length} recipients',
                                ),
                              ],
                            ),
                          ),
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text(
                              linkedReview != null
                                  ? 'Signed TEX payment details'
                                  : operationReview != null
                                  ? shielding
                                        ? 'Signed shielding details'
                                        : operationReview.presentationKind ==
                                              TransparentOperationPresentation
                                                  .linkedPayment
                                        ? 'Signed linked payment details'
                                        : 'Signed payment details'
                                  : migrationOutput == null
                                  ? 'Signed payment details'
                                  : 'Signed migration details',
                            ),
                            children: [
                              if (linkedReview != null)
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
                          const Text(
                            'Hiding this QR does not erase a response already copied to Vizor. Check Vizor before signing this transaction again.',
                          ),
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
                            child: linkedReview != null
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
                          if (authorizing) ...[
                            const SizedBox(height: 16),
                            const LinearProgressIndicator(),
                            const SizedBox(height: 12),
                            Text(
                              migrationOutput == null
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
                        ] else if (handle != null && id != null) ...[
                          const Text('Step 1 of 2'),
                          const SizedBox(height: 8),
                          const Text('Scan the QR on Vizor'),
                          const SizedBox(height: 16),
                          _camera(
                            id,
                            handle,
                            (bounds.maxHeight - 140).clamp(160.0, 300.0),
                          ),
                          const SizedBox(height: 16),
                          _ScanProgress(
                            unique: controller.uniqueFragments,
                            expected: controller.expectedFragments,
                          ),
                        ] else ...[
                          const SizedBox(height: 24),
                          if (controller.busy) ...[
                            const LinearProgressIndicator(),
                            const SizedBox(height: 24),
                          ],
                          Text(switch (controller.phase) {
                            RequestPhase.permission => 'Allow camera access',
                            RequestPhase.authenticating =>
                              controller.awaitingReview
                                  ? 'Unlock to review'
                                  : 'Opening camera…',
                            RequestPhase.closing => 'Closing request…',
                            RequestPhase.blocked =>
                              'Could not open this request',
                            _ => 'Scan the QR on Vizor',
                          }, style: Theme.of(context).textTheme.headlineSmall),
                          const SizedBox(height: 12),
                          if (controller.message case final message?)
                            Text(message)
                          else if (controller.awaitingReview)
                            const Text(
                              'Follow the system prompt. This does not sign anything.',
                            ),
                          if (controller.canStart) ...[
                            const SizedBox(height: 24),
                            FilledButton(
                              onPressed: controller.start,
                              child: const Text('Try again'),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        bottomNavigationBar: showingResponse
            ? HazeActionDock(
                child: FilledButton(
                  onPressed: widget.onExit,
                  child: const Text('Done'),
                ),
              )
            : showingReview && id != null
            ? ReviewApprovalDock(
                binding:
                    '$id:${frozen.binding.toChannelValue().values.join(':')}',
                enabled: controller.canApprove,
                onCompleted: () => _approve(id, frozen),
                onCancel: () => unawaited(widget.onExit()),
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

class _ScanProgress extends StatelessWidget {
  const _ScanProgress({required this.unique, required this.expected});
  final int unique;
  final int expected;

  @override
  Widget build(BuildContext context) {
    final estimated = expected == 0
        ? null
        : (unique / expected).clamp(0.0, 0.99);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(value: estimated),
        const SizedBox(height: 8),
        Text(
          estimated == null
              ? 'Scanning…'
              : 'Scanning… ${(estimated * 100).floor()}% estimated',
        ),
      ],
    );
  }
}
