import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import 'vault_components.dart' show VaultFactRow;
import '../../l10n/vault_l10n.dart';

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

  static VaultIdentityScope of(BuildContext context) {
    final scope = maybeOf(context);
    assert(
      scope != null,
      'VaultIdentityScope.of() requires a VaultIdentityScope ancestor.',
    );
    return scope!;
  }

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
    label: l10n.vaultIdSpoken(value.replaceAll(' ', '').split('').join(' ')),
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

/// Two-line identity; review cards inherit the same value style as their siblings.
class VaultIdentityValue extends StatelessWidget {
  const VaultIdentityValue({
    super.key,
    required this.fallbackName,
    this.alignEnd = true,
    this.inheritNameStyle = false,
  });
  final String fallbackName;
  final bool alignEnd;
  final bool inheritNameStyle;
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
          style: inheritNameStyle
              ? DefaultTextStyle.of(context).style
              : context.type.callout.copyWith(
                  color: context.colors.ink,
                  fontWeight: FontWeight.w500,
                ),
        ),
        if (identity?.shortId case final id?) VaultShortId(value: id),
      ],
    );
  }
}
