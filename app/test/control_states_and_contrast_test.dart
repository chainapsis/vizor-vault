import 'package:vizor_vault/core/design/widgets/vault_button.dart';

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';

double _contrast(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance
      ? foregroundLuminance
      : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance
      ? backgroundLuminance
      : foregroundLuminance;
  return (lighter + .05) / (darker + .05);
}

typedef _Paint = ({Color background, Color foreground});

_Paint _buttonStyle(WidgetTester tester, String label) {
  final text = find.text(label);
  final button = find.ancestor(of: text, matching: find.byType(VaultButton));
  final face = tester.widget<Container>(
    find.descendant(of: button, matching: find.byType(Container)).first,
  );
  return (
    background: (face.decoration! as ShapeDecoration).color!,
    foreground: tester.widget<Text>(text).style!.color!,
  );
}

Future<void> _pumpButtons(WidgetTester tester, Brightness brightness) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: Scaffold(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            VaultButton(label: 'Primary', onPressed: () {}),
            VaultButton(
              label: 'Secondary',
              kind: VaultButtonKind.secondary,
              onPressed: () {},
            ),
            VaultButton(
              label: 'Destructive',
              kind: VaultButtonKind.destructive,
              onPressed: () {},
            ),
            const VaultButton(label: 'Disabled', onPressed: null),
          ],
        ),
      ),
    ),
  );
}

Future<_Paint> _heldStyle(WidgetTester tester, String label) async {
  final button = find.ancestor(
    of: find.text(label),
    matching: find.byType(VaultButton),
  );
  final gesture = await tester.startGesture(tester.getCenter(button));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  final style = _buttonStyle(tester, label);
  await gesture.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  return style;
}

void main() {
  test('the ordinary dark plum token remains scoped to ordinary content', () {
    expect(VaultColors.dark.dangerInk, const Color(0xFFC48AD4));
  });

  for (final brightness in Brightness.values) {
    testWidgets('$brightness shared button states match the control contract', (
      tester,
    ) async {
      await _pumpButtons(tester, brightness);
      final dark = brightness == Brightness.dark;
      final primary = _buttonStyle(tester, 'Primary');
      final secondary = _buttonStyle(tester, 'Secondary');
      final destructive = _buttonStyle(tester, 'Destructive');
      final disabled = _buttonStyle(tester, 'Disabled');
      final primaryHeld = await _heldStyle(tester, 'Primary');
      final secondaryHeld = await _heldStyle(tester, 'Secondary');
      final destructiveHeld = await _heldStyle(tester, 'Destructive');

      final colors = dark ? VaultColors.dark : VaultColors.light;
      expect(primary.background, colors.primary);
      expect(primary.foreground, colors.onPrimary);
      expect(primaryHeld.background, colors.primaryPressed);
      expect(primaryHeld.foreground, colors.onPrimaryPressed);
      expect(secondary.background, colors.surfaceSunken);
      expect(secondaryHeld.background, colors.surfacePressed);
      expect(destructive.background, VaultColors.destructiveButtonFill);
      expect(
        destructiveHeld.background,
        VaultColors.destructiveButtonPressedFill,
      );
      expect(destructive.foreground, VaultColors.onDestructiveButton);
      for (final paint in [
        primary,
        primaryHeld,
        secondary,
        secondaryHeld,
        destructive,
        destructiveHeld,
        disabled,
      ]) {
        expect(
          _contrast(paint.foreground, paint.background),
          greaterThanOrEqualTo(4.5),
          reason: paint.toString(),
        );
      }
    });

    testWidgets('$brightness held button pixels use the exact pressed fills', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(260, 160);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    VaultButton(label: 'Primary', onPressed: () {}),
                    const SizedBox(height: 8),
                    VaultButton(
                      label: 'Destructive',
                      kind: VaultButtonKind.destructive,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      Future<Color> pixel(Offset globalPosition) async {
        return (await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final local = render.globalToLocal(globalPosition);
            final index =
                (local.dy.floor() * image.width + local.dx.floor()) * 4;
            return Color.fromARGB(
              bytes!.getUint8(index + 3),
              bytes.getUint8(index),
              bytes.getUint8(index + 1),
              bytes.getUint8(index + 2),
            );
          } finally {
            image.dispose();
          }
        }))!;
      }

      Future<bool> containsColor(Rect globalRect, Color expected) async {
        return (await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 1);
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final local = Rect.fromPoints(
              render.globalToLocal(globalRect.topLeft),
              render.globalToLocal(globalRect.bottomRight),
            );
            for (var y = local.top.floor(); y < local.bottom.ceil(); y++) {
              for (var x = local.left.floor(); x < local.right.ceil(); x++) {
                final index = (y * image.width + x) * 4;
                if (bytes.getUint8(index) == (expected.r * 255).round() &&
                    bytes.getUint8(index + 1) == (expected.g * 255).round() &&
                    bytes.getUint8(index + 2) == (expected.b * 255).round() &&
                    bytes.getUint8(index + 3) == (expected.a * 255).round()) {
                  return true;
                }
              }
            }
            return false;
          } finally {
            image.dispose();
          }
        }))!;
      }

      final primary = find.ancestor(
        of: find.text('Primary'),
        matching: find.byType(VaultButton),
      );
      final destructive = find.ancestor(
        of: find.text('Destructive'),
        matching: find.byType(VaultButton),
      );
      expect(
        await containsColor(
          tester.getRect(primary),
          brightness == Brightness.dark
              ? VaultColors.dark.canvas
              : VaultColors.light.surfaceSunken,
        ),
        isTrue,
      );
      for (final (finder, label, expectedBackground, expectedForeground) in [
        (
          primary,
          'Primary',
          VaultColors.light.primaryPressed,
          brightness == Brightness.dark
              ? VaultColors.dark.onPrimaryPressed
              : VaultColors.light.onPrimaryPressed,
        ),
        (
          destructive,
          'Destructive',
          VaultColors.destructiveButtonPressedFill,
          VaultColors.onDestructiveButton,
        ),
      ]) {
        final rect = tester.getRect(finder);
        final gesture = await tester.startGesture(rect.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(
          await pixel(Offset(rect.left + 12, rect.center.dy)),
          expectedBackground,
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: finder, matching: find.text(label)),
        );
        final renderedStyle = (paragraph.text as TextSpan).style!;
        final renderedForeground =
            renderedStyle.foreground?.color ?? renderedStyle.color!;
        expect(renderedForeground, expectedForeground);
        expect(
          _contrast(renderedForeground, expectedBackground),
          greaterThanOrEqualTo(4.5),
        );
        await gesture.up();
        await tester.pumpAndSettle();
      }
    });

    testWidgets('$brightness focused Remove copy keeps its scoped contrast', (
      tester,
    ) async {
      final strategy = FocusManager.instance.highlightStrategy;
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: VaultListRow(
                settingsStyle: true,
                destructive: true,
                label: 'Remove this vault',
                onTap: () {},
              ),
            ),
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 160));
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text('Remove this vault'),
        );
        final color = (paragraph.text as TextSpan).style!.color!;
        final dark = brightness == Brightness.dark;
        expect(
          color,
          dark ? VaultColors.onDestructiveButton : VaultColors.light.dangerInk,
        );
        expect(
          _contrast(
            color,
            dark ? const Color(0xFF3E4242) : VaultColors.light.surfaceSunken,
          ),
          greaterThanOrEqualTo(4.5),
        );
      } finally {
        FocusManager.instance.highlightStrategy = strategy;
      }
    });
  }
}
