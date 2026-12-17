import '../../../core/design/widgets/review_currency.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/review/spend_review.dart'
    show SpendAddressKind, SpendOutputRole;
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/task_components.dart';
import 'review_route.dart';
import 'review_presentation.dart' show memoDirectionalText;
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import '../../../core/design/widgets/vault_components.dart';
import 'review_details_components.dart';
import '../../../core/design/widgets/vault_icon.dart';

/// Ownership established by the native review adapter.
///
/// Presentation code must not infer ownership from an address or pool.
enum VerifiedOutputOwnership { recipient, retained }

@immutable
class VerifiedValueSource {
  const VerifiedValueSource({
    required this.accountLabel,
    required this.selectedInputZat,
    this.amountLabel = ScreenCopy.spendingFrom,
    this.poolLabel,
    this.addressSourceLabel,
    this.hasPublicInputs = false,
  });

  final String accountLabel;
  final int selectedInputZat;
  final String amountLabel;
  final String? poolLabel;
  final String? addressSourceLabel;
  final bool hasPublicInputs;
}

@immutable
class VerifiedMemoFacts {
  const VerifiedMemoFacts({required this.displayText, required this.rawHex});

  final String displayText;
  final String rawHex;
}

@immutable
class VerifiedValueOutput {
  const VerifiedValueOutput({
    required this.ownership,
    required this.amountZat,
    required this.poolLabel,
    this.address,
    this.memo,
    this.ownershipNote,
    this.role,
    this.addressKind,
    this.isMoveTarget = false,
  });

  final VerifiedOutputOwnership ownership;
  final int amountZat;
  final String? poolLabel;

  /// Null when the verified projection does not include an output address.
  final String? address;
  final VerifiedMemoFacts? memo;
  final String? ownershipNote;

  /// Original typed native facts, absent in aggregate-only projections.
  final SpendOutputRole? role;
  final SpendAddressKind? addressKind;

  /// Set only from the validated Orchard-to-Ironwood destination classifier.
  final bool isMoveTarget;
}

@immutable
class VerifiedValueFlowFacts {
  VerifiedValueFlowFacts({
    required this.source,
    required List<VerifiedValueOutput> outputs,
    required this.networkFeeZat,
    this.action = ScreenCopy.send,
    this.headlineAmountZat,
    this.externalDebitZat,
    this.crossPoolAmountsPublic = false,
    this.showResult = true,
    this.showFee = true,
  }) : outputs = List.unmodifiable(outputs);

  final VerifiedValueSource source;
  final List<VerifiedValueOutput> outputs;
  final int networkFeeZat;
  final String action;
  final int? headlineAmountZat;
  final int? externalDebitZat;
  final bool crossPoolAmountsPublic;
  final bool showResult;
  final bool showFee;
}

/// Presents a native-verified transaction, without granting signing authority.
/// Pool/ownership facts are supplied by adapters; address prefixes prove neither.
class VerifiedValueFlow extends StatelessWidget {
  const VerifiedValueFlow({
    super.key,
    required this.facts,
    this.supportDetails,
    this.detailsContent,
    this.detailsSemanticsIdentifier,
    this.compact = false,
    this.showAccountName = true,
  });
  final VerifiedValueFlowFacts facts;
  final Widget? supportDetails;
  final Widget? detailsContent;
  final String? detailsSemanticsIdentifier;
  final bool compact;
  final bool showAccountName;

