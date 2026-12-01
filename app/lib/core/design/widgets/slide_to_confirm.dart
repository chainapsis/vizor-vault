// Adapted from Nikita's Vault UI: lib/core/widgets/slide_to_confirm.dart.
// Source SHA-256: 89f7fb15e2f7c5810a9b4bb12da7521e44b7b61edb8bb5e338f4851e4f4f3ed3.
import 'package:flutter/widgets.dart';

import 'slide_to_approve.dart';

/// Uses the same deliberate pointer, keyboard and accessibility admission as
/// the existing immutable review. Visual settlement never calls the action.
class SlideToConfirm extends StatelessWidget {
  const SlideToConfirm({
    super.key,
    required this.binding,
    required this.label,
    this.onConfirmed,
    this.destructive = false,
  });

  final String binding;
  final String label;
  final VoidCallback? onConfirmed;
  final bool destructive;

  @override
  Widget build(BuildContext context) => SlideToApprove(
    binding: binding,
    onCompleted: onConfirmed ?? _disabled,
    enabled: onConfirmed != null,
    label: label,
    foundationAppearance: true,
    tone: destructive ? ApprovalTone.destructive : ApprovalTone.signing,
  );

  static void _disabled() {}
}
