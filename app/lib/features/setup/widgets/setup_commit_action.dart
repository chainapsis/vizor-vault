import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/l10n/vault_l10n.dart';

/// The caller supplies busy state after native has accepted the commit.
class SetupCommitAction extends StatelessWidget {
  const SetupCommitAction.save({
    super.key,
    required this.busy,
    required this.onPressed,
  }) : _saves = true,
       _identifier = VaultSemanticIds.setupBackupSave;

  const SetupCommitAction.restore({
    super.key,
    required this.busy,
    required this.onPressed,
  }) : _saves = false,
       _identifier = 'vault.recovery.input.continue';

  final bool busy;
  final VoidCallback? onPressed;
  final bool _saves;
  String get _label => _saves ? l10n.saveVault : l10n.continueAction;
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
      value: l10n.protectingYourVault,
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
            Flexible(
              child: Text(
                _saves ? l10n.saving : l10n.restoring,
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
