part of 'slide_to_approve.dart';

/// Shared sensitive-decision dock; the owner supplies the immutable binding.
class ReviewApprovalDock extends StatelessWidget {
  const ReviewApprovalDock({
    super.key,
    required this.binding,
    required this.onCompleted,
    required this.onCancel,
    this.enabled = true,
    this.showCancel = true,
    this.summary,
    this.supportDetails,
    this.progressLabel,
    this.progressDescription,
    this.onProgressChanged,
    this.label = ScreenCopy.slideToSign,
    this.compactLabel,
    this.cancelLabel = ScreenCopy.cancelRequest,
    this.tone = ApprovalTone.signing,
    this.presentationLabel,
    this.foundationAppearance = false,
    this.currentReviewAppearance = false,
    this.approvalSemanticsIdentifier,
    this.cancelSemanticsIdentifier,
  });

  final String binding;
  final VoidCallback onCompleted;
  final VoidCallback onCancel;
  final bool enabled;
  final bool showCancel;
  final Widget? summary;
  final Widget? supportDetails;
  final String? progressLabel, progressDescription;
  final String label;
  final String? compactLabel;
  final String? presentationLabel;
  final bool foundationAppearance;
  final bool currentReviewAppearance;
  final String cancelLabel;
  final ApprovalTone tone;
  final ValueChanged<double>? onProgressChanged;
  final String? approvalSemanticsIdentifier;
  final String? cancelSemanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final cancel = Semantics(
      identifier: cancelSemanticsIdentifier,
      button: true,
      label: cancelLabel,
      onTap: onCancel,
      child: ExcludeSemantics(
        child: Material(
          key: const ValueKey('review-cancel-request'),
          color: context.raisedSurface,
          borderRadius: BorderRadius.circular(VaultRadii.pill),
          child: InkWell(
            borderRadius: BorderRadius.circular(VaultRadii.pill),
            onTap: onCancel,
            child: SizedBox.square(
              dimension: VaultSizing.iconTarget,
              child: const VaultIcon(VaultGlyph.close),
            ),
          ),
        ),
      ),
    );
    final approval = progressLabel == null
        ? SlideToApprove(
            binding: binding,
            onCompleted: onCompleted,
            enabled: enabled,
            label: label,
            compactLabel: compactLabel,
            presentationLabel: presentationLabel,
            foundationAppearance: foundationAppearance,
            currentReviewAppearance: currentReviewAppearance,
            tone: tone,
            onProgressChanged: onProgressChanged,
            semanticsIdentifier: approvalSemanticsIdentifier,
          )
        : Container(
            key: const ValueKey('review-approval-progress'),
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(VaultRadii.approval),
            ),
            child: Semantics(
              liveRegion: true,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      progressLabel!,
                      textAlign: TextAlign.center,
                      style: VaultType.action.copyWith(
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summary case final summary?) ...[
          summary,
          const SizedBox(height: VaultSpacing.sm),
        ],
        Row(
          children: [
            if (showCancel) ...[
              cancel,
              SizedBox(
                width: usesCompactConsentLayout(context)
                    ? VaultSpacing.xs
                    : VaultSpacing.sm,
              ),
            ],
            Expanded(child: approval),
          ],
        ),
        if (progressLabel != null && progressDescription != null) ...[
          const SizedBox(height: 10),
          Text(
            progressDescription!,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: context.secondaryText),
          ),
        ],
      ],
    );
    final actions = supportDetails == null
        ? content
        : VaultSupportActions(details: supportDetails, actions: [content]);
    return foundationAppearance && !currentReviewAppearance
        ? Dock(children: [actions])
        : VaultActionDock(child: actions);
  }
}