  @override
  Widget build(BuildContext context) {
    final recipients = facts.outputs
        .where((o) => o.ownership == VerifiedOutputOwnership.recipient)
        .toList();
    final retained = facts.outputs
        .where((o) => o.ownership == VerifiedOutputOwnership.retained)
        .toList();
    final destinations = recipients.isNotEmpty ? recipients : retained;
    final destinationPools = destinations.map((o) => o.poolLabel).toSet();
    final destinationPool = destinationPools.length == 1
        ? destinationPools.single
        : null;
    final amount =
        facts.headlineAmountZat ??
        destinations.fold<int>(0, (sum, o) => sum + o.amountZat);
    final publicRecipient = recipients.any(
      (o) => o.poolLabel == ScreenCopy.transparent,
    );
    final publicRetained = retained.any(
      (o) => o.poolLabel == ScreenCopy.transparent,
    );
    final knownRecipientPools = recipients.every((o) => o.poolLabel != null);
    final publicSource =
        facts.source.hasPublicInputs ||
        facts.source.poolLabel?.contains(ScreenCopy.transparent) == true;
    final privatePayment =
        recipients.isNotEmpty &&
        !publicRecipient &&
        knownRecipientPools &&
        !publicSource &&
        !publicRetained &&
        !facts.crossPoolAmountsPublic &&
        facts.source.poolLabel != null;
    final resultTitle = facts.action == ScreenCopy.shield
        ? ScreenCopy.becomesPrivate
        : facts.action == ScreenCopy.move
        ? ScreenCopy.movedWithinWallet
        : recipients.isEmpty
        ? ScreenCopy.staysInWallet
        : publicRecipient
        ? recipients.length == 1
              ? ScreenCopy.publicRecipient
              : ScreenCopy.includesPublicRecipient
        : publicSource || publicRetained
        ? ScreenCopy.includesPublicFunds
        : !knownRecipientPools
        ? ScreenCopy.checkedPayment
        : privatePayment
        ? ScreenCopy.privatePayment
        : recipients.length == 1
        ? ScreenCopy.shieldedRecipient
        : ScreenCopy.shieldedRecipients;
    final resultBody = facts.action == ScreenCopy.shield
        ? publicSource
              ? ScreenCopy.shieldingPublicSourceDetail
              : null
        : facts.action == ScreenCopy.move
        ? null
        : recipients.isEmpty
        ? null
        : publicRecipient
        ? recipients.length == 1
              ? ScreenCopy.publicRecipientDetail
              : ScreenCopy.publicRecipientsDetail
        : publicSource || publicRetained
        ? ScreenCopy.transparentAmountsDetail
        : !knownRecipientPools
        ? ScreenCopy.checkedDestinationDetail
        : privatePayment
        ? null
        : publicSource
        ? recipients.length == 1
              ? ScreenCopy.shieldedRecipientPublicSourceDetail
              : ScreenCopy.shieldedRecipientsPublicSourceDetail
        : facts.crossPoolAmountsPublic
        ? ScreenCopy.crossPoolDisclosure
        : ScreenCopy.shieldedRecipientUnknownPrivacyDetail;
    return Semantics(
      key: const ValueKey('verified-value-flow'),
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ReviewActionAmount(action: facts.action, amountZat: amount),
          SizedBox(height: compact ? VaultSpacing.xxs : VaultSpacing.lg),
          Semantics(
            key: const ValueKey('verified-value-source'),
            identifier: VaultSemanticIds.reviewSource,
            container: true,
            label: ScreenCopy.sourceSemantics(
              showAccountName
                  ? facts.source.accountLabel
                  : ScreenCopy.accountLabel,
              facts.source.amountLabel,
              ReviewCurrency.amount(context, facts.source.selectedInputZat),
              facts.source.poolLabel,
              facts.source.addressSourceLabel,
            ),
            child: ReviewRoute(
              compact: compact,
              source: showAccountName
                  ? facts.source.accountLabel
                  : ScreenCopy.accountLabel,
              sourcePool: facts.source.poolLabel,
              sourceAddressSourceLabel: facts.source.addressSourceLabel,
              sourceCaution: publicSource,
              internalMove: recipients.isEmpty,
              destinations: [
                if (destinations.isNotEmpty)
                  ReviewRouteNode(
                    label: recipients.isEmpty
                        ? facts.source.accountLabel
                        : recipients.length == 1
                        ? ScreenCopy.recipient
                        : ScreenCopy.recipients(recipients.length),
                    pool: destinationPool,
                    poolSemanticsLabel: destinationPool == null
                        ? null
                        : ScreenCopy.poolSemantics(
                            recipients.isEmpty
                                ? ScreenCopy.changePool
                                : ScreenCopy.recipientPool,
                            destinationPool,
                          ),
                  ),
              ],
            ),
          ),
          SizedBox(height: compact ? VaultSpacing.xs : VaultSpacing.md),
          ReviewValueBar(
            total: facts.source.selectedInputZat,
            segments: [
              for (final (i, output) in recipients.indexed)
                ReviewValueSegment(
                  label: recipients.length == 1
                      ? ScreenCopy.toRecipient
                      : ScreenCopy.recipientOf(i + 1, recipients.length),
                  amount: output.amountZat,
                  kind: ReviewSegmentKind.recipient,
                ),
              ReviewValueSegment(
                label: ScreenCopy.networkFee,
                amount: facts.networkFeeZat,
                kind: ReviewSegmentKind.fee,
                showLegend: facts.showFee,
              ),
              for (final (i, output) in retained.indexed)
                ReviewValueSegment(
                  label: retained.length == 1
                      ? ScreenCopy.backToYou
                      : ScreenCopy.backToYouOf(i + 1, retained.length),
                  amount: output.amountZat,
                  kind: ReviewSegmentKind.retained,
                  // An internal-only headline already states the retained
                  // amount. Keep its exact per-output facts in the details.
                  showLegend: recipients.isNotEmpty,
                ),
            ],
          ),
          SizedBox(height: compact ? VaultSpacing.xxs : VaultSpacing.md),
          if (facts.showResult) ...[
            ReviewResultBox(
              compact: compact,
              title: resultTitle,
              message: resultBody,
              caution: publicRecipient || publicSource || publicRetained,
            ),
            SizedBox(height: compact ? VaultSpacing.xxs : VaultSpacing.md),
          ],
          for (final (i, output) in recipients.indexed) ...[
            VerifiedRecipient(
              output: output,
              index: i,
              count: recipients.length,
              compact: compact,
              showAmountAndPool: recipients.length > 1,
            ),
            SizedBox(height: compact ? VaultSpacing.xxs : VaultSpacing.sm),
          ],
          if (facts.externalDebitZat case final debit?)
            VaultFactRow(
              label: ScreenCopy.intentTotal,
              semanticsIdentifier: VaultSemanticIds.reviewTotalDebit,
              valueChild: VaultAmountText(debit, style: VaultType.value),
            ),
          VaultDetailsRow(
            label: ScreenCopy.transactionDetails,
            reviewNavigation: true,
            leading: const VaultIcon(VaultGlyph.list),
            semanticsIdentifier: detailsSemanticsIdentifier,
            child:
                detailsContent ??
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ReviewDetailsSection(
                      title: ScreenCopy.funding,
                      children: [
                        VaultFactRow(
                          label: facts.source.amountLabel,
                          valueChild: VaultAmountText(
                            facts.source.selectedInputZat,
                            style: VaultType.value.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    ReviewDetailsSection(
                      title: ScreenCopy.outputs,
                      children: [VerifiedOutputDetails(outputs: facts.outputs)],
                    ),
                    ?supportDetails,
                    if (facts.outputs.any((o) => o.memo != null))
                      ReviewTechnicalDetails(
                        children: [
                          VerifiedOutputMemoDetails(outputs: facts.outputs),
                        ],
                      ),
                  ],
                ),
          ),
        ],
      ),
    );
  }
}

