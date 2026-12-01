// Adapted from Nikita’s Vault UI: lib/core/theme/theme.dart.
// Source SHA-256: ef2a170fd0d7e1ef77526523c40fd23440b78a66313cafcc51a6222237248451.
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';
import 'typography.dart';

/// Vault design tokens carried on [ThemeData].
class VaultTheme extends ThemeExtension<VaultTheme> {
  const VaultTheme({required this.colors, required this.text});

  final VaultColors colors;
  final VaultType text;

  @override
  VaultTheme copyWith({VaultColors? colors, VaultType? text}) =>
      VaultTheme(colors: colors ?? this.colors, text: text ?? this.text);

  @override
  VaultTheme lerp(covariant VaultTheme? other, double t) =>
      (other == null || t < 0.5) ? this : other;
}

extension VaultThemeContext on BuildContext {
  VaultTheme get vault => Theme.of(this).extension<VaultTheme>()!;
  VaultColors get colors => vault.colors;
  VaultType get type => vault.text;
}
