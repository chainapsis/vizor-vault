import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../state/recovery_input_draft.dart';

class RecoveryEnteredWordsSheet extends StatelessWidget {
  const RecoveryEnteredWordsSheet({
    super.key,
    required this.draft,
    required this.onEdit,
    required this.onClose,
  });
  final RecoveryInputDraft draft;
  final ValueChanged<int> onEdit;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.sizeOf(context).height * .5,
    child: VaultSheetContents(
      title: 'Entered words',
      closeIdentifier: 'vault.recovery.input.closeEntered',
      onClose: onClose,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${draft.count} of 24 words entered',
            style: context.type.callout,
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, bounds) {
              final twoColumns =
                  bounds.maxWidth >=
                  280 * MediaQuery.textScalerOf(context).scale(1);
              return Column(
                children: [
                  for (var row = 0; row < (twoColumns ? 12 : 24); row++)
                    Row(
                      children: [
                        Expanded(child: _cell(context, row)),
                        if (twoColumns) ...[
                          const SizedBox(width: 20),
                          Expanded(child: _cell(context, row + 12)),
                        ],
                      ],
                    ),
                ],
              );
            },
          ),
        ],
      ),
    ),
  );

  Widget _cell(BuildContext context, int position) {
    final word = draft.wordAt(position);
    void edit() => onEdit(position);
    return Semantics(
      identifier: 'vault.recovery.input.entered.$position',
      label: 'Recovery word ${position + 1}',
      button: true,
      enabled: word != null,
      onTap: word != null ? edit : null,
      excludeSemantics: true,
      child: VaultButton.plain(
        label: '${position + 1}. ${word ?? '—'}',
        onPressed: word != null ? edit : null,
      ),
    );
  }
}
