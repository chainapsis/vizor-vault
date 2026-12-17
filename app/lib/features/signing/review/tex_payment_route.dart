import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/widgets/review_currency.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

/// A single verified TEX payment. Funds in transit are not another debit.
class TexPaymentRoute extends StatelessWidget {
  const TexPaymentRoute._({
    required this.network,
    required this.temporaryAddress,
    required this.temporaryZat,
    required this.recipientAddress,
    required this.recipientZat,
    required this.transferFeeZat,
    required this.paymentFeeZat,
    required this.networkFeeZat,
    required this.totalLeavingZat,
  });

  final SpendNetwork network;
  final String temporaryAddress, recipientAddress;
  final int temporaryZat, recipientZat, transferFeeZat, paymentFeeZat;
  final int networkFeeZat, totalLeavingZat;

  /// Every value comes from Rust's review; the intermediate is the first
  /// output and the TEX payment the last, in the order Rust fixes.
  factory TexPaymentRoute.bonsai(NativePqTransparentContent review) {
    final fees = review.linkedTexFees!;
    return TexPaymentRoute._(
      network: review.network,
      temporaryAddress: review.outputs.first.address,
      temporaryZat: fees.intermediateZat,
      recipientAddress: review.outputs.last.address,
      recipientZat: review.headlineZat,
      transferFeeZat: fees.transferFeeZat,
      paymentFeeZat: fees.paymentFeeZat,
      networkFeeZat: review.feeZat,
      totalLeavingZat: review.totalLeavingZat,
    );
  }

