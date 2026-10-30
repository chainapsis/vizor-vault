import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/vault_icon.dart';

export 'package:vault/ui/vault_icon.dart' show VaultGlyph, VaultIcon;

Finder findVaultIcon(VaultGlyph glyph) => find.byWidgetPredicate(
  (widget) => widget is VaultIcon && widget.glyph == glyph,
  description: 'VaultIcon($glyph)',
);

Finder findWidgetWithVaultIcon(Type type, VaultGlyph glyph) =>
    find.ancestor(of: findVaultIcon(glyph), matching: find.byType(type));
