import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/features/home/widgets/home_presentation.dart';
import 'package:vizor_vault/core/design/widgets/scroll_affordance.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';

import 'support/design_capture.dart';

Widget _home({
  String networkLabel = 'Zcash mainnet',
  Brightness brightness = Brightness.light,
  double scale = 1,
  TextScaler? textScaler,
  bool reduced = false,
  Size logicalSize = const Size(390, 844),
  VoidCallback? action,
}) => MaterialApp(
  theme: buildAppTheme(brightness),
  scrollBehavior: const VaultScrollBehavior(),
  home: MediaQuery(
    data: MediaQueryData(
      size: logicalSize,
      padding: const EdgeInsets.only(top: 47, bottom: 34),
      viewPadding: const EdgeInsets.only(top: 47, bottom: 34),
      textScaler: textScaler ?? TextScaler.linear(scale),
      disableAnimations: reduced,
    ),
    child: Scaffold(
      body: HomePresentation(
        header: const SafeArea(child: Text('Account 0')),
        network: HomeNetworkChip(
          label: networkLabel,
          caution: networkLabel == 'Zcash testnet',
        ),
        connect: HomeActionTile(
          label: 'Connect wallet',
          icon: VaultGlyph.link,
          identifier: 'connect',
          onTap: action,
        ),
        receive: HomeActionTile(
          label: 'Check address',
          icon: VaultGlyph.shieldCheck,
          identifier: 'receive',
          onTap: action,
        ),
        scan: HomeDialButton(
          label: 'Scan Request',
          identifier: 'scan',
          onTap: action,
        ),
      ),
    ),
  ),
);