/// Exact output facts shared by detail layouts; ownership comes from native.
class VerifiedOutputDetails extends StatelessWidget {
  const VerifiedOutputDetails({
    super.key,
    required this.outputs,
    this.outputIndexOffset = 0,
  });
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;

  @override
  Widget build(BuildContext context) {
    final recipients = outputs
        .where((o) => o.ownership == VerifiedOutputOwnership.recipient)
        .toList();
    final retained = outputs
        .where((o) => o.ownership == VerifiedOutputOwnership.retained)
        .toList();
    String title(VerifiedValueOutput output) {
      if (output.role == SpendOutputRole.ownedInternal &&
          !output.isMoveTarget) {
        return ScreenCopy.change;
      }
      if (output.ownership == VerifiedOutputOwnership.recipient) {
        return ScreenCopy.recipientOrdinal(recipients.indexOf(output) + 1);
      }
      return retained.length == 1
          ? ScreenCopy.backToYou
          : ScreenCopy.backToYouOf(
              retained.indexOf(output) + 1,
              retained.length,
            );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, output) in outputs.indexed) ...[
          if (i > 0) const Divider(height: VaultSpacing.lg),
          VaultFactRow(
            key: ValueKey('verified-value-output-detail-$i'),
            label: title(output),
            labelChild: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  label: ScreenCopy.amountSemantics(
                    title(output),
                    ReviewCurrency.amount(context, output.amountZat),
                  ),
                  excludeSemantics: true,
                  child: Text(
                    title(output),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (output.ownership == VerifiedOutputOwnership.recipient &&
                    output.addressKind != null) ...[
                  const SizedBox(height: VaultSpacing.xxs),
                  ReviewInputAddressBadge(
                    kind: switch (output.addressKind!) {
                      SpendAddressKind.unified || SpendAddressKind.sapling =>
                        ReviewInputAddressKind.shielded,
                      SpendAddressKind.transparent =>
                        ReviewInputAddressKind.transparent,
                      SpendAddressKind.tex => ReviewInputAddressKind.tex,
                      SpendAddressKind.quantumSafe =>
                        ReviewInputAddressKind.quantumSafe,
                    },
                  ),
                ],
                if (output.poolLabel case final pool?)
                  Semantics(
                    label: ScreenCopy.poolSemantics(
                      output.isMoveTarget
                          ? ScreenCopy.destinationPool
                          : output.ownership == VerifiedOutputOwnership.retained
                          ? ScreenCopy.changePool
                          : ScreenCopy.recipientPool,
                      pool,
                    ),
                    excludeSemantics: true,
                    child: Text(pool),
                  ),
              ],
            ),
            valueChild: VaultAmountText(
              output.amountZat,
              style: VaultType.value,
            ),
          ),
          if (output.role != SpendOutputRole.ownedInternal &&
              output.ownershipNote != null)
            Text(output.ownershipNote!),
          if (output.address case final address?
              when output.ownership == VerifiedOutputOwnership.retained)
            VaultIdentifiedSemantics(
              identifier: VaultSemanticIds.reviewOutputAddress(
                outputIndexOffset + i,
              ),
              child: VaultChunkedValue(
                address,
                semanticsLabel: ScreenCopy.fullAddress(address),
              ),
            ),
        ],
      ],
    );
  }
}

