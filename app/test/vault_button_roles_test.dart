import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_circular_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_link.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);

  for (final brightness in Brightness.values) {
    testWidgets('link retains color target and tabular figures $brightness', (
      t,
    ) async {
      var calls = 0;
      const ink = Color(0xff684353);
      const disabledInk = Color(0xff908080);
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: Scaffold(
            body: Column(
              children: [
                VaultTextLink(
                  onPressed: () => calls++,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(96, 52),
                    foregroundColor: ink,
                    textStyle: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  child: const Text('Continue'),
                ),
                VaultTextLink(
                  onPressed: null,
                  style: TextButton.styleFrom(
                    disabledForegroundColor: disabledInk,
                  ),
                  child: const Text('Unavailable'),
                ),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final text = find.text('Continue');
      final style = DefaultTextStyle.of(t.element(text)).style;
      expect(style.fontSize, 16);
      expect(style.height, 22 / 16);
      expect(style.fontWeight, FontWeight.w600);
      expect(style.color, ink);
      expect(style.fontFeatures, contains(const FontFeature.tabularFigures()));
      expect(t.getSize(find.byType(TextButton).first).height, 52);
      expect(
        DefaultTextStyle.of(t.element(find.text('Unavailable'))).style.color,
        disabledInk,
      );
      await t.tap(text);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls, 2);
      await t.tap(find.text('Unavailable'));
      expect(calls, 2);
    });
  }

  testWidgets('round close keeps its outer target and activation contract', (
    t,
  ) async {
    var calls = 0;
    final semantics = t.ensureSemantics();
    try {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: CloseButtonRound(
                identifier: 'public.close',
                semanticLabel: 'Close public details',
                onPressed: () => calls++,
              ),
            ),
          ),
        ),
      );
      final control = find.byType(VaultCircularButton);
      final target = t.getRect(control);
      final face = find.descendant(
        of: control,
        matching: find.byType(Container),
      );
      expect(target.size, const Size.square(48));
      expect(t.getSize(face), const Size.square(40));
      // The outer two points lie outside the visible circle.
      await t.tapAt(target.topLeft + const Offset(2, 24));
      expect(calls, 1);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls, 2);
      final node = find.bySemanticsIdentifier('public.close');
      expect(t.getSemantics(node).label, 'Close public details');
      t.semantics.tap(vaultSemanticsControl('public.close'));
      await t.pump();
      expect(calls, 3);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('QR counter keeps its reading weight while actions use links', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 390,
            child: ResponseQrControls(
              index: 0,
              count: 3,
              playing: false,
              onTogglePlaying: () {},
              onNext: () {},
            ),
          ),
        ),
      ),
    );
    final counter = t.widget<Text>(find.text('Part 1 of 3'));
    expect(counter.style?.fontWeight, FontWeight.w500);
    expect(counter.style?.letterSpacing, -.41);
    final linkStyle = DefaultTextStyle.of(t.element(find.text('Play'))).style;
    expect(linkStyle.fontWeight, FontWeight.w600);
    expect(linkStyle.fontSize, 16);
    expect(
      linkStyle.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
  });
}