void main() {
  setUpAll(loadCaptureFonts);
  void viewport(WidgetTester tester, [Size size = const Size(390, 844)]) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('both plain Home tiles retain their full tap targets', (t) async {
    viewport(t);
    await t.pumpWidget(_home(action: () {}));
    for (final name in ['connect', 'receive']) {
      final tile = find.byKey(ValueKey(name));
      expect(tile.hitTestable(), findsOneWidget);
      expect(t.getSize(tile).height, greaterThanOrEqualTo(48));
    }
  });

  for (final reduced in [false, true]) {
    testWidgets('Home tile paints press and cancel, reduce motion=$reduced', (
      t,
    ) async {
      viewport(t);
      var taps = 0;
      await t.pumpWidget(_home(reduced: reduced, action: () => taps++));
      final tile = find.byKey(const ValueKey('connect'));
      final surface = find.descendant(
        of: tile,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox && widget.decoration is ShapeDecoration,
        ),
      );
      Color? fill() =>
          (t.widget<DecoratedBox>(surface).decoration as ShapeDecoration).color;
      final colors = t.element(tile).colors;
      expect(fill(), colors.surface);

      final gesture = await t.startGesture(t.getCenter(tile));
      await t.pump();
      expect(fill(), reduced ? colors.surfacePressed : colors.surface);
      await t.pump(const Duration(milliseconds: 60));
      if (!reduced) {
        expect(fill(), isNot(anyOf(colors.surface, colors.surfacePressed)));
      }
      await t.pump(const Duration(milliseconds: 60));
      expect(fill(), colors.surfacePressed);

      await gesture.cancel();
      await t.pump();
      expect(fill(), reduced ? colors.surface : colors.surfacePressed);
      await t.pump(const Duration(milliseconds: 120));
      expect(fill(), colors.surface);
      expect(taps, 0);
    });
  }

  for (final brightness in Brightness.values) {
    for (final size in const [
      Size(393, 852),
      Size(375, 812),
      Size(360, 747),
      Size(320, 740),
    ]) {
      for (final scale in [1.0, 1.05, if (size.width == 320) 2.0]) {
        testWidgets('clean draft Home geometry at $size/$scale/$brightness', (
          t,
        ) async {
          viewport(t, size);
          var calls = 0;
          await t.pumpWidget(
            _home(
              brightness: brightness,
              logicalSize: size,
              scale: scale,
              action: () => calls++,
            ),
          );
          await t.pumpAndSettle();
          final card = t.getRect(find.byKey(const ValueKey('home-vault-card')));
          final connect = find.byKey(const ValueKey('connect'));
          expect(t.getRect(connect).top, greaterThan(card.bottom));
          for (final id in ['connect', 'receive']) {
            final action = find.byKey(ValueKey(id));
            await t.ensureVisible(action);
            await t.pumpAndSettle();
            expect(action.hitTestable(), findsOneWidget);
            await t.tap(action);
          }
          expect(calls, 2);
          expect(find.text('Open connection settings'), findsNothing);
          expect(t.takeException(), isNull);
        });
      }
    }
    testWidgets('draft ground keeps status icons legible in $brightness', (
      t,
    ) async {
      viewport(t);
      await t.pumpWidget(_home(brightness: brightness));
      final region = t.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find
            .descendant(
              of: find.byType(HomePresentation),
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            )
            .first,
      );
      expect(
        region.value.statusBarIconBrightness,
        brightness == Brightness.light ? Brightness.dark : Brightness.light,
      );
    });
    testWidgets(
      'Mainnet text and Testnet caution keep readable roles in $brightness',
      (t) async {
        viewport(t);
        Widget subject(String label, bool caution) => MaterialApp(
          theme: buildAppTheme(brightness),
          home: Scaffold(
            body: HomeNetworkChip(label: label, caution: caution),
          ),
        );
        final semantics = t.ensureSemantics();
        await t.pumpWidget(subject('Zcash Mainnet', false));
        final mainnet = t.widget<Text>(find.text('Zcash Mainnet'));
        final mainnetContext = t.element(find.byType(HomeNetworkChip));
        expect(mainnet.style!.color, mainnetContext.positiveText);
        expect(find.bySemanticsLabel('Zcash Mainnet'), findsOneWidget);
        final theme = Theme.of(t.element(find.byType(HomeNetworkChip)));
        for (final ground in [
          theme.scaffoldBackgroundColor,
          theme.colorScheme.surface,
        ]) {
          final inkLuminance = mainnet.style!.color!.computeLuminance();
          final groundLuminance = ground.computeLuminance();
          final contrast = inkLuminance > groundLuminance
              ? (inkLuminance + .05) / (groundLuminance + .05)
              : (groundLuminance + .05) / (inkLuminance + .05);
          expect(contrast, greaterThanOrEqualTo(4.5));
        }
        await t.pumpWidget(subject('Zcash Testnet', true));
        expect(find.bySemanticsLabel('Zcash Testnet'), findsOneWidget);
        expect(
          t.widget<Text>(find.text('Zcash Testnet')).style!.color,
          t.element(find.byType(HomeNetworkChip)).warningMark,
        );
        semantics.dispose();
      },
    );
  }
  testWidgets('compact Testnet keeps one caution label in the semantics tree', (
    t,
  ) async {
    viewport(t, const Size(320, 740));
    final semantics = t.ensureSemantics();
    try {
      await t.pumpWidget(
        _home(
          logicalSize: const Size(320, 740),
          scale: 2,
          networkLabel: 'Zcash testnet',
        ),
      );
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel('Zcash testnet'), findsOneWidget);
      final network = t.widget<HomeNetworkChip>(find.byType(HomeNetworkChip));
      expect(network.caution, isTrue);
      expect(
        t.widget<Text>(find.text('Zcash testnet')).style!.color,
        t.element(find.text('Zcash testnet')).warningMark,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'flat Home gives the two shortcuts equal frames and centers Scan',
    (t) async {
      viewport(t, const Size(393, 852));
      await t.pumpWidget(
        _home(logicalSize: const Size(393, 852), action: () {}),
      );
      await t.pumpAndSettle();
      final hero = t.getRect(find.byKey(const ValueKey('home-vault-card')));
      final scan = t.getRect(find.byKey(const ValueKey('scan')));
      final connect = t.getRect(find.byKey(const ValueKey('connect')));
      final receive = t.getRect(find.byKey(const ValueKey('receive')));
      expect(hero.size, const Size(345, 332));
      expect(hero.left, 24);
      expect(scan.size, const Size(243, 54));
      expect(scan.center.dx, hero.center.dx);
      expect(scan.bottom, hero.bottom - 16);
      expect(connect.size, receive.size);
      expect(connect.height, 134);
      expect(connect.top, hero.bottom + 24);
      expect(receive.topLeft, Offset(connect.right + 12, connect.top));
    },
  );
  for (final brightness in Brightness.values) {
    testWidgets(
      'Home scan remains usable without decorative artwork in $brightness',
      (t) async {
        viewport(t, const Size(393, 852));
        var scans = 0;
        await t.pumpWidget(
          _home(
            logicalSize: const Size(393, 852),
            brightness: brightness,
            action: () => scans++,
          ),
        );
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('home-castle-fade')), findsNothing);
        final scan = find.byKey(const ValueKey('scan'));
        expect(scan.hitTestable(), findsOneWidget);
        await t.tap(scan);
        expect(scans, 1);
      },
    );
  }
  for (final brightness in Brightness.values) {
    testWidgets('Home action tile ink and disabled contrast: $brightness', (
      tester,
    ) async {
      viewport(tester);
      for (final enabled in [true, false]) {
        await tester.pumpWidget(
          _home(brightness: brightness, action: enabled ? () {} : null),
        );
        await tester.pumpAndSettle();
        for (final (id, label) in [
          ('connect', 'Connect wallet'),
          ('receive', 'Check address'),
        ]) {
          final tile = find.byKey(ValueKey(id));
          final text = tester.widget<Text>(
            find.descendant(of: tile, matching: find.text(label)),
          );
          final colors = tester.element(tile).colors;
          expect(text.style!.color, enabled ? colors.ink : colors.inkSecondary);
          expect(text.style!.fontSize, 17);
          expect(text.style!.fontWeight, FontWeight.w500);
          expect(tester.widget<Semantics>(tile).properties.enabled, enabled);
          expect(tester.getSize(tile).height, 134);
          final luminances = [
            text.style!.color!.computeLuminance(),
            colors.surface.computeLuminance(),
          ]..sort();
          expect(
            (luminances.last + .05) / (luminances.first + .05),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final reduced in [false, true]) {
    testWidgets('Home request button press keeps geometry: $reduced', (
      tester,
    ) async {
      viewport(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      var calls = 0;
      await tester.pumpWidget(_home(action: () => calls++, reduced: reduced));
      await tester.pumpAndSettle();
      final scan = find.byKey(const ValueKey('scan'));
      final buttonBefore = tester.getRect(scan);
      final labelBefore = tester.getRect(find.text('Scan Request'));
      final pointer = await tester.startGesture(tester.getCenter(scan));
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(tester.getRect(scan), buttonBefore);
      final pressed = tester.getRect(find.text('Scan Request'));
      expect(pressed.center, labelBefore.center);
      if (reduced) {
        expect(pressed.size, labelBefore.size);
      } else {
        expect(pressed.width, lessThan(labelBefore.width));
      }
      expect(calls, 0);
      await pointer.up();
      await tester.pumpAndSettle();
      expect(calls, 1);
    });
  }

  testWidgets('request pill exposes one bounded semantic action', (
    tester,
  ) async {
    viewport(tester);
    final semantics = tester.ensureSemantics();
    try {
      var taps = 0;
      await tester.pumpWidget(_home(action: () => taps++));
      await tester.pumpAndSettle();
      final scan = find.byKey(const ValueKey('scan'));
      final rect = tester.getRect(scan);
      expect(
        tester
            .getSemantics(scan)
            .getSemanticsData()
            .hasAction(ui.SemanticsAction.tap),
        isTrue,
      );
      await tester.tapAt(rect.center);
      await tester.pump();
      expect(taps, 1);
      final gesture = await tester.startGesture(rect.center);
      await tester.pump(const Duration(milliseconds: 200));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(taps, 2);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Home disabled Scan remains named but has no activation', (
    tester,
  ) async {
    viewport(tester);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(_home());
      await tester.pumpAndSettle();
      final scan = find.byKey(const ValueKey('scan'));
      expect(tester.widget<Semantics>(scan).properties.enabled, isFalse);
      expect(
        tester.getSemantics(scan).getSemanticsData().label,
        'Scan Request',
      );
      expect(
        tester
            .getSemantics(scan)
            .getSemanticsData()
            .hasAction(ui.SemanticsAction.tap),
        isFalse,
      );
      await tester.tap(scan);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('light disabled Scan keeps 4.5:1 text contrast', (tester) async {
    viewport(tester);
    await tester.pumpWidget(_home());
    await tester.pumpAndSettle();
    final scan = find.byKey(const ValueKey('scan'));
    final colors = tester.element(scan).colors;
    final plate = tester.widget<AnimatedContainer>(
      find.descendant(of: scan, matching: find.byType(AnimatedContainer)),
    );
    final fill = (plate.decoration! as ShapeDecoration).color!;
    final label = tester.widget<Text>(find.text('Scan Request')).style!.color!;
    expect(fill, colors.surfaceSunken);
    expect(label, colors.inkSecondary);
    final luminances = [label.computeLuminance(), fill.computeLuminance()]
      ..sort();
    expect(
      (luminances.last + .05) / (luminances.first + .05),
      greaterThanOrEqualTo(4.5),
    );
  });
}
