import 'package:material_ui/material_ui.dart';

/// Names a control subtree without replacing its existing semantics owner.
class VaultIdentifiedSemantics extends StatelessWidget {
  const VaultIdentifiedSemantics({
    super.key,
    required this.identifier,
    required this.child,
  });

  final String? identifier;
  final Widget child;

  @override
  Widget build(BuildContext context) => identifier == null
      ? child
      : Semantics(
          key: ValueKey<String>(identifier!),
          identifier: identifier,
          child: child,
        );
}
