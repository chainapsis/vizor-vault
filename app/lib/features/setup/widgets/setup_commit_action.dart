import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_button.dart';

/// The caller supplies busy state after native has accepted the commit.
class SetupCommitAction extends StatelessWidget {
  const SetupCommitAction.save({
    super.key,
    required this.busy,
    required this.onPressed,
  }) : _label = 'Save vault',
       _identifier = VaultSemanticIds.setupBackupSave;

  const SetupCommitAction.restore({
    super.key,
    required this.busy,
    required this.onPressed,
  }) : _label = 'Continue',
       _identifier = 'vault.recovery.input.continue';

  final bool busy;
  final VoidCallback? onPressed;
  final String _label;
  final String _identifier;

  @override
  Widget build(BuildContext context) {
    if (!busy) {
      return VaultButton(
        identifier: _identifier,
        label: _label,
        onPressed: onPressed,
      );
    }
    final c = context.colors;
    return Semantics(
      identifier: VaultSemanticIds.setupCommitBusy,
      button: true,
      enabled: false,
      liveRegion: true,
      label: _label,
      value: 'Protecting your vault',
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(minHeight: 54),
        width: double.infinity,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        decoration: ShapeDecoration(
          color: c.primary,
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: c.onPrimary,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                _label,
                textAlign: TextAlign.center,
                style: context.type.headline.copyWith(color: c.onPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
