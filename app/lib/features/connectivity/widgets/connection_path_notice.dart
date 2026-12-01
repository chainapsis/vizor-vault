import 'package:material_ui/material_ui.dart';

import '../native/connection_state_client.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/vault_icon.dart';

class ConnectionPathNotice extends StatelessWidget {
  const ConnectionPathNotice(this.observation, {super.key});

  final ConnectionObservation observation;

  @override
  Widget build(BuildContext context) {
    final text = ModelCopy.connectionPath(observation);
    if (text == null) return const SizedBox.shrink();
    final detected = observation.warningCauses.contains(
      ConnectionWarningCause.networkDetected,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        liveRegion: true,
        child: detected
            ? VaultCautionCard(text: text)
            : Text(
                text,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: context.secondaryText),
              ),
      ),
    );
  }
}

/// A measured connection fact. Unknown stays explicit and an active risk uses
/// the existing caution role without turning the row into a settings action.
class ConnectionFactRow extends StatelessWidget {
  const ConnectionFactRow({
    super.key,
    required this.label,
    required this.value,
    this.attention = false,
  });

  final String label, value;
  final bool attention;

  @override
  Widget build(BuildContext context) {
    final color = attention ? context.warningMark : context.secondaryText;
    return Semantics(
      container: true,
      label: label,
      value: value,
      excludeSemantics: true,
      child: VaultFactRow(
        label: label,
        valueChild: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (attention) ...[
              VaultIcon(VaultGlyph.warning, size: 16, color: color),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: color, fontSize: 16, height: 22 / 16),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
