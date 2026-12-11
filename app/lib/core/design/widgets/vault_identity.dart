import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import 'vault_components.dart' show VaultFactRow;

/// Current display metadata, also captured by modal routes. Never an admission.
class VaultIdentityScope extends InheritedTheme {
  const VaultIdentityScope({
    super.key,
    required this.name,
    required this.shortId,
    required super.child,
  });
  final String name;
  final String? shortId;
  static VaultIdentityScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultIdentityScope>();
  @override
  bool updateShouldNotify(VaultIdentityScope oldWidget) =>
      name != oldWidget.name || shortId != oldWidget.shortId;
  @override
  Widget wrap(BuildContext context, Widget child) =>
      VaultIdentityScope(name: name, shortId: shortId, child: child);
}

class VaultShortId extends StatelessWidget {
  const VaultShortId({super.key, required this.value});
  final String value;
  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Vault ID ${value.replaceAll(' ', '').split('').join(' ')}',
    excludeSemantics: true,
    child: Text(
      value,
      style: context.type.callout.copyWith(
        color: context.colors.inkSecondary,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}

/// Two-line fact value using the board's fact 16/22 and callout 16/22.
class VaultIdentityValue extends StatelessWidget {
  const VaultIdentityValue({
    super.key,
    required this.fallbackName,
    this.alignEnd = true,
  });
  final String fallbackName;
  final bool alignEnd;
  @override
  Widget build(BuildContext context) {
    final identity = VaultIdentityScope.maybeOf(context);
    final end =
        alignEnd &&
        !VaultFactRow.stacks(context, MediaQuery.sizeOf(context).width);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: end
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Text(
          identity?.name ?? fallbackName,
          style: context.type.callout.copyWith(
            color: context.colors.ink,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (identity?.shortId case final id?) VaultShortId(value: id),
      ],
    );
  }
}
