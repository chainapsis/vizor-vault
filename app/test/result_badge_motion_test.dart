import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/warn_mark.dart';

import 'support/material_symbols_test_font.dart';

final _lightTheme = buildAppTheme(Brightness.light);
final _darkTheme = buildAppTheme(Brightness.dark);

Future<void> _pump(
  WidgetTester tester, {
  ResultTone tone = ResultTone.ok,
  IconData? icon,
  Duration? glyphDelay,
  double size = 72,
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.dark ? _darkTheme : _lightTheme,
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ResultBadge(
                tone: tone,
                icon: icon,
                glyphDelay: glyphDelay,
                size: size,
              ),
              TextButton(onPressed: () {}, child: const Text('Close')),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void _expectBadge(WidgetTester tester, {double size = 72}) {
  final badge = find.byType(ResultBadge);
  final widget = tester.widget<ResultBadge>(badge);
  final colors = tester.element(badge).colors;
  final (bg, fg, icon) = switch (widget.tone) {
    ResultTone.ok => (colors.okSoft, colors.ok, VaultIcons.check),
    ResultTone.warn => (colors.warn, colors.onWarn, VaultIcons.alert),
    ResultTone.danger => (colors.dangerSoft, colors.danger, VaultIcons.close),
    ResultTone.neutral => (
      colors.surfaceSunken,
      colors.inkSecondary,
      VaultIcons.more,
    ),
  };

  expect(tester.getSize(badge), Size.square(size));
  Finder inside(Type type) =>
      find.descendant(of: badge, matching: find.byType(type));

  final disc = inside(DecoratedBox);
  final glyph = inside(Icon);

  expect(inside(FadeTransition), findsNothing);
  expect(inside(ScaleTransition), findsNothing);
  expect(inside(ClipPath), findsNothing);
  expect(inside(ClipRect), findsNothing);
  expect(disc, findsOneWidget);
  expect(glyph, findsOneWidget);

  final mark = tester.widget<Icon>(glyph);
  expect(mark.icon, widget.icon ?? icon);
  expect(mark.size, size / 2);
  expect(mark.color, fg);

  final plate = tester.renderObject<RenderDecoratedBox>(disc);
  expect(
    plate,
    paints..circle(
      x: size / 2,
      y: size / 2,
      radius: size / 2,
      style: PaintingStyle.fill,
      color: bg,
    ),
  );
  expect(plate, paintsExactlyCountTimes(#drawCircle, 1));
  expect(plate, paintsExactlyCountTimes(#drawArc, 0));
  expect(
    tester.widget<TextButton>(find.byType(TextButton)).onPressed,
    isNotNull,
  );
}

void main() {
  setUpAll(loadMaterialSymbolsTestFont);

  for (final tone in ResultTone.values) {
    testWidgets('renders static disc and unclipped glyph for ${tone.name}', (
      tester,
    ) async {
      await _pump(tester, tone: tone);
      _expectBadge(tester);
      await tester.pump(const Duration(milliseconds: 500));
      _expectBadge(tester);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('renders static badge in dark theme for ${tone.name}', (
      tester,
    ) async {
      await _pump(tester, tone: tone, brightness: Brightness.dark);
      _expectBadge(tester);
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('compact notice size keeps glyph centered without animation', (
    tester,
  ) async {
    await _pump(
      tester,
      tone: ResultTone.neutral,
      icon: VaultIcons.infoI,
      glyphDelay: const Duration(milliseconds: 45),
      size: 40,
    );
    _expectBadge(tester, size: 40);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('switching tone or custom icon updates immediately', (
    tester,
  ) async {
    await _pump(tester, tone: ResultTone.ok);
    _expectBadge(tester);
    await _pump(tester, tone: ResultTone.danger, icon: VaultIcons.close);
    _expectBadge(tester);
    expect(find.byIcon(VaultIcons.close), findsOneWidget);
    expect(find.byIcon(VaultIcons.check), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('inline WarnMark remains static', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: _lightTheme,
        home: const Center(child: WarnMark()),
      ),
    );
    expect(tester.getSize(find.byType(WarnMark)), const Size(20, 20));
    await tester.pump(const Duration(milliseconds: 700));
    expect(tester.binding.transientCallbackCount, 0);
  });
}
