import '../../../core/design/widgets/review_currency.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/review_memo.dart';
import '../../../core/review/spend_review.dart';
import 'review_pool_flow.dart';
import 'review_details_components.dart'
    show ReviewInputAddressBadge, ReviewInputAddressKind;
import 'review_presentation.dart'
    show memoDirectionalText, compactReviewAddress;
import '../../../core/l10n/vault_l10n.dart';

/// Decision facts are plain rows over the frozen native review, not a second
/// technical rendering of that review or a source of approval authority.
List<Widget> reviewOutputRows(
  SpendReview review, {
  required bool move,
  bool Function(SpendOutput)? isIntermediate,
  bool Function(SpendOutput)? shownInRoute,
}) => [
  for (final (index, output) in review.outputs.indexed.where(
    (entry) => shownInRoute?.call(entry.$2) != true,
  )) ...[
    if (output.amountZat > 0 ||
        output.role.paysRecipient ||
        (output.memo?.kind == ReviewMemoKind.text &&
            (output.memo?.decodedText?.isNotEmpty ?? false)) ||
        output.memo?.kind == ReviewMemoKind.arbitrary)
      DetailRow(
        label: isIntermediate?.call(output) == true
            ? l10n.toALaterTransaction
            : output.role == SpendOutputRole.claimedOwnPayment
            ? ScreenCopy.toOwnAddress
            : output.role.paysRecipient
            ? l10n.toAddress(compactReviewAddress(output.address))
            : move || output.role == SpendOutputRole.ownedExternalPayment
            ? l10n.toThisVault
            : ScreenCopy.change,
        value: review.network.amount(output.amountZat),
        // The post-quantum type travels with the output into details, where
        // the review's own badge view is not shown.
        below: output.addressKind == SpendAddressKind.quantumSafe
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AddressBlock(output.address),
                  const SizedBox(height: 6),
                  const ReviewInputAddressBadge(
                    kind: ReviewInputAddressKind.postQuantum,
                  ),
                ],
              )
            : ReviewAddress(
                output.address,
                transparentAlias: output.transparentAlias,
              ),
      ),
    if (output.memo case final memo? when memo.kind == ReviewMemoKind.text)
      if (memo.decodedText?.isNotEmpty ?? false)
        DetailRow(
          label: '${ScreenCopy.memo} · ${ScreenCopy.outputOrdinal(index + 1)}',
          below: Text(memoDirectionalText(memo.decodedText!)),
        ),
    if (output.memo case final memo? when memo.kind == ReviewMemoKind.arbitrary)
      DetailRow(
        label:
            '${ScreenCopy.rawMemoBytes} · ${ScreenCopy.outputOrdinal(index + 1)}',
        below: VaultChunkedValue(memo.hex),
      ),
  ],
  for (final output in review.opaqueZeroOutputs)
    DetailRow(
      label: ScreenCopy.zeroValueShieldedOutput,
      value: '${output.count} · ${reviewPoolName(output.pool)}',
      below: Text(ScreenCopy.opaqueZeroOutputDetail),
    ),
];

List<Widget> reviewScheduleRows(SpendReview review) => [
  if (review.scope case final DependentSpendScope scope) ...[
    DetailRow(
      label: l10n.stageAndPart,
      value: ScreenCopy.stageAndPart(scope.stageIndex + 1, scope.partIndex + 1),
    ),
    DetailRow(
      label: ScreenCopy.scheduledAtBlock,
      value: formatBlockHeight(scope.scheduledHeight),
    ),
    DetailRow(
      label: ScreenCopy.targetBlock,
      value: formatBlockHeight(scope.targetHeight),
    ),
  ],
];

List<Widget> reviewNonstandardInputRows(SpendReview review) => [
  for (final (index, input) in review.inputs.indexed)
    if (input.authorization == SpendInputAuthorization.required &&
        input.addressSource != SpendInputAddressSource.standard)
      DetailRow(
        label:
            '${ScreenCopy.inputOrdinal(index + 1)} · ${reviewPoolName(input.pool)}',
        value: review.network.amount(input.valueZat),
        below: input.addressSource == SpendInputAddressSource.oneTime
            ? const Align(
                alignment: Alignment.centerLeft,
                child: ReviewInputAddressBadge(
                  kind: ReviewInputAddressKind.oneTime,
                ),
              )
            : Text(l10n.refundAddress),
      ),
  for (final input in review.quantumSafeInputs)
    DetailRow(
      label: ScreenCopy.inputOrdinal(input.actionIndex + 1),
      value: review.network.amount(input.valueZat),
      below: const Align(
        alignment: Alignment.centerLeft,
        child: ReviewInputAddressBadge(
          kind: ReviewInputAddressKind.postQuantum,
        ),
      ),
    ),
  for (final (index, input) in review.transparentInputs.indexed)
    if (input.scope == SpendTransparentInputScope.ephemeral)
      DetailRow(
        label:
            '${ScreenCopy.inputOrdinal(index + 1)} · ${ScreenCopy.transparent}',
        value: review.network.amount(input.valueZat),
        below: const Align(
          alignment: Alignment.centerLeft,
          child: ReviewInputAddressBadge(
            kind: ReviewInputAddressKind.transparent,
          ),
        ),
      ),
];
