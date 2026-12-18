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
    required this.vaultFundsZat,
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
  final int vaultFundsZat;
  final int temporaryZat, recipientZat, transferFeeZat, paymentFeeZat;
  final int networkFeeZat, totalLeavingZat;

  /// Rust classifies the approved route. Read its member and edge coordinates.
  static TexPaymentRoute? forRound(NativeSigningRoundReview round) {
    if (!round.isPayment ||
        round.presentation.action != PaymentAction.texPayment) {
      return null;
    }
    if (round.members.length != 2 || round.intermediates.length != 1) {
      throw const FormatException();
    }
    final transfer = round.members.first.review.review;
    final payment = round.members.last.review.review;
    final temporary = transfer.outputs
        .where((o) => round.isIntermediateOutput(0, o))
        .singleOrNull;
    final recipient = payment.outputs.singleOrNull;
    if (temporary == null || recipient == null) throw const FormatException();
    return TexPaymentRoute._(
      network: round.network,
      vaultFundsZat: round.presentation.vaultFundsZat!,
      temporaryAddress: temporary.address,
      temporaryZat: round.intermediates.single.valueZat,
      recipientAddress: recipient.address,
      recipientZat: round.presentation.headlineZat,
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
              amount: network.amount(vaultFundsZat),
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
