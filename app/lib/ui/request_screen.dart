import 'package:flutter/material.dart';

import '../data/review.dart';
import '../data/review_scan_service.dart';
import '../data/signing_response_display.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'hold_to_approve.dart';
import 'qr_camera.dart';
import 'qr_frame_player.dart';
import 'request_controller.dart';
import 'scroll_affordance.dart';

class RequestScreen extends StatefulWidget {
  const RequestScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.cameraBuilder,
  });
  final RequestController controller;
  final Future<void> Function() onExit;
  final CameraBuilder? cameraBuilder;

  @override
  State<RequestScreen> createState() => _RequestScreenState();
}

class _RequestScreenState extends State<RequestScreen> {
  static const _ordinaryReviewSectionLabels = [
    'Payment amount',
    'Recipient address',
    'Fees and change',
    'Memo',
    'Request details',
    'Approval information',
  ];

  final _scrollController = ScrollController();
  final _moreFocusNode = FocusNode();
  final _endFocusNode = FocusNode();
  final _reviewSectionKeys = List.generate(8, (_) => GlobalKey());
  bool _cueAtEnd = false;
  List<String> _reviewSectionLabels = _ordinaryReviewSectionLabels;
  List<String> _remainingSections = _ordinaryReviewSectionLabels;
  bool _cueUpdateQueued = false;
  String? _contentIdentity;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_queueCueUpdate);
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_queueCueUpdate)
      ..dispose();
    _moreFocusNode.dispose();
    _endFocusNode.dispose();
    super.dispose();
  }

  void _queueCueUpdate() {
    if (_cueUpdateQueued) return;
    _cueUpdateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _cueUpdateQueued = false;
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      final atEnd = position.extentAfter <= 2;
      final viewportRenderObject = position.context.storageContext
          .findRenderObject();
      final viewportBottom = switch (viewportRenderObject) {
        final RenderBox box when box.hasSize =>
          box.localToGlobal(Offset(0, box.size.height)).dy,
        _ => MediaQuery.sizeOf(context).height - 64,
      };
      final remaining = <String>[];
      for (var index = 0; index < _reviewSectionLabels.length; index++) {
        final sectionContext = _reviewSectionKeys[index].currentContext;
        if (sectionContext == null) {
          remaining.add(_reviewSectionLabels[index]);
          continue;
        }
        final box = sectionContext.findRenderObject();
        if (box is RenderBox && box.hasSize) {
          final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
          if (bottom > viewportBottom + 2) {
            remaining.add(_reviewSectionLabels[index]);
          }
        }
      }
      if (atEnd) remaining.clear();
      if (_cueAtEnd == atEnd &&
          _remainingSections.length == remaining.length &&
          _remainingSections.indexed.every(
            (entry) => entry.$2 == remaining[entry.$1],
          )) {
        return;
      }
      final moveFocusToEnd = atEnd && _moreFocusNode.hasFocus;
      setState(() {
        _cueAtEnd = atEnd;
        _remainingSections = remaining;
      });
      if (moveFocusToEnd) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _endFocusNode.requestFocus();
        });
      }
    });
  }

  Future<void> _showMoreReview() async {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final distance = (position.viewportDimension - 64).clamp(
      64.0,
      double.infinity,
    );
    final target = (position.pixels + distance)
        .clamp(0.0, position.maxScrollExtent)
        .toDouble();
    if (MediaQuery.disableAnimationsOf(context)) {
      _scrollController.jumpTo(target);
    } else {
      await _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    }
    _queueCueUpdate();
  }

  String _ordinaryApprovalBinding(
    String operationId,
    TransactionReview review,
  ) {
    final accountCommitment = review.fields['account_commitment'] as List;
    return [
      operationId,
      review.handle,
      review.reviewHash,
      review.requestDigest,
      review.effectHash,
      accountCommitment.join(','),
    ].join(':');
  }

  void _approveOrdinaryBound(String operationId, TransactionReview review) {
    final controller = widget.controller;
    if (controller.operationId != operationId ||
        !identical(controller.review, review) ||
        !controller.canApprove) {
      return;
    }
    controller.approve();
  }

  List<Widget> _ordinarySignedResponseChildren({
    required TransactionReview review,
    required SigningResponseDisplay response,
    required bool showDecisionInFlow,
  }) => [
    Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 300),
        child: QrFramePlayer(
          key: ObjectKey(response),
          frames: response.frames,
          isClosed: () => response.isClosed,
          label: 'Signed response QR',
        ),
      ),
    ),
    const SizedBox(height: 16),
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.qr_code_2,
          size: 20,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Scan with Vizor. Keep this screen open.',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              Text(
                '1 signed transaction · Account 0 · Testnet',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    ),
    if (showDecisionInFlow) ...[
      const SizedBox(height: 20),
      _OrdinaryResponseDecision(
        onAcknowledge: widget.controller.acknowledgeResponse,
        onDiscard: widget.controller.close,
      ),
    ],
    const SizedBox(height: 12),
    ExpansionTile(
      key: const ValueKey('signed-payment-details'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      title: const Text('Signed payment details'),
      children: [PaymentReview(review: review)],
    ),
    const Padding(
      padding: EdgeInsets.only(top: 8, bottom: 12),
      child: Text(
        'Hiding this QR does not erase a response already copied to Vizor. Check Vizor before you sign again.',
      ),
    ),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      if (controller.covered) {
        return const Scaffold(body: Center(child: Text('Request hidden')));
      }
      final review = controller.review;
      final response = controller.response;
      final handle = controller.scanHandle;
      final id = controller.operationId;
      final ordinaryReview = switch (review) {
        TransactionReview review => !review.isMultipleRecipient,
        _ => false,
      };
      final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
      final ordinaryReviewDecision =
          ordinaryReview && response == null && controller.canApprove;
      final ordinaryResponseDecision = ordinaryReview && response != null;
      final ordinaryAuthorizing =
          ordinaryReview && controller.phase == RequestPhase.authorizing;
      final contentIdentity =
          '${controller.phase.name}:${review?.handle ?? ''}:'
          '${response != null}';
      if (contentIdentity != _contentIdentity) {
        _contentIdentity = contentIdentity;
        _reviewSectionLabels = _sectionLabels(
          review,
          ordinaryDecisionDock: ordinaryReview && !largeText,
        );
        _cueAtEnd = false;
        _remainingSections = _reviewSectionLabels;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          _scrollController.jumpTo(0);
          if (response == null) _queueCueUpdate();
        });
      }
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Close request',
            onPressed: widget.onExit,
            icon: const Icon(Icons.close),
          ),
          title: Text(
            response != null || controller.phase == RequestPhase.handoff
                ? 'Signed response'
                : review == null
                ? 'Scan request'
                : switch (review) {
                    IndependentBatchReview() => 'Review transactions',
                    TransactionReview review when review.isMultipleRecipient =>
                      'Review recipients',
                    TransactionReview() => 'Review payment',
                  },
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: HazeSizing.contentWidth,
              ),
              child: Builder(
                builder: (context) {
                  Widget content(ScrollController scrollController) => ListView(
                    controller: scrollController,
                    key: ValueKey('request-${controller.phase.name}'),
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                    children: [
                      if (response != null && review != null) ...[
                        if (ordinaryReview)
                          ..._ordinarySignedResponseChildren(
                            review: review as TransactionReview,
                            response: response,
                            showDecisionInFlow: largeText,
                          )
                        else ...[
                          Text(
                            'Scan this QR with Vizor',
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'This transaction is signed locally. Vizor must verify and submit it. This phone cannot check whether it was sent or confirmed.',
                          ),
                          const SizedBox(height: 16),
                          Text(
                            formatZat(switch (review) {
                              IndependentBatchReview review =>
                                review.totalRecipientZat,
                              TransactionReview review =>
                                review.recipientTotalZat,
                            }),
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 24),
                          QrFramePlayer(
                            key: ObjectKey(response),
                            frames: response.frames,
                            isClosed: () => response.isClosed,
                            label: 'Signed response QR',
                          ),
                          const SizedBox(height: 20),
                          ExpansionTile(
                            title: const Text('Signed payment details'),
                            children: [
                              switch (review) {
                                IndependentBatchReview review =>
                                  IndependentBatchPaymentReview(review: review),
                                TransactionReview review =>
                                  MultipleRecipientPaymentReview(
                                    review: review,
                                  ),
                              },
                            ],
                          ),
                        ],
                      ] else if (review != null)
                        switch (review) {
                          IndependentBatchReview review =>
                            IndependentBatchPaymentReview(
                              review: review,
                              sectionKeys: _reviewSectionKeys
                                  .take(review.items.length + 2)
                                  .toList(),
                            ),
                          TransactionReview review
                              when review.isMultipleRecipient =>
                            MultipleRecipientPaymentReview(
                              review: review,
                              sectionKeys: _reviewSectionKeys
                                  .take(review.recipients.length + 3)
                                  .toList(),
                            ),
                          TransactionReview review => PaymentReview(
                            review: review,
                            sectionKeys: _reviewSectionKeys.take(5).toList(),
                          ),
                        }
                      else if (controller.phase == RequestPhase.handoff) ...[
                        const Icon(Icons.check_circle_outline, size: 48),
                        const SizedBox(height: 24),
                        Text(
                          'Signed locally',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'You confirmed Vizor scanned the response. Check Vizor for submission and confirmation.',
                        ),
                      ] else if (handle != null && id != null) ...[
                        Text(
                          'Scan the request shown in Vizor',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'Keep the full QR in view until this signer has received every part.',
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          height: 300,
                          child:
                              widget.cameraBuilder?.call(
                                handle,
                                (result) => controller.acceptCameraResult(
                                  id,
                                  handle,
                                  result,
                                ),
                              ) ??
                              QrCamera(
                                key: ValueKey(handle),
                                handle: handle,
                                onResult: (result) => controller
                                    .acceptCameraResult(id, handle, result),
                              ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          controller.expectedFragments == 0
                              ? 'Waiting for QR frames…'
                              : '${controller.uniqueFragments} unique frames · ${controller.expectedFragments} source parts',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ] else ...[
                        const SizedBox(height: 36),
                        Icon(
                          controller.phase == RequestPhase.blocked
                              ? Icons.gpp_maybe_outlined
                              : Icons.qr_code_scanner,
                          size: 48,
                        ),
                        const SizedBox(height: 24),
                        Text(switch (controller.phase) {
                          RequestPhase.permission => 'Allow camera access',
                          RequestPhase.authenticating =>
                            'Unlock account review',
                          RequestPhase.closing => 'Closing private request',
                          RequestPhase.blocked => 'Request access is blocked',
                          _ => 'Review before you sign',
                        }, style: Theme.of(context).textTheme.headlineSmall),
                        const SizedBox(height: 12),
                        Text(
                          controller.phase == RequestPhase.authenticating
                              ? 'Confirm the native authentication prompt to open this account. This does not sign a transaction.'
                              : 'Open a signing request in Vizor, then scan its QR here. Check the full recipient, amount and fee on this phone.',
                        ),
                        const SizedBox(height: 24),
                      ],
                      if (controller.message case final message?) ...[
                        const SizedBox(height: 16),
                        Text(message, key: const ValueKey('request-message')),
                      ],
                      const SizedBox(height: 24),
                      if (controller.busy)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (controller.phase ==
                                RequestPhase.authorizing) ...[
                              const Text('Authenticate to sign'),
                              const SizedBox(height: 8),
                              const Text(
                                'Confirm the system prompt to use this key for the payment above.',
                              ),
                              const SizedBox(height: 16),
                            ],
                            const Center(child: CircularProgressIndicator()),
                          ],
                        )
                      else if (controller.phase == RequestPhase.handoff)
                        FilledButton(
                          onPressed: widget.onExit,
                          child: const Text('Back to home'),
                        )
                      else if (controller.canStart)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              'Request type',
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const SizedBox(height: 8),
                            SegmentedButton<ReviewScanProfile>(
                              key: const ValueKey('request-profile-choice'),
                              segments: const [
                                ButtonSegment(
                                  value: ReviewScanProfile.ordinary,
                                  label: Text('One recipient'),
                                ),
                                ButtonSegment(
                                  value: ReviewScanProfile.multipleRecipientV1,
                                  label: Text('Multiple recipients'),
                                ),
                                ButtonSegment(
                                  value: ReviewScanProfile
                                      .independentTransactionBatchV1,
                                  label: Text('Multiple transactions'),
                                ),
                              ],
                              selected: {controller.selectedProfile},
                              onSelectionChanged: (selection) =>
                                  controller.selectProfile(selection.single),
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed: controller.start,
                              icon: const Icon(Icons.qr_code_scanner),
                              label: const Text('Start scan'),
                            ),
                          ],
                        )
                      else if (controller.canApprove) ...[
                        if (ordinaryReview && largeText)
                          KeyedSubtree(
                            key:
                                _reviewSectionKeys[_reviewSectionLabels.length -
                                    1],
                            child: _OrdinaryReviewDecision(
                              review: review as TransactionReview,
                              approvalBinding: _ordinaryApprovalBinding(
                                id!,
                                review,
                              ),
                              onApprove: () =>
                                  _approveOrdinaryBound(id, review),
                            ),
                          )
                        else if (!ordinaryReview) ...[
                          KeyedSubtree(
                            key:
                                _reviewSectionKeys[_reviewSectionLabels.length -
                                    1],
                            child: _ApprovalSummary(review: review!),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: controller.approve,
                            child: const Text('Approve and sign'),
                          ),
                        ],
                      ],
                      if (response != null && !ordinaryReview)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 12),
                          child: Text(
                            'Hiding this QR does not erase a response already copied to Vizor. Check Vizor before you sign again.',
                          ),
                        ),
                      if (response != null && !ordinaryReview)
                        FilledButton(
                          onPressed: controller.acknowledgeResponse,
                          child: const Text('Vizor scanned it'),
                        ),
                      if (controller.hasOwner &&
                          controller.phase != RequestPhase.closing &&
                          !ordinaryReviewDecision &&
                          !ordinaryResponseDecision &&
                          !(ordinaryReview && response == null)) ...[
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: controller.close,
                          child: Text(
                            response != null
                                ? 'Discard response'
                                : review == null
                                ? 'Cancel scan'
                                : 'Discard request',
                          ),
                        ),
                      ],
                    ],
                  );
                  return ordinaryReview
                      ? ScrollAffordance(
                          controller: _scrollController,
                          builder: content,
                        )
                      : content(_scrollController);
                },
              ),
            ),
          ),
        ),
        bottomNavigationBar: switch ((
          ordinaryReviewDecision,
          ordinaryResponseDecision,
          largeText,
          !ordinaryReview &&
              review != null &&
              response == null &&
              controller.canApprove,
          ordinaryAuthorizing,
        )) {
          (true, _, false, _, _) => _OrdinaryReviewDecision(
            review: review! as TransactionReview,
            approvalBinding: _ordinaryApprovalBinding(
              id!,
              review as TransactionReview,
            ),
            onApprove: () => _approveOrdinaryBound(id, review),
            safeArea: true,
          ),
          (_, true, false, _, _) => _OrdinaryResponseDecision(
            onAcknowledge: controller.acknowledgeResponse,
            onDiscard: controller.close,
            safeArea: true,
          ),
          (_, _, _, true, _) => _ReviewReadingCue(
            atEnd: _cueAtEnd,
            remainingSections: _remainingSections,
            moreFocusNode: _moreFocusNode,
            endFocusNode: _endFocusNode,
            onMore: _showMoreReview,
          ),
          (_, _, _, _, true) => SafeArea(
            top: false,
            child: Material(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: KeyedSubtree(
                  key: const ValueKey('authorizing-approval-summary'),
                  child: _ApprovalSummary(review: review!),
                ),
              ),
            ),
          ),
          _ => null,
        },
      );
    },
  );

  List<String> _sectionLabels(
    ReviewedOperation? review, {
    required bool ordinaryDecisionDock,
  }) {
    return switch (review) {
      IndependentBatchReview review => [
        'Batch total',
        for (var index = 0; index < review.items.length; index++)
          'Transaction ${index + 1}',
        'Batch details',
        'Approval information',
      ],
      TransactionReview review when review.isMultipleRecipient => [
        'Payment total',
        for (var index = 0; index < review.recipients.length; index++)
          'Recipient ${index + 1}',
        'Fees and change',
        'Request details',
        'Approval information',
      ],
      _ =>
        ordinaryDecisionDock
            ? _ordinaryReviewSectionLabels.sublist(
                0,
                _ordinaryReviewSectionLabels.length - 1,
              )
            : _ordinaryReviewSectionLabels,
    };
  }
}

