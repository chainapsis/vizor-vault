import 'package:flutter/material.dart';

import 'haze_components.dart';
import 'copy/screen_copy.dart';
import 'slide_to_approve.dart';
import 'task_components.dart';

/// Shares the deliberate reveal gesture without owning keys or authentication.
class RevealConsent extends StatefulWidget {
  const RevealConsent({
    super.key,
    required this.title,
    required this.heading,
    this.description,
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
      appBar: hazeAppBar(context, title: Text(widget.title)),
      body: SafeArea(
        child: HazePage(
          child:
              widget.body ??
              HazeShortStatusLayout(
                child: Column(
                  key: const ValueKey('reveal-consent-content'),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.heading,
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 12),
                    HazeScopeLine(
                      labels: widget.scopeLabels,
                      cautionLabels: widget.cautionLabels,
                    ),
                    const SizedBox(height: 12),
                    if (widget.description case final description?) ...[
                      Text(description),
                      const SizedBox(height: 20),
                    ],
                    HazeNotice(
                      tone: HazeNoticeTone.caution,
                      title: widget.warning,
                    ),
                    const SizedBox(height: 12),
                    HazeDetailsRow(
                      label: ScreenCopy.details,
                      semanticsIdentifier: widget.detailsSemanticsIdentifier,
                      child: widget.details,
                    ),
                    if (widget.status case final status?) ...[
                      const SizedBox(height: 12),
                      status,
                    ],
                    ?widget.supportDetails,
                  ],
                ),
              ),
        ),
      ),
      bottomNavigationBar: ReviewApprovalDock(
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
}
