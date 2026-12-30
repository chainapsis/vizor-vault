part of 'slide_to_approve.dart';

/// Shared sensitive-decision dock; the owner supplies the immutable binding.
class ReviewApprovalDock extends StatelessWidget {
  const ReviewApprovalDock({
    super.key,
    required this.binding,
    required this.onCompleted,
    this.enabled = true,
    this.summary,
    this.supportDetails,
    this.progressLabel,
    this.progressDescription,
    this._label,
    this.tone = ApprovalTone.signing,
    this.presentationLabel,
    this.approvalSemanticsIdentifier,
  });

  final String binding;
  final VoidCallback onCompleted;
  final bool enabled;
  final Widget? summary;
  final Widget? supportDetails;
  final String? progressLabel, progressDescription;

  final String? _label;
  String get label => _label ?? ScreenCopy.slideToSign;
  final String? presentationLabel;
  final ApprovalTone tone;
  final String? approvalSemanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final approval = progressLabel == null
        ? SlideToApprove(
            binding: binding,
            onCompleted: onCompleted,
            enabled: enabled,
            label: label,
            presentationLabel: presentationLabel,
            tone: tone,
            semanticsIdentifier: approvalSemanticsIdentifier,
          )
        : Container(
            key: const ValueKey('review-approval-progress'),
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(VaultRadius.approval),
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
          const SizedBox(height: VaultSpace.sm),
        ],
        VaultBodyReveal(identity: progressLabel != null, child: approval),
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
    return Dock(children: [actions]);
  }
}