class _OrdinaryReviewDecision extends StatelessWidget {
  const _OrdinaryReviewDecision({
    required this.review,
    required this.approvalBinding,
    required this.onApprove,
    this.safeArea = false,
  });

  final TransactionReview review;
  final String approvalBinding;
  final VoidCallback onApprove;
  final bool safeArea;

  @override
  Widget build(BuildContext context) {
    final totalDebit = (review.external['amount_zat'] as int) + review.feeZat;
    return _DecisionSurface(
      key: ValueKey(
        safeArea
            ? 'ordinary-review-decision-dock'
            : 'ordinary-review-decision-flow',
      ),
      safeArea: safeArea,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _LedgerRow(
            label: 'Total leaving Account 0',
            value: formatZat(totalDebit),
            emphasized: true,
            compact: true,
          ),
          Text(
            'Includes ${formatZat(review.feeZat)} network fee',
            key: const ValueKey('ordinary-review-fee-summary'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 14),
          HoldToApprove(binding: approvalBinding, onCompleted: onApprove),
        ],
      ),
    );
  }
}

class _OrdinaryResponseDecision extends StatelessWidget {
  const _OrdinaryResponseDecision({
    required this.onAcknowledge,
    required this.onDiscard,
    this.safeArea = false,
  });

  final VoidCallback onAcknowledge;
  final VoidCallback onDiscard;
  final bool safeArea;

