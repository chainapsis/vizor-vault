import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/native/credential_operation_contract.dart';

/// Public artwork only. Never mount an input, review or wallet in this subtree.
class BiometricBackdrop extends StatelessWidget {
  const BiometricBackdrop({
    super.key,
    required this.name,
    required this.feedback,
    required this.onRetry,
    this.onCancel,
  });

  static const _markSize = 88.0;

  final String name;
  final CredentialFeedback? feedback;
  final VoidCallback onRetry;
  final VoidCallback? onCancel;

  String? get _status => switch (feedback) {
    CredentialFeedback.biometricsLockedOut =>
      'Unlock your device with its passcode, then try again.',
    CredentialFeedback.faceIDUnavailable ||
    CredentialFeedback.touchIDUnavailable ||
    CredentialFeedback.biometricsUnavailable => 'Biometrics are unavailable. Check access for Vizor Vault in Settings, then try again.',
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final retry = feedback != null;
    final brand = ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Image.asset(
        'assets/marks/vault-lock.webp',
        excludeFromSemantics: true,
        width: _markSize,
        height: _markSize,
      ),
    );
    return BlockSemantics(
      child: FocusScope(
        autofocus: true,
        descendantsAreFocusable: retry,
        child: Scaffold(
          backgroundColor: colors.canvas,
          resizeToAvoidBottomInset: false,
          body: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.topCenter,
                radius: 0.9,
                colors: [
                  colors.accent.withValues(alpha: dark ? 0.20 : 0.14),
                  colors.accent.withValues(alpha: 0),
                ],
              ),
            ),
            child: retry
                ? LayoutBuilder(
                    builder: (context, bounds) =>
                        _retryLayout(context, brand, bounds.maxHeight),
                  )
                : Center(child: brand),
          ),
        ),
      ),
    );
  }

  Widget _retryLayout(BuildContext context, Widget brand, double height) {
    // Reserve the lower half from the mark's bottom edge. A taller dock
    // moves the mark up only as needed, then the whole surface scrolls.
    final dockHeight = (height - _markSize) / 2;
    return SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: onCancel == null
                      ? null
                      : CloseButtonRound(
                          identifier: VaultSemanticIds.actionCancel,
                          semanticLabel: 'Cancel',
                          onPressed: onCancel,
                        ),
                ),
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                brand,
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: dockHeight.clamp(0, height),
                  ),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    heightFactor: 1,
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                        child: _retryDock(context),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _retryDock(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 440),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_status case final status?) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              status,
              textAlign: TextAlign.center,
              style: context.type.body.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
        VaultButton(
          identifier: VaultSemanticIds.actionRetry,
          label: 'Try $name again',
          onPressed: onRetry,
        ),
      ],
    ),
  );
}
