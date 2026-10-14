import 'package:flutter/material.dart';

import '../data/review.dart';
import 'app_theme.dart';
import 'qr_camera.dart';
import 'qr_frame_player.dart';
import 'request_controller.dart';

class RequestScreen extends StatelessWidget {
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
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (controller.covered) {
        return const Scaffold(body: Center(child: Text('Request hidden')));
      }
      final review = controller.review;
      final response = controller.response;
      final handle = controller.scanHandle;
      final id = controller.operationId;
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Close request',
            onPressed: onExit,
            icon: const Icon(Icons.close),
          ),
          title: Text(
            response != null || controller.phase == RequestPhase.handoff
                ? 'Signed response'
                : review == null
                ? 'Scan request'
                : 'Review payment',
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                key: ValueKey('request-${controller.phase.name}'),
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                children: [
                  if (response != null && review != null) ...[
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
                      formatZat(review.external['amount_zat'] as int),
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
                      children: [PaymentReview(review: review)],
                    ),
                  ] else if (review != null)
                    PaymentReview(review: review)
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
                          cameraBuilder?.call(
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
                            onResult: (result) => controller.acceptCameraResult(
                              id,
                              handle,
                              result,
                            ),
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
                      RequestPhase.authenticating => 'Unlock account review',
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
                      children: [
                        if (controller.phase == RequestPhase.authorizing) ...[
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
                      onPressed: onExit,
                      child: const Text('Back to home'),
                    )
                  else if (controller.canStart)
                    FilledButton.icon(
                      onPressed: controller.start,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Start scan'),
                    )
                  else if (controller.canApprove) ...[
                    _ApprovalSummary(review: review!),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: controller.approve,
                      child: const Text('Approve and sign'),
                    ),
                  ],
                  if (response != null)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Hiding this QR does not erase a response already copied to Vizor. Check Vizor before you sign again.',
                      ),
                    ),
                  if (response != null)
                    FilledButton(
                      onPressed: controller.acknowledgeResponse,
                      child: const Text('Vizor scanned it'),
                    ),
                  if (controller.hasOwner &&
                      controller.phase != RequestPhase.closing) ...[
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
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Displays only the immutable native review. No host summary supplies labels,
/// totals, addresses, ownership claims or memo contents.
class PaymentReview extends StatelessWidget {
  const PaymentReview({super.key, required this.review});
  final TransactionReview review;

  @override
  Widget build(BuildContext context) {
    final amount = review.external['amount_zat'] as int;
    final fee = review.fields['fee_zat'] as int;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Payment amount', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 6),
        Text(
          formatZat(amount),
          key: const ValueKey('payment-amount'),
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
            fontSize: 44,
            height: 1.1,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 32),
        _AddressWell(
          label: 'Recipient',
          value: review.external['address'] as String,
        ),
        const SizedBox(height: 28),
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
              label: 'Owned by this account',
              value: review.change['address'] as String,
            ),
          ],
        ),
        _DetailField(label: 'Memo', value: review.memoText),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          title: const Text('Inspect memo bytes'),
          children: [
            _AddressWell(label: 'All 512 bytes', value: review.memoHex),
          ],
        ),
        const Divider(height: 32),
        _DetailField(
          label: 'Network / pool',
          value: '${review.fields['network']} / ${review.fields['pool']}',
        ),
        _DetailField(
          label: 'Expiry height',
          value: '${review.fields['expiry_height']}',
          tabular: true,
        ),
        const _DetailField(label: 'Source', value: 'Account 0 on this signer'),
        const SizedBox(height: 8),
        const Text(
          'This offline signer cannot check the current chain height or whether inputs remain unspent.',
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
}

class _ApprovalSummary extends StatelessWidget {
  const _ApprovalSummary({required this.review});

  final TransactionReview review;

  @override
  Widget build(BuildContext context) {
    final amount = review.external['amount_zat'] as int;
    final fee = review.fields['fee_zat'] as int;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: _LedgerRow(
          label: 'Total leaving Account 0',
          value: formatZat(amount + fee),
          emphasized: true,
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
      borderRadius: BorderRadius.circular(12),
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
  });

  final String label;
  final String value;
  final bool emphasized;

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
        padding: const EdgeInsets.symmetric(vertical: 14),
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
