import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon_paths.g.dart'
    show vaultIconPath;

void main() {
  Future<void> mount(
    WidgetTester tester, {
    IconThemeData theme = const IconThemeData(
      size: 18,
      color: Color(0x80336699),
      opacity: .5,
    ),
    Color? color,
    double? size,
    String? label,
    double scale = 1,
    TextDirection direction = TextDirection.ltr,
    VaultGlyph glyph = VaultGlyph.wallet,
  }) => tester.pumpWidget(
    Directionality(
      textDirection: direction,
      child: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: IconTheme(
          data: theme,
          child: Center(
            child: VaultIcon(
              glyph,
              size: size,
              color: color,
              semanticLabel: label,
            ),
          ),
        ),
      ),
    ),
  );

  Finder paint() => find.descendant(
    of: find.byType(VaultIcon),
    matching: find.byType(CustomPaint),
  );

  testWidgets(
    'inherits icon size and multiplies color alpha by theme opacity',
    (tester) async {
      await mount(tester);
      expect(tester.getSize(find.byType(VaultIcon)), const Size.square(18));
      expect(
        tester.widget<Icon>(find.byType(Icon)).color,
        const Color(0x40336699),
      );
      expect(tester.widget<Icon>(find.byType(Icon)).icon, VaultIcons.wallet);
      await mount(tester, color: const Color(0x806699CC), size: 28);
      expect(tester.getSize(find.byType(VaultIcon)), const Size.square(28));
      expect(
        tester.widget<Icon>(find.byType(Icon)).color,
        const Color(0x406699CC),
      );
    },
  );

  testWidgets(
    'applies inherited text scaling only when requested by IconTheme',
    (tester) async {
      await mount(tester, scale: 2);
      expect(tester.getSize(find.byType(VaultIcon)), const Size.square(18));
      await mount(
        tester,
        scale: 2,
        theme: const IconThemeData(
          size: 18,
          color: Colors.black,
          applyTextScaling: true,
        ),
      );
      expect(tester.getSize(find.byType(VaultIcon)), const Size.square(36));
    },
  );

  testWidgets('keeps explicit semantics and leaves decorative icons unnamed', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await mount(tester, label: 'Back');
    expect(find.bySemanticsLabel('Back'), findsOneWidget);
    expect(tester.getSemantics(find.bySemanticsLabel('Back')).label, 'Back');
    await mount(tester);
    expect(find.bySemanticsLabel('Back'), findsNothing);
    expect(find.bySemanticsLabel('wallet'), findsNothing);
    semantics.dispose();
  });

  testWidgets(
    'mirrors existing directional glyphs without mutating shared paths',
    (tester) async {
      for (final glyph in [
        VaultGlyph.back,
        VaultGlyph.arrowRight,
        VaultGlyph.list,
      ]) {
        final path = vaultIconPath(glyph);
        final bounds = path.getBounds();
        await mount(tester, glyph: glyph, direction: TextDirection.rtl);
        if (glyph == VaultGlyph.list) {
          expect(
            paint(),
            paints
              ..translate(x: 24, y: 0)
              ..scale(x: -1, y: 1)
              ..path(),
          );
        } else {
          final icon = tester.widget<Icon>(find.byType(Icon));
          expect(icon.icon!.matchTextDirection, isTrue);
          final flip = find.descendant(
            of: find.byType(Icon),
            matching: find.byType(Transform),
          );
          expect(tester.widget<Transform>(flip).transform.entry(0, 0), -1);
        }
        expect(vaultIconPath(glyph), same(path));
        expect(path.getBounds(), bounds);
      }
    },
  );

  testWidgets('repaints when inherited tint changes', (tester) async {
    await mount(tester);
    final before = tester.widget<Icon>(find.byType(Icon)).color;
    await mount(
      tester,
      theme: const IconThemeData(size: 18, color: Colors.red),
    );
    final after = tester.widget<Icon>(find.byType(Icon)).color;
    expect(after, isNot(before));
    expect(after!.toARGB32(), Colors.red.toARGB32());
  });
}