  @override
  Widget build(BuildContext context) => _DecisionSurface(
    key: ValueKey(
      safeArea
          ? 'ordinary-response-decision-dock'
          : 'ordinary-response-decision-flow',
    ),
    safeArea: safeArea,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: 'Signed here. ',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const TextSpan(text: 'Check sending in Vizor.'),
            ],
          ),
        ),
        const SizedBox(height: 3),
        Text(
          'Finish once Vizor confirms receipt.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 14),
        _DecisionActions(
          primaryLabel: 'Vizor scanned it',
          onPrimary: onAcknowledge,
          secondaryLabel: 'Discard response',
          onSecondary: onDiscard,
        ),
      ],
    ),
  );
}

class _DecisionSurface extends StatelessWidget {
  const _DecisionSurface({
    super.key,
    required this.child,
    this.safeArea = false,
  });

  final Widget child;
  final bool safeArea;

  @override
  Widget build(BuildContext context) {
    final content = Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Theme.of(context).dividerColor),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
          child: child,
        ),
      ),
    );
    return safeArea ? SafeArea(top: false, child: content) : content;
  }
}

class _DecisionActions extends StatelessWidget {
  const _DecisionActions({
    required this.primaryLabel,
    required this.onPrimary,
    required this.secondaryLabel,
    required this.onSecondary,
  });

