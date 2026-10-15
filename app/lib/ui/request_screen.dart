import 'package:flutter/material.dart';

import '../data/review.dart';
import '../data/review_scan_service.dart';
import '../data/signing_response_display.dart';
import 'app_theme.dart';
import 'action_dock.dart';
import 'design_tokens.dart';
import 'hold_to_approve.dart';
import 'qr_camera.dart';
import 'qr_frame_player.dart';
import 'request_controller.dart';
import 'scroll_affordance.dart';
import 'haze_components.dart';
import 'transaction_value_flow.dart';
import 'mixed_pool_payment_review.dart';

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
  final _scrollController = ScrollController();
  String? _contentIdentity;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  String _approvalBinding(String operationId, ReviewedOperation review) {
    if (review is MixedPoolReview) {
      return [
        operationId,
        MixedPoolReview.profileName,
        review.handle,
        review.reviewHash,
        review.requestDigest,
        review.effectHash,
        review.accountCommitmentHex,
      ].join(':');
    }
    if (review is IndependentBatchReview) {
      return [
        operationId,
        review.handle,
        review.reviewHash,
        review.batchIdHex,
        review.batchDigest,
        review.accountCommitmentHex,
        for (final item in review.items)
          '${item.index}:${item.requestDigestHex}:${item.reviewHashHex}:${item.effectHashHex}',
      ].join(':');
    }
    return _ordinaryApprovalBinding(operationId, review as TransactionReview);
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

  void _approveBound(String operationId, ReviewedOperation review) {
    final controller = widget.controller;
    if (controller.operationId != operationId ||
        !identical(controller.review, review) ||
        !controller.canApprove) {
      return;
    }
    controller.approve();
  }

  Widget _reviewBody(ReviewedOperation review) => switch (review) {
    MixedPoolReview review => MixedPoolPaymentReview(review: review),
    IndependentBatchReview review => IndependentBatchPaymentReview(
      review: review,
    ),
    TransactionReview review when review.isMultipleRecipient =>
      MultipleRecipientPaymentReview(review: review),
    TransactionReview review => PaymentReview(review: review),
  };

  List<Widget> _responseChildren({
    required ReviewedOperation review,
    required SigningResponseDisplay response,
    required bool showSecondaryInFlow,
    required double maxQrExtent,
  }) => [
    Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxQrExtent),
        child: QrFramePlayer(
          key: ObjectKey(response),
          frames: response.frames,
          isClosed: () => response.isClosed,
          label: 'Signed response QR',
        ),
      ),
    ),
    const SizedBox(height: 20),
    Text(
      'Return this to Vizor',
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 8),
    const Text(
      'Scan with Vizor. Keep this screen open until Vizor has received every part.',
    ),
    const SizedBox(height: 12),
    _ReviewScope(
      labels: [
        switch (review) {
          IndependentBatchReview review =>
            '${review.items.length} signed transactions',
          TransactionReview() => '1 signed transaction',
          MixedPoolReview() => '1 signed transaction',
        },
        'Account 0',
        'Zcash testnet',
      ],
    ),
    if (showSecondaryInFlow) ...[
      const SizedBox(height: 16),
      TextButton(
        onPressed: widget.controller.close,
        child: const Text('Discard response'),
      ),
    ],
    const SizedBox(height: 16),
    ExpansionTile(
      key: const ValueKey('signed-payment-details'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      title: Text(
        review is IndependentBatchReview
            ? 'Signed batch details'
            : 'Signed payment details',
      ),
      children: [_reviewBody(review)],
    ),
    const Padding(
      padding: EdgeInsets.only(top: 8, bottom: 12),
      child: Text(
        'Hiding this QR does not erase a response already copied to Vizor. Check Vizor before you sign again.',
      ),
    ),
  ];

  Widget _authorizing(ReviewedOperation review) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 24),
      const Align(
        alignment: Alignment.centerLeft,
        child: Icon(Icons.fingerprint, size: 40),
      ),
      const SizedBox(height: 24),
      Text(
        'Authenticate to sign',
        style: Theme.of(context).textTheme.headlineMedium,
      ),
      const SizedBox(height: 12),
      const Text(
        'Follow the system authentication prompt to use this key. Keep this app open while signing finishes.',
      ),
      const SizedBox(height: 24),
      KeyedSubtree(
        key: const ValueKey('authorizing-approval-summary'),
        child: _ApprovalSummary(review: review),
      ),
      const SizedBox(height: 32),
      const Center(child: CircularProgressIndicator()),
    ],
  );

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
      final ordinary =
          review is TransactionReview && !review.isMultipleRecipient;
      final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
      final canDecide =
          review != null && response == null && controller.canApprove;
      final hasResponse = review != null && response != null;
      final authorizing =
          review != null && controller.phase == RequestPhase.authorizing;
      final contentIdentity =
          '${controller.phase.name}:${review?.handle ?? ''}:${response != null}';
      if (contentIdentity != _contentIdentity) {
        _contentIdentity = contentIdentity;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          _scrollController.jumpTo(0);
        });
      }
      final inset = MediaQuery.sizeOf(context).width < HazeSizing.compactWidth
          ? HazeSpacing.compactInset
          : HazeSpacing.lg;
      return Scaffold(
        appBar: hazeAppBar(
          context,
          trailing: IconButton(
            tooltip: 'Close request',
            onPressed: widget.onExit,
            icon: const Icon(Icons.close),
          ),
          title: Text(
            authorizing
                ? 'Sign transaction'
                : response != null || controller.phase == RequestPhase.handoff
                ? 'Signed response'
                : review == null
                ? 'Scan request'
                : switch (review) {
                    IndependentBatchReview() => 'Review transactions',
                    TransactionReview review when review.isMultipleRecipient =>
                      'Review recipients',
                    TransactionReview() => 'Review payment',
                    MixedPoolReview() => 'Review mixed-pool payment',
                  },
          ),
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, bodyBounds) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: HazeSizing.contentWidth,
                ),
                child: ScrollAffordance(
                  controller: _scrollController,
                  fadeEnabled: response == null && handle == null,
                  builder: (scrollController) => ListView(
                    controller: scrollController,
                    key: ValueKey('request-${controller.phase.name}'),
                    padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
                    children: [
                      if (hasResponse)
                        ..._responseChildren(
                          review: review,
                          response: response,
                          showSecondaryInFlow: largeText,
                          maxQrExtent: (bodyBounds.maxHeight - 44)
                              .clamp(0.0, 300.0)
                              .toDouble(),
                        )
                      else if (authorizing)
                        _authorizing(review)
                      else if (review != null)
                        _reviewBody(review)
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
                      if (!hasResponse && !authorizing) ...[
                        const SizedBox(height: 24),
                        if (controller.busy)
                          const Center(child: CircularProgressIndicator())
                        else if (controller.canStart) ...[
                          Text(
                            'Request type',
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                          const SizedBox(height: 8),
                          HazeSurface(
                            padding: EdgeInsets.zero,
                            child: RadioGroup<ReviewScanProfile>(
                              key: const ValueKey('request-profile-choice'),
                              groupValue: controller.selectedProfile,
                              onChanged: (profile) {
                                if (profile != null) {
                                  controller.selectProfile(profile);
                                }
                              },
                              child: Column(
                                children: [
                                  for (final (profile, label) in const [
                                    (
                                      ReviewScanProfile.ordinary,
                                      'One recipient',
                                    ),
                                    (
                                      ReviewScanProfile.multipleRecipientV1,
                                      'Multiple recipients',
                                    ),
                                    (
                                      ReviewScanProfile
                                          .independentTransactionBatchV1,
                                      'Multiple transactions',
                                    ),
                                    (
                                      ReviewScanProfile.mixedPoolV1,
                                      'Mixed-pool transaction',
                                    ),
                                  ])
                                    RadioListTile<ReviewScanProfile>(
                                      value: profile,
                                      title: Text(label),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 4,
                                          ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ] else if (canDecide && largeText)
                          _ReviewDecision(
                            review: review,
                            approvalBinding: _approvalBinding(id!, review),
                            onApprove: () => _approveBound(id, review),
                            showAction: false,
                          ),
                        if (controller.hasOwner &&
                            controller.phase != RequestPhase.closing &&
                            review == null) ...[
                          const SizedBox(height: 12),
                          OutlinedButton(
                            onPressed: controller.close,
                            child: const Text('Cancel scan'),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar:
            !hasResponse &&
                !authorizing &&
                !controller.busy &&
                (controller.canStart ||
                    controller.phase == RequestPhase.handoff)
            ? HazeActionDock(
                key: const ValueKey('request-start-action-dock'),
                child: FilledButton(
                  onPressed: controller.phase == RequestPhase.handoff
                      ? widget.onExit
                      : controller.start,
                  child: Text(
                    controller.phase == RequestPhase.handoff
                        ? 'Back to home'
                        : 'Start scan',
                  ),
                ),
              )
            : canDecide && largeText
            ? HazeActionDock(
                key: ValueKey(
                  ordinary
                      ? 'ordinary-review-decision-dock'
                      : 'expanded-review-decision-dock',
                ),
                child: HoldToApprove(
                  binding: _approvalBinding(id!, review),
                  onCompleted: () => _approveBound(id, review),
                ),
              )
            : canDecide
            ? _ReviewDecision(
                review: review,
                approvalBinding: _approvalBinding(id!, review),
                onApprove: () => _approveBound(id, review),
                safeArea: true,
              )
            : hasResponse && largeText
            ? HazeActionDock(
                key: ValueKey(
                  ordinary
                      ? 'ordinary-response-decision-dock'
                      : 'expanded-response-decision-dock',
                ),
                child: FilledButton(
                  onPressed: controller.acknowledgeResponse,
                  child: const Text('Vizor scanned it'),
                ),
              )
            : hasResponse
            ? _ResponseDecision(
                ordinary: ordinary,
                onAcknowledge: controller.acknowledgeResponse,
                onDiscard: controller.close,
                safeArea: true,
              )
            : null,
      );
    },
  );
}

class _ReviewDecision extends StatelessWidget {
  const _ReviewDecision({
    required this.review,
    required this.approvalBinding,
    required this.onApprove,
    this.safeArea = false,
    this.showAction = true,
  });

  final ReviewedOperation review;
  final String approvalBinding;
  final VoidCallback onApprove;
  final bool safeArea;
  final bool showAction;

  @override
  Widget build(BuildContext context) {
    final ordinary =
        review is TransactionReview &&
        !(review as TransactionReview).isMultipleRecipient;
    final totalDebit = _totalDebit(review);
    final fee = _totalFee(review);
    return _DecisionSurface(
      key: ValueKey(
        ordinary
            ? (safeArea
                  ? 'ordinary-review-decision-dock'
                  : 'ordinary-review-decision-flow')
            : (safeArea
                  ? 'expanded-review-decision-dock'
                  : 'expanded-review-decision-flow'),
      ),
      safeArea: safeArea,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!ordinary) ...[
            _ReviewScope(labels: _scopeLabels(review)),
            const SizedBox(height: 8),
          ],
          _LedgerRow(
            label: 'Total leaving Account 0',
            value: formatZat(totalDebit),
            emphasized: true,
            compact: true,
          ),
          Text(
            'Includes ${formatZat(fee)} ${review is IndependentBatchReview ? 'network fees' : 'network fee'}',
            key: const ValueKey('ordinary-review-fee-summary'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (showAction) ...[
            const SizedBox(height: 14),
            HoldToApprove(binding: approvalBinding, onCompleted: onApprove),
          ],
        ],
      ),
    );
  }
}

class _ResponseDecision extends StatelessWidget {
  const _ResponseDecision({
    required this.ordinary,
    required this.onAcknowledge,
    required this.onDiscard,
    this.safeArea = false,
  });

  final bool ordinary;
  final VoidCallback onAcknowledge;
  final VoidCallback onDiscard;
  final bool safeArea;

  @override
  Widget build(BuildContext context) => _DecisionSurface(
    key: ValueKey(
      ordinary
          ? (safeArea
                ? 'ordinary-response-decision-dock'
                : 'ordinary-response-decision-flow')
          : (safeArea
                ? 'expanded-response-decision-dock'
                : 'expanded-response-decision-flow'),
    ),
    safeArea: safeArea,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
          padding: EdgeInsets.fromLTRB(
            MediaQuery.sizeOf(context).width < HazeSizing.compactWidth
                ? HazeSpacing.compactInset
                : HazeSpacing.lg,
            14,
            MediaQuery.sizeOf(context).width < HazeSizing.compactWidth
                ? HazeSpacing.compactInset
                : HazeSpacing.lg,
            16,
          ),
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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      FilledButton(onPressed: onPrimary, child: Text(primaryLabel)),
      const SizedBox(height: 4),
      TextButton(onPressed: onSecondary, child: Text(secondaryLabel)),
    ],
  );
}

int _totalDebit(ReviewedOperation review) => switch (review) {
  MixedPoolReview review => review.totalDebitZat,
  IndependentBatchReview review => review.totalDebitZat,
  TransactionReview review when review.isMultipleRecipient =>
    review.totalDebitZat,
  TransactionReview review =>
    (review.external['amount_zat'] as int) + review.feeZat,
};

int _totalFee(ReviewedOperation review) => switch (review) {
  MixedPoolReview review => review.feeZat,
  IndependentBatchReview review => review.totalFeeZat,
  TransactionReview review => review.feeZat,
};

List<String> _scopeLabels(ReviewedOperation review) => switch (review) {
  MixedPoolReview() => ['One transaction', 'Orchard + Ironwood inputs'],
  IndependentBatchReview review => [
    '${review.items.length} independent transactions',
  ],
  TransactionReview review when review.isMultipleRecipient => [
    'One transaction',
    '${review.recipients.length} recipients',
  ],
  TransactionReview() => ['One transaction'],
};

/// Keeps each scope fact intact when a narrow viewport needs another row.
class _ReviewScope extends StatelessWidget {
  const _ReviewScope({required this.labels});
  final List<String> labels;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final label in labels)
        DecoratedBox(
          decoration: BoxDecoration(
            color: context.groupedSurface,
            borderRadius: BorderRadius.circular(HazeRadii.pill),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(label, style: Theme.of(context).textTheme.labelMedium),
          ),
        ),
    ],
  );
}

/// All amounts, addresses, memos and pool roles come from the frozen native review.
class PaymentReview extends StatelessWidget {
  const PaymentReview({super.key, required this.review});
  final TransactionReview review;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Zcash testnet', style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 8),
      _ReviewScope(labels: _scopeLabels(review)),
      const SizedBox(height: 24),
      TransactionValueFlow.transaction(review: review),
      const SizedBox(height: 24),
      _TransactionDetails(review: review),
    ],
  );
}

class MultipleRecipientPaymentReview extends StatelessWidget {
  const MultipleRecipientPaymentReview({super.key, required this.review});
  final TransactionReview review;

  @override
  Widget build(BuildContext context) => PaymentReview(review: review);
}

class _TransactionDetails extends StatelessWidget {
  const _TransactionDetails({required this.review});
  final TransactionReview review;

  @override
  Widget build(BuildContext context) => _ReviewSection(
    title: 'Request details',
    children: [
      _DetailField(
        label: 'Expiry height',
        value: '${review.fields['expiry_height']}',
        tabular: true,
      ),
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
          _AddressWell(label: 'Request digest', value: review.requestDigest),
          const SizedBox(height: 12),
          _AddressWell(label: 'Review hash', value: review.reviewHash),
          const SizedBox(height: 12),
          _AddressWell(label: 'Effect hash', value: review.effectHash),
        ],
      ),
    ],
  );
}

