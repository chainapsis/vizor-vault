import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/vault_icon.dart';
import 'package:vault/ui/vault_icon_paths.g.dart' show vaultIconPath;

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
      expect(paint(), paints..path(color: const Color(0x40336699)));
      await mount(tester, color: const Color(0x806699CC), size: 28);
      expect(tester.getSize(find.byType(VaultIcon)), const Size.square(28));
      expect(paint(), paints..path(color: const Color(0x406699CC)));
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
        expect(
          paint(),
          paints
            ..translate(x: 24, y: 0)
            ..scale(x: -1, y: 1)
            ..path(),
        );
        expect(vaultIconPath(glyph), same(path));
        expect(path.getBounds(), bounds);
      }
    },
  );

  testWidgets('repaints when inherited tint changes', (tester) async {
    await mount(tester);
    final before = tester.widget<CustomPaint>(paint()).painter!;
    await mount(
      tester,
      theme: const IconThemeData(size: 18, color: Colors.red),
    );
    final after = tester.widget<CustomPaint>(paint()).painter!;
    expect(after.shouldRepaint(before), isTrue);
    expect(paint(), paints..path(color: Colors.red));
  });
}
