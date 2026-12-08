import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';

/// Public help after a delayed protected-read closure; grants no retry authority.
class PhraseCloseHelpScreen extends StatefulWidget {
  const PhraseCloseHelpScreen({super.key});

  @override
  State<PhraseCloseHelpScreen> createState() => _PhraseCloseHelpScreenState();
}

class _PhraseCloseHelpScreenState extends State<PhraseCloseHelpScreen> {
  bool _showHelp = false;

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: 'vault.phrase.close_help',
    child: ResultScaffold(
      title: _showHelp
          ? 'If this view does not close'
          : 'This view is still closing',
      hero: const ResultBadge(tone: ResultTone.warn),
      detail: _showHelp
          ? 'Keep this phone offline. Close and reopen the app before trying again. Keep your written backup safe.'
          : 'Your secret passphrase is hidden. Wait for this view to close before starting another vault action.',
      handlesSystemBack: false,
      actions: [
        VaultButton(
          identifier: 'vault.phrase.close_help.action',
          label: _showHelp ? 'Back' : 'What can I do?',
          onPressed: () => setState(() => _showHelp = !_showHelp),
        ),
      ],
    ),
  );
}
