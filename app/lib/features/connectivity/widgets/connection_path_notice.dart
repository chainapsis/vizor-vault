import 'package:material_ui/material_ui.dart';

import '../native/connection_state_client.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/model_copy.dart';

class ConnectionPathNotice extends StatelessWidget {
  const ConnectionPathNotice(this.observation, {super.key});

  final ConnectionObservation observation;

  @override
  Widget build(BuildContext context) {
    final text = ModelCopy.connectionPath(observation);
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: context.secondaryText),
        ),
      ),
    );
  }
}