  final String primaryLabel;
  final VoidCallback onPrimary;
  final String secondaryLabel;
  final VoidCallback onSecondary;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final stack =
          constraints.maxWidth < 260 ||
          MediaQuery.textScalerOf(context).scale(14) >= 21;
      final primary = FilledButton(
        onPressed: onPrimary,
        child: Text(primaryLabel),
      );
      final secondary = OutlinedButton(
        onPressed: onSecondary,
        child: Text(secondaryLabel),
      );
      if (stack) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [primary, const SizedBox(height: 10), secondary],
        );
      }
      return Row(
        children: [
          Expanded(child: secondary),
          const SizedBox(width: 12),
          Expanded(child: primary),
        ],
      );
    },
  );
}

/// Displays only the immutable native review. No host summary supplies labels,
/// totals, addresses, ownership claims or memo contents.
class _ReviewReadingCue extends StatelessWidget {
  const _ReviewReadingCue({
    required this.atEnd,
    required this.remainingSections,
    required this.moreFocusNode,
    required this.endFocusNode,
    required this.onMore,
  });

  final bool atEnd;
  final List<String> remainingSections;
  final FocusNode moreFocusNode;
  final FocusNode endFocusNode;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.textScalerOf(context).scale(14) >= 21
        ? 120.0
        : 68.0;
    final content = atEnd
        ? Semantics(
            key: const ValueKey('review-details-end'),
            liveRegion: true,
            child: Focus(
              focusNode: endFocusNode,
              child: const SizedBox(
                height: 56,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('End of payment details'),
                ),
              ),
            ),
          )
        : TextButton(
            key: const ValueKey('review-more'),
            focusNode: moreFocusNode,
            onPressed: onMore,
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
              padding: EdgeInsets.zero,
              alignment: Alignment.centerLeft,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'More below',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      if (remainingSections.isNotEmpty)
                        Text(
                          remainingSections.first,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                const Icon(Icons.arrow_downward, size: 18),
              ],
            ),
          );
    return SafeArea(
      top: false,
      child: Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: Theme.of(context).dividerColor),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SizedBox(
              height: height,
              child: AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Displays only the immutable native review. No host summary supplies labels,
/// totals, addresses, ownership claims or memo contents.
class PaymentReview extends StatelessWidget {
  const PaymentReview({super.key, required this.review, this.sectionKeys});
  final TransactionReview review;
  final List<Key>? sectionKeys;

  @override
  Widget build(BuildContext context) {
    final amount = review.external['amount_zat'] as int;
    final fee = review.fields['fee_zat'] as int;
    final pool = review.fields['pool'] as String;
    final poolLabel = pool == 'ironwood' ? 'Ironwood' : pool;
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
    Key? sectionKey(int index) => switch (sectionKeys) {
      final keys? when index < keys.length => keys[index],
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ReviewSection(
          key: sectionKey(0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Payment amount',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: formatZat(amount).replaceFirst(' ZEC', '')),
                    TextSpan(
                      text: ' ZEC',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: context.secondaryText,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                key: const ValueKey('payment-amount'),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontSize: largeText ? 22 : 44,
                  height: 1.1,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 16),
              _PoolDisclosure(poolLabel: poolLabel, compact: true),
            ],
          ),
        ),
        const SizedBox(height: 32),
        _ReviewSection(
          key: sectionKey(1),
          title: 'Recipient address',
          child: _AddressWell(
            label: 'Recipient output · $poolLabel',
            value: review.external['address'] as String,
          ),
        ),
        const SizedBox(height: 28),
        _ReviewSection(
          key: sectionKey(2),
          title: 'Fees and change',
          child: Column(
            children: [
              _ValueLedger(
                children: [
                  _LedgerRow(label: 'Payment amount', value: formatZat(amount)),
                  _LedgerRow(label: 'Fee', value: formatZat(fee)),
                  _LedgerRow(
                    label: 'Total debit',
                    value: formatZat(amount + fee),
                    emphasized: true,
                  ),
                  _LedgerRow(
                    label: 'Verified change',
                    value: formatZat(review.change['amount_zat'] as int),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('Change address'),
                children: [
                  _AddressWell(
                    label: 'Change output · $poolLabel · this account',
                    value: review.change['address'] as String,
                  ),
                ],
              ),
            ],
          ),
        ),
        _ReviewSection(
          key: sectionKey(3),
          title: 'Memo',
          children: [
            _DetailField(label: 'Memo contents', value: review.memoText),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text('Inspect memo bytes'),
              children: [
                _AddressWell(label: 'All 512 bytes', value: review.memoHex),
              ],
            ),
          ],
        ),
        const Divider(height: 32),
        _ReviewSection(
          key: sectionKey(4),
          title: 'Request details',
          children: [
            _DetailField(
              label: 'Network / pool',
              value: '${review.fields['network']} / $pool',
            ),
            _DetailField(
              label: 'Expiry height',
              value: '${review.fields['expiry_height']}',
              tabular: true,
            ),
            const _DetailField(
              label: 'Source',
              value: 'Account 0 on this signer',
            ),
            const SizedBox(height: 8),
            const Text(
              'This offline signer cannot check the current chain height or whether inputs remain unspent.',
            ),
            const SizedBox(height: 8),
            const Text(
              'The scan and signing session lasts up to 120 seconds. If it closes, scan a fresh request from Vizor.',
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text('Technical bindings'),
              children: [
                _AddressWell(
                  label: 'Request digest',
                  value: review.requestDigest,
                ),
                const SizedBox(height: 12),
                _AddressWell(label: 'Review hash', value: review.reviewHash),
                const SizedBox(height: 12),
                _AddressWell(label: 'Effect hash', value: review.effectHash),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

class MultipleRecipientPaymentReview extends StatelessWidget {
  const MultipleRecipientPaymentReview({
    super.key,
    required this.review,
    this.sectionKeys,
  });

  final TransactionReview review;
  final List<Key>? sectionKeys;

  @override
  Widget build(BuildContext context) {
    final recipients = review.recipients;
    final pool = review.fields['pool'] as String;
    final poolLabel = pool == 'ironwood' ? 'Ironwood' : pool;
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
    Key? sectionKey(int index) => switch (sectionKeys) {
      final keys? when index < keys.length => keys[index],
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ReviewSection(
          key: sectionKey(0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Recipient total',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
              Text(
                formatZat(review.recipientTotalZat),
                key: const ValueKey('multiple-recipient-total'),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontSize: largeText ? 22 : 44,
                  height: 1.1,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'One transaction · ${recipients.length} recipients',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 16),
              _PoolDisclosure(
                poolLabel: poolLabel,
                recipientLabel: 'Recipient outputs',
              ),
            ],
          ),
        ),
        for (var index = 0; index < recipients.length; index++) ...[
          const SizedBox(height: 32),
          _ReviewSection(
            key: sectionKey(index + 1),
            title: 'Recipient ${index + 1}',
            children: [
              Text(
                formatZat(recipients[index]['amount_zat'] as int),
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 12),
              _AddressWell(
                label: 'Recipient output · $poolLabel',
                value: recipients[index]['address'] as String,
              ),
              const SizedBox(height: 12),
              _DetailField(
                label: 'Memo contents',
                value: review.recipientMemoText(index),
              ),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('Inspect memo bytes'),
                children: [
                  _AddressWell(
                    label: 'All 512 bytes',
                    value: review.recipientMemoHex(index),
                  ),
                ],
              ),
            ],
          ),
        ],
        const SizedBox(height: 28),
        _ReviewSection(
          key: sectionKey(recipients.length + 1),
          title: 'Fees and change',
          child: Column(
            children: [
              _ValueLedger(
                children: [
                  _LedgerRow(
                    label: 'Recipient total',
                    value: formatZat(review.recipientTotalZat),
                  ),
                  _LedgerRow(label: 'Fee', value: formatZat(review.feeZat)),
                  _LedgerRow(
                    label: 'Total debit',
                    value: formatZat(review.totalDebitZat),
                    emphasized: true,
                  ),
                  _LedgerRow(
                    label: 'Verified change',
                    value: formatZat(review.change['amount_zat'] as int),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('Change address'),
                children: [
                  _AddressWell(
                    label: 'Change output · $poolLabel · this account',
                    value: review.change['address'] as String,
                  ),
                ],
              ),
            ],
          ),
        ),
        const Divider(height: 32),
        _ReviewSection(
          key: sectionKey(recipients.length + 2),
          title: 'Request details',
          children: [
            _DetailField(
              label: 'Transaction shape',
              value: 'One transaction / ${recipients.length} recipients',
            ),
            _DetailField(
              label: 'Network / pool',
              value: '${review.fields['network']} / $pool',
            ),
            _DetailField(
              label: 'Expiry height',
              value: '${review.fields['expiry_height']}',
              tabular: true,
            ),
            const _DetailField(
              label: 'Source',
              value: 'Account 0 on this signer',
            ),
            const SizedBox(height: 8),
            const Text(
              'This is one transaction with several recipients. It is not an independent transaction batch. This offline signer cannot check the current chain height or whether inputs remain unspent.',
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text('Technical bindings'),
              children: [
                _AddressWell(
                  label: 'Request digest',
                  value: review.requestDigest,
                ),
                const SizedBox(height: 12),
                _AddressWell(label: 'Review hash', value: review.reviewHash),
                const SizedBox(height: 12),
                _AddressWell(label: 'Effect hash', value: review.effectHash),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// Displays one complete, immutable set of independent transaction reviews.
///
/// This widget has no approval or signing callback. Reading or scrolling the
/// review therefore cannot advance the native operation.
class IndependentBatchPaymentReview extends StatelessWidget {
  const IndependentBatchPaymentReview({
    super.key,
    required this.review,
    this.sectionKeys,
  });

  final IndependentBatchReview review;
  final List<Key>? sectionKeys;

  @override
  Widget build(BuildContext context) {
    final items = review.items;
    final pool = items.first.fields['pool'] as String;
    final poolLabel = pool == 'ironwood' ? 'Ironwood' : pool;
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
    Key? sectionKey(int index) => switch (sectionKeys) {
      final keys? when index < keys.length => keys[index],
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ReviewSection(
          key: sectionKey(0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Batch total',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
              Text(
                formatZat(review.totalRecipientZat),
                key: const ValueKey('independent-batch-total'),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontSize: largeText ? 22 : 44,
                  height: 1.1,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '${items.length} independent transactions',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 10),
              const Text(
                'Review every transaction. The signer returns one complete batch response and does not export a partial result.',
              ),
              const SizedBox(height: 16),
              _PoolDisclosure(
                poolLabel: poolLabel,
                recipientLabel: 'Recipient outputs',
              ),
            ],
          ),
        ),
        const SizedBox(height: 32),
        _ReviewSection(
          title: 'Batch totals',
          child: _ValueLedger(
            children: [
              _LedgerRow(
                label: 'Recipient total',
                value: formatZat(review.totalRecipientZat),
              ),
              _LedgerRow(
                label: 'Total fees',
                value: formatZat(review.totalFeeZat),
              ),
              _LedgerRow(
                label: 'Total debit',
                value: formatZat(review.totalDebitZat),
                emphasized: true,
              ),
            ],
          ),
        ),
        for (var index = 0; index < items.length; index++) ...[
          const Divider(height: 40),
          _IndependentBatchItemSection(
            key: sectionKey(index + 1),
            item: items[index],
            poolLabel: poolLabel,
          ),
        ],
        const Divider(height: 40),
        _ReviewSection(
          key: sectionKey(items.length + 1),
          title: 'Batch details',
          children: [
            _DetailField(
              label: 'Transaction shape',
              value: '${items.length} independent transactions',
            ),
            _DetailField(
              label: 'Network / pool',
              value: '${review.fields['network']} / $pool',
            ),
            const SizedBox(height: 8),
            const Text(
              'These transactions are separate. Signing the batch does not make their broadcast or confirmation atomic. This offline signer cannot check the current chain height or whether inputs remain unspent.',
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text('Technical bindings'),
              children: [
                _AddressWell(label: 'Batch ID', value: review.batchIdHex),
                const SizedBox(height: 12),
                _AddressWell(label: 'Batch digest', value: review.batchDigest),
                const SizedBox(height: 12),
                _AddressWell(label: 'Review hash', value: review.reviewHash),
                const SizedBox(height: 12),
                _AddressWell(
                  label: 'Account commitment',
                  value: review.accountCommitmentHex,
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

class _IndependentBatchItemSection extends StatelessWidget {
  const _IndependentBatchItemSection({
    super.key,
    required this.item,
    required this.poolLabel,
  });

  final IndependentBatchItemReview item;
  final String poolLabel;

  @override
  Widget build(BuildContext context) {
    final inputTotal = item.inputs.fold<int>(
      0,
      (sum, input) => sum + (input['value_zat'] as int),
    );
    return _ReviewSection(
      title: 'Transaction ${item.index + 1}',
      children: [
        Text(
          formatZat(item.recipientZat),
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        const SizedBox(height: 12),
        _AddressWell(
          label: 'Recipient output · $poolLabel',
          value: item.external['address'] as String,
        ),
        const SizedBox(height: 12),
        _DetailField(label: 'Memo contents', value: item.memoText),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          title: const Text('Inspect memo bytes'),
          children: [_AddressWell(label: 'All 512 bytes', value: item.memoHex)],
        ),
        const SizedBox(height: 8),
        _ValueLedger(
          children: [
            _LedgerRow(
              label: 'Recipient amount',
              value: formatZat(item.recipientZat),
            ),
            _LedgerRow(label: 'Fee', value: formatZat(item.feeZat)),
            _LedgerRow(
              label: 'Total debit',
              value: formatZat(item.totalDebitZat),
              emphasized: true,
            ),
            _LedgerRow(
              label: 'Verified change',
              value: formatZat(item.change['amount_zat'] as int),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          title: const Text('Change address'),
          children: [
            _AddressWell(
              label: 'Change output · $poolLabel · this account',
              value: item.change['address'] as String,
            ),
          ],
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          title: const Text('Input ownership'),
          children: [
            _ValueLedger(
              children: [
                _LedgerRow(
                  label: 'Inputs from this account',
                  value: '${item.inputs.length}',
                ),
                _LedgerRow(label: 'Input total', value: formatZat(inputTotal)),
              ],
            ),
          ],
        ),
        _DetailField(
          label: 'Expiry height',
          value: '${item.expiryHeight}',
          tabular: true,
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          title: const Text('Transaction bindings'),
          children: [
            _AddressWell(label: 'Request ID', value: item.requestIdHex),
            const SizedBox(height: 12),
            _AddressWell(label: 'Request digest', value: item.requestDigestHex),
            const SizedBox(height: 12),
            _AddressWell(label: 'Review hash', value: item.reviewHashHex),
            const SizedBox(height: 12),
            _AddressWell(label: 'Effect hash', value: item.effectHashHex),
          ],
        ),
      ],
    );
  }
}

class _ReviewSection extends StatelessWidget {
  const _ReviewSection({super.key, this.title, this.child, this.children});

  final String? title;
  final Widget? child;
  final List<Widget>? children;

  @override
  Widget build(BuildContext context) {
    assert((child == null) != (children == null));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title case final title?) ...[
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
        ],
        ...?(child == null ? null : <Widget>[child!]),
        ...?children,
      ],
    );
  }
}

class _PoolDisclosure extends StatelessWidget {
  const _PoolDisclosure({
    required this.poolLabel,
    this.recipientLabel = 'Recipient output',
    this.compact = false,
  });

  final String poolLabel;
  final String recipientLabel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return Material(
        color: context.groupedSurface,
        borderRadius: BorderRadius.circular(HazeRadii.surface),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: const ValueKey('ordinary-pool-details'),
          minTileHeight: 44,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          leading: const Icon(Icons.shield_outlined, size: 18),
          title: Text(
            'Shielded · $poolLabel',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          children: [
            Text(
              'Validated pool for the input, recipient and change.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            _PoolScopeRow(label: 'Input pool', value: poolLabel),
            _PoolScopeRow(label: recipientLabel, value: poolLabel),
            _PoolScopeRow(label: 'Change output', value: poolLabel),
          ],
        ),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.groupedSurface,
        borderRadius: BorderRadius.circular(HazeRadii.surface),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.shield_outlined, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Shielded · $poolLabel',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'This payment uses one shielded pool for inputs, recipients and change.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            _PoolScopeRow(label: 'Input pool', value: poolLabel),
            _PoolScopeRow(label: recipientLabel, value: poolLabel),
            _PoolScopeRow(label: 'Change output', value: poolLabel),
          ],
        ),
      ),
    );
  }
}

class _PoolScopeRow extends StatelessWidget {
  const _PoolScopeRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 16),
        Text(value, style: Theme.of(context).textTheme.labelLarge),
      ],
    ),
  );
}

class _ApprovalSummary extends StatelessWidget {
  const _ApprovalSummary({required this.review});

  final ReviewedOperation review;

  @override
  Widget build(BuildContext context) {
    final totalDebit = switch (review) {
      IndependentBatchReview review => review.totalDebitZat,
      TransactionReview review when review.isMultipleRecipient =>
        review.totalDebitZat,
      TransactionReview review =>
        (review.external['amount_zat'] as int) + review.feeZat,
    };
    final ordinary = switch (review) {
      TransactionReview review when !review.isMultipleRecipient => review,
      _ => null,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: ordinary == null
            ? _LedgerRow(
                label: 'Total leaving Account 0',
                value: formatZat(totalDebit),
                emphasized: true,
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Single payment · 1 transaction',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 4),
                  _LedgerRow(
                    label: 'Total leaving Account 0',
                    value: formatZat(totalDebit),
                    emphasized: true,
                    compact: true,
                  ),
                  Text(
                    'Includes ${formatZat(ordinary.feeZat)} network fee',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
      ),
    );
  }
}

class _AddressWell extends StatelessWidget {
  const _AddressWell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.groupedSurface,
      borderRadius: BorderRadius.circular(HazeRadii.surface),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 8),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontFamily: 'Geist Mono',
              fontWeight: FontWeight.w400,
              height: 1.75,
            ),
          ),
        ],
      ),
    ),
  );
}

class _ValueLedger extends StatelessWidget {
  const _ValueLedger({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var index = 0; index < children.length; index++) ...[
        if (index > 0) const Divider(height: 1),
        children[index],
      ],
    ],
  );
}

class _LedgerRow extends StatelessWidget {
  const _LedgerRow({
    required this.label,
    required this.value,
    this.emphasized = false,
    this.compact = false,
  });

  final String label;
  final String value;
  final bool emphasized;
  final bool compact;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: emphasized ? Theme.of(context).colorScheme.onSurface : null,
        fontWeight: emphasized ? FontWeight.w600 : FontWeight.w400,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final stack =
          constraints.maxWidth < 320 ||
          MediaQuery.textScalerOf(context).scale(14) >= 21;
      final labelText = Text(label, style: style);
      final valueText = Text(
        value,
        textAlign: stack ? TextAlign.start : TextAlign.end,
        textDirection: TextDirection.ltr,
        style: style,
      );
      return Padding(
        padding: EdgeInsets.symmetric(vertical: compact ? 4 : 14),
        child: stack
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [labelText, const SizedBox(height: 4), valueText],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: labelText),
                  const SizedBox(width: 16),
                  Flexible(child: valueText),
                ],
              ),
      );
    },
  );
}

class _DetailField extends StatelessWidget {
  const _DetailField({
    required this.label,
    required this.value,
    this.tabular = false,
  });

  final String label;
  final String value;
  final bool tabular;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 6),
        Text(
          value,
          textDirection: TextDirection.ltr,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
            fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
          ),
        ),
      ],
    ),
  );
}
