import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/settings_toggle.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_focus_ring.dart';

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

ButtonStyle _buttonStyle(WidgetTester tester, String label) => tester
    .widget<FilledButton>(
      find.ancestor(of: find.text(label), matching: find.byType(FilledButton)),
    )
    .style!;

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

Future<ButtonStyle> _heldStyle(WidgetTester tester, String label) async {
  final button = find.ancestor(
    of: find.text(label),
    matching: find.byType(FilledButton),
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
    expect(AppColors.darkPlumForeground, const Color(0xFFC48AD4));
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

      expect(
        primaryHeld.backgroundColor!.resolve({WidgetState.pressed}),
        AppColors.primaryPressed,
      );
      final primaryRestForeground = primary.foregroundColor!.resolve({})!;
      final primaryRestBackground = primary.backgroundColor!.resolve({})!;
      final primaryHeldForeground = primaryHeld.foregroundColor!.resolve({
        WidgetState.pressed,
      })!;
      final primaryHeldBackground = primaryHeld.backgroundColor!.resolve({
        WidgetState.pressed,
      })!;
      expect(
        primaryRestForeground,
        dark ? AppColors.darkGround : AppColors.lightRaised,
      );
      expect(
        primaryHeldForeground,
        dark ? AppColors.lightGround : AppColors.lightRaised,
      );
      expect(
        _contrast(primaryRestForeground, primaryRestBackground),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(primaryHeldForeground, primaryHeldBackground),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        primary.side!.resolve({})!,
        BorderSide(color: Colors.white.withValues(alpha: .10), width: 1.5),
      );
      expect(
        secondary.backgroundColor!.resolve({}),
        dark ? AppColors.darkRaised : AppColors.lightBase,
      );
      expect(
        secondaryHeld.backgroundColor!.resolve({WidgetState.pressed}),
        dark ? AppColors.darkSecondaryPressed : AppColors.lightRaised,
      );
      expect(
        destructive.backgroundColor!.resolve({}),
        AppColors.destructiveButton,
      );
      expect(
        destructiveHeld.backgroundColor!.resolve({WidgetState.pressed}),
        AppColors.destructiveButtonPressed,
      );
      expect(
        destructive.foregroundColor!.resolve({}),
        AppColors.onDestructiveButton,
      );
      expect(
        destructive.side!.resolve({})!,
        BorderSide(color: Colors.white.withValues(alpha: .10), width: 1.5),
      );

      final disabledForeground = disabled.foregroundColor!.resolve({
        WidgetState.disabled,
      })!;
      final disabledBackground = disabled.backgroundColor!.resolve({
        WidgetState.disabled,
      })!;
      expect(
        _contrast(disabledForeground, disabledBackground),
        greaterThanOrEqualTo(4.5),
      );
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
        matching: find.byType(FilledButton),
      );
      final destructive = find.ancestor(
        of: find.text('Destructive'),
        matching: find.byType(FilledButton),
      );
      expect(
        await containsColor(
          tester.getRect(primary),
          brightness == Brightness.dark
              ? AppColors.darkGround
              : AppColors.lightRaised,
        ),
        isTrue,
      );
      for (final (finder, label, expectedBackground, expectedForeground) in [
        (
          primary,
          'Primary',
          AppColors.primaryPressed,
          brightness == Brightness.dark
              ? AppColors.lightGround
              : AppColors.lightRaised,
        ),
        (
          destructive,
          'Destructive',
          AppColors.destructiveButtonPressed,
          AppColors.onDestructiveButton,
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

    testWidgets(
      '$brightness disabled and focused Settings copy stays readable',
      (tester) async {
        final strategy = FocusManager.instance.highlightStrategy;
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: const Scaffold(
                body: Column(
                  children: [
                    VaultToggleTile(
                      title: Text('Disabled setting'),
                      subtitle: Text('Disabled supporting copy'),
                      value: false,
                      onChanged: null,
                      settingsStyle: true,
                    ),
                    VaultToggleTile(
                      title: Text('Focused setting'),
                      subtitle: Text('Focused supporting copy'),
                      value: false,
                      onChanged: _noop,
                      settingsStyle: true,
                    ),
                  ],
                ),
              ),
            ),
          );

          Color renderedColor(String value) {
            final paragraph = tester.renderObject<RenderParagraph>(
              find.text(value),
            );
            return (paragraph.text as TextSpan).style!.color!;
          }

          final background = brightness == Brightness.dark
              ? AppColors.darkBase
              : AppColors.lightBase;
          expect(
            _contrast(renderedColor('Disabled setting'), background),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrast(renderedColor('Disabled supporting copy'), background),
            greaterThanOrEqualTo(4.5),
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 160));
          final focusedGround = brightness == Brightness.dark
              ? const Color(0xFF3E4242)
              : AppColors.lightRaised;
          expect(
            _contrast(renderedColor('Focused supporting copy'), focusedGround),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            find.descendant(
              of: find.ancestor(
                of: find.text('Focused setting'),
                matching: find.byType(VaultFocusRing),
              ),
              matching: find.byKey(const ValueKey('vault-focus-ring-paint')),
            ),
            findsOneWidget,
          );
          final ring = tester.widget<DecoratedBox>(
            find.descendant(
              of: find.ancestor(
                of: find.text('Focused setting'),
                matching: find.byType(VaultFocusRing),
              ),
              matching: find.byKey(VaultFocusRing.paintKey),
            ),
          );
          final ringSide =
              ((ring.decoration as ShapeDecoration).shape as OutlinedBorder)
                  .side;
          final ringOpacity = tester.widget<AnimatedOpacity>(
            find
                .ancestor(
                  of: find.byKey(VaultFocusRing.paintKey),
                  matching: find.byType(AnimatedOpacity),
                )
                .last,
          );
          expect(ringOpacity.opacity, 1);
          expect(
            ringSide.color,
            Theme.of(tester.element(find.text('Focused setting')))
                .colorScheme
                .onSurface,
          );
          expect(ringSide.width, 2);
          expect(
            _contrast(ringSide.color, background),
            greaterThanOrEqualTo(3),
          );
        } finally {
          FocusManager.instance.highlightStrategy = strategy;
        }
      },
    );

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
          dark ? AppColors.onDestructiveButton : AppColors.lightPlumForeground,
        );
        expect(
          _contrast(
            color,
            dark ? const Color(0xFF3E4242) : AppColors.lightRaised,
          ),
          greaterThanOrEqualTo(4.5),
        );
      } finally {
        FocusManager.instance.highlightStrategy = strategy;
      }
    });
  }
}

void _noop(bool _) {}