  /// Keep moves, unrelated batches and more complex graphs in member details.
  static TexPaymentRoute? forRound(NativeSigningRoundReview round) {
    if (!round.isPayment ||
        round.members.length != 2 ||
        round.intermediates.length != 1) {
      return null;
    }
    final transfer = round.members.first.review.review;
    final payment = round.members.last.review.review;
    final link = round.intermediates.single;
    if (link.parentOrdinal != 0 ||
        link.pool != SpendPool.transparent ||
        transfer.scope is DependentSpendScope ||
        payment.scope is DependentSpendScope ||
        transfer.expiryHeight != payment.expiryHeight ||
        payment.outputs.length != 1 ||
        payment.transparentInputs.length != 1 ||
        payment.inputs.isNotEmpty ||
        payment.opaqueZeroOutputs.isNotEmpty) {
      return null;
    }
    final temporary = transfer.outputs
        .where((o) => round.isIntermediateOutput(0, o))
        .firstOrNull;
    final recipient = payment.outputs.single;
    if (temporary == null ||
        temporary.addressKind != SpendAddressKind.transparent ||
        temporary.amountZat != link.valueZat ||
        transfer.outputs.any(
          (o) => o != temporary && o.role == SpendOutputRole.externalPayment,
        ) ||
        recipient.addressKind != SpendAddressKind.tex ||
        recipient.role != SpendOutputRole.externalPayment ||
        payment.transparentInputs.single.valueZat != link.valueZat) {
      return null;
    }
    return TexPaymentRoute._(
      network: round.network,
      temporaryAddress: temporary.address,
      temporaryZat: temporary.amountZat,
      recipientAddress: recipient.address,
      recipientZat: recipient.amountZat,
      transferFeeZat: transfer.feeZat,
      paymentFeeZat: payment.feeZat,
      networkFeeZat: round.feeZat,
      totalLeavingZat: round.totalLeavingZat,
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Section(
        label: ScreenCopy.paymentRoute,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: LayoutBuilder(builder: _route),
          ),
        ],
      ),
      sectionGap,
      Section(
        children: [
          DetailRow(
            label: ScreenCopy.networkFee,
            value: network.amount(networkFeeZat),
            verticalPadding: 12,
          ),
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewTotalDebit,
            child: DetailRow(
              label: 'Total leaving',
              value: network.amount(totalLeavingZat),
              emphasis: true,
              verticalPadding: 12,
            ),
          ),
        ],
      ),
    ],
  );
  Widget _route(BuildContext context, BoxConstraints bounds) {
    final colors = context.colors;
    final line = Color.alphaBlend(
      colors.inkTertiary.withValues(alpha: .32),
      colors.hairline,
    );
    final scaler = MediaQuery.textScalerOf(context);
    // Center each marker on the first line even when a label wraps.
    final body = context.type.body;
    final callout = context.type.callout;
    final inset = (scaler.scale(body.fontSize!) * body.height! - 24) / 2;
    final feeCenter = scaler.scale(callout.fontSize!) * callout.height! / 2;
    const gutter = 32.0;
    // At large text sizes the recipient badge and address stack under the amount.
    final narrow = bounds.maxWidth - gutter < 14 * scaler.scale(body.fontSize!);
    final stroke = ShapeDecoration(shape: const StadiumBorder(), color: line);

    Widget step(
      VaultGlyph glyph,
      List<Widget> children, {
      (String, int)? fee,
    }) => Stack(
      clipBehavior: Clip.none,
      children: [
        if (fee != null)
          Positioned(
            left: 10.5,
            width: 3,
            top: inset + 32,
            bottom: 8 - inset,
            child: DecoratedBox(decoration: stroke),
          ),
        Positioned(
          left: 0,
          top: inset,
          child: ExcludeSemantics(
            child: CircleAvatar(
              radius: 12,
              backgroundColor: colors.ink,
              child: VaultIcon(glyph, size: 16, color: colors.surface),
            ),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: gutter),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children,
              ),
            ),
            if (fee case (final label, final zat))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Stack(
                  children: [
                    Positioned(
                      left: 12,
                      top: feeCenter - 1.5,
                      width: 13,
                      height: 3,
                      child: DecoratedBox(decoration: stroke),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: gutter),
                      child: _RouteAmount(
                        label: label,
                        amount: network.amount(zat),
                        fee: true,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );

    final recipient = AddressBlock(
      recipientAddress,
      semanticsLabel:
          '${ScreenCopy.texAddress}, ${ScreenCopy.fullAddress(recipientAddress)}',
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        step(
          VaultGlyph.wallet,
          [
            _RouteAmount(
              label: 'Vault funds',
              amount: network.amount(temporaryZat + transferFeeZat),
            ),
          ],
          fee: (ScreenCopy.texFundingFee, transferFeeZat),
        ),
        step(
          VaultGlyph.clock,
          [
            _RouteAmount(
              label: ScreenCopy.temporaryAddress,
              amount: network.amount(temporaryZat),
            ),
            const SizedBox(height: 4),
            _AddressBadge(
              narrow ? 'Transparent\n(yours)' : 'Transparent · yours',
            ),
            const SizedBox(height: 4),
            AddressBlock(
              temporaryAddress,
              semanticsLabel:
                  'Transparent, yours, ${ScreenCopy.fullAddress(temporaryAddress)}',
            ),
          ],
          fee: (ScreenCopy.texPaymentFee, paymentFeeZat),
        ),
        step(VaultGlyph.people, [
          _RouteAmount(
            label: ScreenCopy.recipient,
            amount: network.amount(recipientZat),
            badge: !narrow,
          ),
          if (narrow) ...[
            const SizedBox(height: 4),
            const _AddressBadge(ScreenCopy.texAddress),
            const SizedBox(height: 4),
            recipient,
          ],
        ]),
        if (!narrow) ...[const SizedBox(height: 8), recipient],
      ],
    );
  }
}

class _RouteAmount extends StatelessWidget {
  const _RouteAmount({
    required this.label,
    required this.amount,
    this.fee = false,
    this.badge = false,
  });

  final String label, amount;
  final bool fee, badge;

  @override
  Widget build(BuildContext context) {
    final style = fee
        ? context.type.callout.copyWith(color: context.colors.inkSecondary)
        : context.type.body.copyWith(
            fontWeight: FontWeight.w500,
            color: context.colors.ink,
          );
    return Semantics(
      container: true,
      label: ScreenCopy.amountSemantics(label, amount),
      excludeSemantics: true,
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 2,
          children: [
            if (badge)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(label, style: style),
                  const _AddressBadge(ScreenCopy.texAddress),
                ],
              )
            else
              Text(label, style: style),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                amount,
                style: style.copyWith(fontWeight: fee ? null : FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddressBadge extends StatelessWidget {
  const _AddressBadge(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final tint = context.colors.warnInk;
    // The associated AddressBlock announces the kind and full value together.
    return ExcludeSemantics(
      child: Container(
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          color: Color.alphaBlend(
            tint.withValues(alpha: .06),
            context.colors.surface,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PoolIcon(shielded: false, size: 16),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  fontWeight: FontWeight.w500,
                  color: tint,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