/// A batch stays a set of independent, individually inspectable transactions.
class IndependentBatchPaymentReview extends StatelessWidget {
  const IndependentBatchPaymentReview({super.key, required this.review});
  final IndependentBatchReview review;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Zcash testnet', style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 8),
      _ReviewScope(labels: _scopeLabels(review)),
      const SizedBox(height: 24),
      Text(
        'Total leaving Account 0',
        style: Theme.of(context).textTheme.labelMedium,
      ),
      const SizedBox(height: 8),
      _ReviewAmount(
        amount: review.totalDebitZat,
        key: const ValueKey('independent-batch-total'),
      ),
      const SizedBox(height: 16),
      _LedgerRow(
        label: 'Recipients receive',
        value: formatZat(review.totalRecipientZat),
        compact: true,
      ),
      _LedgerRow(
        label: 'Network fees',
        value: formatZat(review.totalFeeZat),
        compact: true,
      ),
      const SizedBox(height: 12),
      const Text('Review each payment. Sign the full batch or cancel.'),
      for (final item in review.items) ...[
        const Divider(height: 48),
        _IndependentBatchItemSection(item: item),
      ],
      const Divider(height: 40),
      _ReviewSection(
        title: 'Batch details',
        children: [
          const Text(
            'These transactions are separate. Signing the batch does not make their broadcast or confirmation atomic. This offline signer cannot check the current chain height or whether inputs remain unspent.',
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

class _ReviewAmount extends StatelessWidget {
  const _ReviewAmount({super.key, required this.amount});
  final int amount;

  @override
  Widget build(BuildContext context) => Text(
    formatZat(amount),
    textDirection: TextDirection.ltr,
    style: HazeType.amount.copyWith(
      fontSize: MediaQuery.textScalerOf(context).scale(14) >= 21 ? 22 : 34,
      color: Theme.of(context).colorScheme.onSurface,
    ),
  );
}

class _IndependentBatchItemSection extends StatelessWidget {
  const _IndependentBatchItemSection({required this.item});
  final IndependentBatchItemReview item;

  @override
  Widget build(BuildContext context) => _ReviewSection(
    title: 'Transaction ${item.index + 1}',
    children: [
      TransactionValueFlow.batchItem(item: item),
      const SizedBox(height: 16),
      _LedgerRow(
        label: 'Total leaving Account 0',
        value: formatZat(item.totalDebitZat),
        compact: true,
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

class _ReviewSection extends StatelessWidget {
  const _ReviewSection({this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title case final title?) ...[
          Semantics(
            container: true,
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          const SizedBox(height: 12),
        ],
        ...children,
      ],
    );
  }
}

class _ApprovalSummary extends StatelessWidget {
  const _ApprovalSummary({required this.review});

  final ReviewedOperation review;

  @override
  Widget build(BuildContext context) {
    final totalDebit = switch (review) {
      MixedPoolReview review => review.totalDebitZat,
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
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _ReviewScope(labels: _scopeLabels(review)),
                  const SizedBox(height: 4),
                  _LedgerRow(
                    label: 'Total leaving Account 0',
                    value: formatZat(totalDebit),
                    emphasized: true,
                  ),
                  Text(
                    'Includes ${formatZat(_totalFee(review))} ${review is IndependentBatchReview ? 'network fees' : 'network fee'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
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