class VerifiedOutputMemoDetails extends StatelessWidget {
  const VerifiedOutputMemoDetails({
    super.key,
    required this.outputs,
    this.outputIndexOffset = 0,
  });
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (i, output) in outputs.indexed)
        if (output.memo case final memo?) ...[
          Text(ScreenCopy.rawMemoOutput(outputIndexOffset + i + 1)),
          const Text(ScreenCopy.rawMemoBytes),
          ReviewMemoBytes(
            rawHex: memo.rawHex,
            outputIndex: outputIndexOffset + i,
            key: ValueKey(
              'verified-value-output-memo-bytes-${outputIndexOffset + i}',
            ),
          ),
          const SizedBox(height: VaultSpacing.md),
        ],
    ],
  );
}

/// Keeps complete verified recipient facts open in ordinary and round reviews.
class VerifiedRecipient extends StatelessWidget {
  const VerifiedRecipient({
    super.key,
    required this.output,
    required this.index,
    required this.count,
    required this.compact,
    this.semanticIndex,
    this.showAmountAndPool = false,
    this.asCard = false,
  });
  final VerifiedValueOutput output;
  final int index, count;
  final int? semanticIndex;
  final bool compact;
  final bool showAmountAndPool;
  final bool asCard;
  @override
  Widget build(BuildContext context) {
    final outputIndex = semanticIndex ?? index;
    if (asCard) {
      return VaultSurface(
        key: ValueKey('verified-recipient-card-$outputIndex'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              container: true,
              explicitChildNodes: true,
              identifier: VaultSemanticIds.reviewOutputPool(outputIndex),
              label: output.poolLabel == null
                  ? null
                  : ScreenCopy.poolSemantics(
                      ScreenCopy.recipientPool,
                      output.poolLabel!,
                    ),
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final style = VaultType.value.copyWith(fontSize: 15);
                  final label = Semantics(
                    key: ValueKey('verified-value-output-summary-$index'),
                    identifier: VaultSemanticIds.reviewOutputSummary(
                      outputIndex,
                    ),
                    label: ScreenCopy.amountSemantics(
                      ScreenCopy.recipientOf(index + 1, count),
                      ReviewCurrency.amount(context, output.amountZat),
                    ),
                    excludeSemantics: true,
                    child: Text(
                      [
                        ScreenCopy.recipientOf(index + 1, count),
                        ?output.poolLabel,
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 16,
                        height: 20 / 16,
                        color: context.secondaryText,
                      ),
                    ),
                  );
                  final amount = VaultAmountText(
                    output.amountZat,
                    style: style,
                  );
                  // A long amount at larger text does not fit beside its
                  // label. Stack it instead of clipping or shrinking it.
                  final painter = TextPainter(
                    text: TextSpan(
                      style: DefaultTextStyle.of(context).style
                          .merge(style)
                          .copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                      children: vaultAmountSpans(context, output.amountZat),
                    ),
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                    maxLines: 1,
                  )..layout();
                  final fits = painter.width <= bounds.maxWidth * .6;
                  painter.dispose();
                  if (!fits && !VaultFactRow.stacks(context, bounds.maxWidth)) {
                    return MergeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          label,
                          const SizedBox(height: VaultSpacing.xxs),
                          amount,
                        ],
                      ),
                    );
                  }
                  return VaultFactRow(
                    label: ScreenCopy.recipientOf(index + 1, count),
                    labelChild: label,
                    valueChild: amount,
                  );
                },
              ),
            ),
            if (output.addressKind == SpendAddressKind.tex)
              const Text(ScreenCopy.texAddress),
            const SizedBox(height: 10),
            if (output.address case final address?)
              VaultIdentifiedSemantics(
                key: ValueKey('verified-value-output-address-$index'),
                identifier: VaultSemanticIds.reviewOutputAddress(outputIndex),
                child: VaultChunkedValue(
                  address,
                  semanticsLabel: ScreenCopy.fullAddress(address),
                  style: VaultType.value.copyWith(
                    fontSize: 15,
                    height: 24 / 15,
                  ),
                ),
              ),
            if (output.ownershipNote case final note?) ...[
              const SizedBox(height: 6),
              Text(note, style: Theme.of(context).textTheme.bodyLarge),
            ],
            if (output.memo case final memo?) ...[
              const Padding(
                padding: EdgeInsets.only(top: 10, bottom: 10),
                child: Divider(height: 1),
              ),
              reviewMemoDisclosure(
                text: memo.displayText,
                style: Theme.of(context).textTheme.bodyMedium!
                    .copyWith(fontSize: 16, height: 22 / 16),
                shortContent: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      ScreenCopy.memo,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 2),
                    Semantics(
                      label: ScreenCopy.messageSemantics(memo.displayText),
                      excludeSemantics: true,
                      child: Text(
                        memoDirectionalText(memo.displayText),
                        semanticsLabel: memo.displayText,
                        textDirection: TextDirection.ltr,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(fontSize: 16, height: 22 / 16),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (output.poolLabel case final pool?) ...[
              const Divider(height: 1),
              VaultDisclosureRow(
                key: ValueKey('review-recipient-details-$outputIndex'),
                label: ScreenCopy.details,
                childrenPadding: EdgeInsets.zero,
                children: [
                  VaultFactRow(label: ScreenCopy.recipientPool, value: pool),
                ],
              ),
            ],
          ],
        ),
      );
    }
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        key: ValueKey('verified-value-output-$index'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: ValueKey('verified-value-output-summary-$index'),
            identifier: VaultSemanticIds.reviewOutputSummary(outputIndex),
            label: ScreenCopy.amountSemantics(
              count == 1
                  ? ScreenCopy.toRecipient
                  : ScreenCopy.recipientOf(index + 1, count),
              ReviewCurrency.amount(context, output.amountZat),
            ),
            excludeSemantics: true,
            child: Text(
              count == 1
                  ? ScreenCopy.toRecipient
                  : ScreenCopy.recipientOf(index + 1, count),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (showAmountAndPool)
            Semantics(
              container: true,
              explicitChildNodes: true,
              identifier: VaultSemanticIds.reviewOutputPool(outputIndex),
              label: output.poolLabel == null
                  ? null
                  : ScreenCopy.poolSemantics(
                      ScreenCopy.recipientPool,
                      output.poolLabel!,
                    ),
              child: VaultFactRow(
                label: output.poolLabel ?? ScreenCopy.amount,
                valueChild: VaultAmountText(
                  output.amountZat,
                  style: VaultType.value,
                ),
              ),
            ),
          if (output.ownershipNote case final note?) Text(note),
          if (output.address case final address?)
            VaultIdentifiedSemantics(
              identifier: VaultSemanticIds.reviewOutputAddress(outputIndex),
              child: Container(
                key: ValueKey('verified-value-output-address-$index'),
                margin: const EdgeInsets.only(top: 6),
                padding: EdgeInsets.all(compact ? 8 : 12),
                decoration: BoxDecoration(
                  color: context.groupedSurface,
                  borderRadius: BorderRadius.circular(VaultRadii.surface),
                ),
                child: VaultChunkedValue(
                  address,
                  semanticsLabel: ScreenCopy.fullAddress(address),
                ),
              ),
            ),
          if (output.memo case final memo?)
            Semantics(
              label: ScreenCopy.messageSemantics(memo.displayText),
              excludeSemantics: true,
              child: Container(
                margin: const EdgeInsets.only(top: 8),
                padding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: compact ? 6 : 8,
                ),
                decoration: BoxDecoration(
                  color: context.groupedSurface,
                  borderRadius: BorderRadius.circular(VaultRadii.surface),
                ),
                child: Text(
                  memoDirectionalText(memo.displayText),
                  semanticsLabel: memo.displayText,
                  textDirection: TextDirection.ltr,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Reuses the shared disclosure only when the existing memo needs more than
/// two lines. The full escaped text remains available to accessibility.
/// The caller supplies [disclosurePadding] when its short row owns its inset.
Widget reviewMemoDisclosure({
  required String text,
  required TextStyle style,
  required Widget shortContent,
  String label = ScreenCopy.memo,
  bool summaryRow = false,
  EdgeInsetsGeometry disclosurePadding = EdgeInsets.zero,
}) => LayoutBuilder(
  builder: (context, bounds) {
    if (text == ScreenCopy.intentNone || text == ScreenCopy.memoDataDetails) {
      return shortContent;
    }
    final stacked = summaryRow && VaultFactRow.stacks(context, bounds.maxWidth);
    final valueWidth = summaryRow && !stacked
        ? (bounds.maxWidth - 12) * 2 / 3
        : bounds.maxWidth;
    final visibleText = memoDirectionalText(text);
    final painter = TextPainter(
      text: TextSpan(text: visibleText, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 2,
    )..layout(maxWidth: valueWidth);
    final long = painter.didExceedMaxLines;
    painter.dispose();
    if (!long) return shortContent;
    final title = Text(
      label,
      style: style.copyWith(color: context.secondaryText),
    );
    // Indexed batch labels can fill the disclosure width by themselves.
    // Stack only the disclosure so the two-line memo threshold is unchanged.
    final stackPreview = stacked || (summaryRow && label != ScreenCopy.memo);
    final preview = Text(
      visibleText,
      style: style,
      semanticsLabel: text,
      textDirection: TextDirection.ltr,
      textAlign: stackPreview ? TextAlign.start : TextAlign.end,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    return VaultDisclosureRow(
      tilePadding: disclosurePadding,
      childrenPadding: disclosurePadding.add(
        const EdgeInsetsDirectional.only(end: 28, bottom: 14),
      ),
      title: title,
      collapsedTitle: stackPreview
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [title, const SizedBox(height: 4), preview],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                const SizedBox(width: 12),
                Expanded(child: preview),
              ],
            ),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          visibleText,
          style: style,
          semanticsLabel: text,
          textDirection: TextDirection.ltr,
        ),
      ],
    );
  },
);

/// Keeps the exact memo available while folding only its trailing zero padding.
class ReviewMemoBytes extends StatelessWidget {
  const ReviewMemoBytes({super.key, required this.rawHex, this.outputIndex});

  final String rawHex;
  final int? outputIndex;

  @override
  Widget build(BuildContext context) {
    var visibleEnd = rawHex.length;
    while (visibleEnd >= 2 &&
        rawHex.substring(visibleEnd - 2, visibleEnd) == '00') {
      visibleEnd -= 2;
    }
    final trailingZeroBytes = (rawHex.length - visibleEnd) ~/ 2;
    if (trailingZeroBytes == 0) {
      return VaultChunkedValue(
        rawHex,
        semanticsLabel: ScreenCopy.rawMemoBytesSemantics(rawHex),
      );
    }

    final prefix = rawHex.substring(0, visibleEnd);
    final byteCount = rawHex.length ~/ 2;
    final summarySemantics = prefix.isEmpty
        ? ScreenCopy.rawZeroMemoBytes(trailingZeroBytes)
        : ScreenCopy.rawMemoPrefixWithZeroBytes(prefix, trailingZeroBytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: summarySemantics,
          excludeSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (prefix.isNotEmpty) VaultChunkedValue(prefix),
              Text(ScreenCopy.addedZeroBytes(trailingZeroBytes)),
            ],
          ),
        ),
        VaultIdentifiedSemantics(
          identifier: outputIndex == null
              ? VaultSemanticIds.reviewMemoExpand
              : VaultSemanticIds.reviewOutputMemoExpand(outputIndex!),
          child: VaultDisclosureRow(
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            title: Text(ScreenCopy.showAllMemoBytes(byteCount)),
            children: [
              Semantics(
                container: true,
                label: ScreenCopy.rawMemoBytesSemantics(rawHex),
                excludeSemantics: true,
                child: VaultChunkedValue(
                  rawHex,
                  key: const ValueKey('review-memo-bytes-full'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
