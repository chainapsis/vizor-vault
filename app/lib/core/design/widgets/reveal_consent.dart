import 'package:material_ui/material_ui.dart';

import 'vault_components.dart';
import 'vault_status_title.dart';
import 'scroll_affordance.dart';
import '../../copy/screen_copy.dart';
import 'slide_to_approve.dart';
import 'task_components.dart';
import 'vault_icon.dart';
import 'balanced_text.dart';
import 'review_parts.dart' show DetailsLink;
import '../theme/theme.dart';

enum RevealConsentPresentation { viewingAccess, recoveryWords }

/// Shares the deliberate reveal gesture without owning keys or authentication.
class RevealConsent extends StatefulWidget {
  const RevealConsent({
    super.key,
    required this.title,
    required this.heading,
    this.description,
    this.presentation = RevealConsentPresentation.viewingAccess,
    this.accountFacts,
    required this.warning,
    required this.scopeLabels,
    this.cautionLabels = const {},
    required this.binding,
    required this.label,
    this.compactLabel,
    required this.cancelLabel,
    required this.enabled,
    required this.onApproved,
    required this.onCancel,
    required this.details,
    this.body,
    this.status,
    this.supportDetails,
    this.screenSemanticsIdentifier,
    this.approvalSemanticsIdentifier,
    this.cancelSemanticsIdentifier,
    this.detailsSemanticsIdentifier,
  });

  final String title, heading, warning, binding;
  final RevealConsentPresentation presentation;
  final Widget? accountFacts;
  final String? description;
  final List<String> scopeLabels;
  final Set<String> cautionLabels;
  final String label, cancelLabel;
  final String? compactLabel;
  final bool enabled;
  final Future<void> Function() onApproved;
  final VoidCallback onCancel;
  final Widget details;
  final Widget? body, status, supportDetails;
  final String? screenSemanticsIdentifier;
  final String? approvalSemanticsIdentifier;
  final String? cancelSemanticsIdentifier;
  final String? detailsSemanticsIdentifier;

  @override
  State<RevealConsent> createState() => _RevealConsentState();
}

class _RevealConsentState extends State<RevealConsent> {
  int _attempt = 0;

  Future<void> _approve() async {
    if (!widget.enabled) return;
    try {
      await widget.onApproved();
    } finally {
      if (mounted) setState(() => _attempt++);
    }
  }

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: widget.screenSemanticsIdentifier,
    container: true,
    child: Scaffold(
      appBar: vaultAppBar(
        context,
        leadingWidth: 68,
        leadingPadding: const EdgeInsets.symmetric(horizontal: 10),
        title: widget.presentation == RevealConsentPresentation.recoveryWords
            ? const SizedBox.shrink()
            : Text(widget.title),
        trailing: VaultCloseButton(
          padding: const EdgeInsets.only(right: 16),
          onPressed: widget.onCancel,
          label: widget.cancelLabel,
          identifier: widget.cancelSemanticsIdentifier ?? 'vault.action.close',
        ),
      ),
      body: SafeArea(
        child: VaultPage(
          horizontalInset: 16,
          verticalInset: 0,
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: widget.body ?? _content(context),
          ),
        ),
      ),
      bottomNavigationBar: ReviewApprovalDock(
        showCancel: false,
        binding: '${widget.binding}-$_attempt',
        label: widget.label,
        compactLabel: widget.compactLabel,
        cancelLabel: widget.cancelLabel,
        tone: ApprovalTone.neutral,
        enabled: widget.enabled,
        onCompleted: _approve,
        onCancel: widget.onCancel,
        approvalSemanticsIdentifier: widget.approvalSemanticsIdentifier,
        cancelSemanticsIdentifier: widget.cancelSemanticsIdentifier,
      ),
    ),
  );
  Widget _content(BuildContext context) {
    final words =
        widget.presentation == RevealConsentPresentation.recoveryWords;
    final content = Column(
      key: const ValueKey('reveal-consent-content'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (words) ...[
          Center(
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Theme.of(context).colorScheme.surface,
              ),
              child: VaultIcon(
                VaultGlyph.key,
                size: 28,
                color: Theme.of(context).colorScheme.secondary,
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
        if (words)
          BalancedText(
            widget.heading,
            textAlign: TextAlign.center,
            style: context.type.title2,
          )
        else
          VaultStatusTitle(
            widget.heading,
            textAlign: words ? TextAlign.center : TextAlign.start,
          ),
        const SizedBox(height: 16),
        if (widget.description case final description?) ...[
          Text(description, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 24),
        ],
        if (words)
          Text(
            widget.warning,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          )
        else ...[
          widget.accountFacts ??
              VaultScopeLine(
                labels: widget.scopeLabels,
                cautionLabels: widget.cautionLabels,
              ),
          const SizedBox(height: 16),
          VaultCautionCard(text: widget.warning),
        ],
        const SizedBox(height: 20),
        if (words)
          DetailsLink(
            label: ScreenCopy.details,
            identifier: widget.detailsSemanticsIdentifier,
            onPressed: () => showVaultDetailsSheet<void>(
              context,
              title: ScreenCopy.details,
              child: widget.details,
            ),
          )
        else
          VaultSurface(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: VaultDetailsRow(
              label: ScreenCopy.details,
              reviewNavigation: !words,
              semanticsIdentifier: widget.detailsSemanticsIdentifier,
              child: widget.details,
            ),
          ),
        if (widget.status case final status?) ...[
          const SizedBox(height: 12),
          status,
        ],
        ?widget.supportDetails,
      ],
    );
    return words
        ? VaultShortStatusLayout(child: content)
        : ScrollAffordance(
            builder: (scroll) =>
                SingleChildScrollView(controller: scroll, child: content),
          );
  }
}
