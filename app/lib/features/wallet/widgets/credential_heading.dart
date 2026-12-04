import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';

/// Public copy supplied by the route; never a credential or request parser.
class VaultCredentialHeading extends StatelessWidget {
  const VaultCredentialHeading({
    super.key,
    required this.instruction,
    required this.headline,
    this.error = false,
  });

  final String instruction, headline;
  final bool error;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        instruction,
        textAlign: TextAlign.center,
        style: context.type.titleSmall.copyWith(
          color: error ? context.colors.danger : context.colors.inkSecondary,
        ),
      ),
      const SizedBox(height: 10),
      Semantics(
        header: true,
        child: Text(
          headline,
          textAlign: TextAlign.center,
          style: context.type.title.copyWith(color: context.colors.ink),
        ),
      ),
    ],
  );
}
