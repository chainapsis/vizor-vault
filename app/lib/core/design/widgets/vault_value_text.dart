part of 'vault_components.dart';

/// Raw memo bytes in four-character groups with alternating shade. Lines break
/// only between groups; semantics read the original value. No selection or
/// clipboard. Addresses use AddressBlock, which never groups.
class VaultChunkedValue extends StatelessWidget {
  const VaultChunkedValue(this.value, {super.key});

  final String value;

  static List<String> groups(String value) => [
    for (var index = 0; index < value.length; index += 4)
      value.substring(index, math.min(index + 4, value.length)),
  ];

  @override
  Widget build(BuildContext context) {
    final parts = groups(value);
    final primary = Theme.of(context).colorScheme.onSurface;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text.rich(
        TextSpan(
          style: VaultType.value,
          children: [
            for (var i = 0; i < parts.length; i++)
              TextSpan(
                text: i == parts.length - 1 ? parts[i] : '${parts[i]} ',
                style: VaultType.value.copyWith(
                  color: i.isOdd ? context.colors.inkSecondary : primary,
                ),
              ),
          ],
        ),
        textAlign: TextAlign.start,
        softWrap: true,
        overflow: TextOverflow.visible,
        semanticsLabel: value,
      ),
    );
  }
}
