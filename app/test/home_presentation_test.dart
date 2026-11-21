import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/scroll_affordance.dart';
import 'package:vault/ui/vault_draft_asset.dart';
import 'package:vault/ui/vault_icon.dart';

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

  testWidgets('reference castle Home uses the exact draft sizes', (t) async {
    viewport(t, const Size(393, 852));
    await t.pumpWidget(_home(logicalSize: const Size(393, 852), action: () {}));
    await t.pumpAndSettle();
    expect(
      t.getSize(find.byKey(const ValueKey('home-vault-card'))),
      const Size(361, 438),
    );
    expect(t.getSize(find.byKey(const ValueKey('scan'))), const Size(185, 50));
    expect(t.getSize(find.byKey(const ValueKey('connect'))).height, 72);
    expect(t.getSize(find.byKey(const ValueKey('receive'))).height, 72);
    expect(
      t.getRect(find.byKey(const ValueKey('scan'))).top,
      closeTo(
        t.getRect(find.byKey(const ValueKey('home-vault-card'))).top + 329.5,
        .01,
      ),
    );
    expect(t.getRect(find.byKey(const ValueKey('home-vault-card'))).left, 16);
    expect(t.getRect(find.byKey(const ValueKey('scan'))).left, 104);
  });
  testWidgets('lock highlight keeps the hidden Figma layer order', (t) async {
    viewport(t, const Size(393, 852));
    await t.pumpWidget(_home(logicalSize: const Size(393, 852)));
    await t.pumpAndSettle();
    final artwork = find.byKey(const ValueKey('home-lock-artwork'));
    final layers = t
        .widgetList<VaultDraftAsset>(
          find.descendant(of: artwork, matching: find.byType(VaultDraftAsset)),
        )
        .map((asset) => asset.name)
        .toList();
    expect(layers, [
      'home-lock-shackle',
      'home-lock-highlight',
      'home-lock-body',
    ]);
    final highlight = find.descendant(
      of: artwork,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is VaultDraftAsset && widget.name == 'home-lock-highlight',
      ),
    );
    expect(
      t
          .widget<RotatedBox>(
            find.ancestor(of: highlight, matching: find.byType(RotatedBox)),
          )
          .quarterTurns,
      2,
    );
  });
  for (final brightness in Brightness.values) {
    testWidgets('castle fades into the $brightness ground without an edge', (
      t,
    ) async {
      viewport(t, const Size(393, 852));
      final boundaryKey = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: _home(
            logicalSize: const Size(393, 852),
            brightness: brightness,
          ),
        ),
      );
      await t.runAsync(
        () => precacheImage(
          const AssetImage('assets/figma/home-castle.webp'),
          t.element(find.byType(HomePresentation)),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('home-castle-fade')), findsOneWidget);
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final raster = (await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          return (
            width: image.width,
            data: (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!,
          );
        } finally {
          image.dispose();
        }
      }))!;
      List<int> pixel(int x, int y) {
        final offset = (y * raster.width + x) * 4;
        return List<int>.generate(
          4,
          (channel) => raster.data.getUint8(offset + channel),
        );
      }

      for (final x in [4, 64, 328, 388]) {
        final inside = pixel(x, 519);
        final ground = pixel(x, 521);
        for (var channel = 0; channel < 3; channel++) {
          expect(
            (inside[channel] - ground[channel]).abs(),
            lessThanOrEqualTo(3),
            reason: 'x=$x channel=$channel inside=$inside ground=$ground',
          );
        }
      }
      final wall = pixel(232, 150);
      final window = pixel(282, 150);
      int luminance(List<int> rgba) => rgba.take(3).reduce((a, b) => a + b);
      expect(
        (luminance(wall) - luminance(window)).abs(),
        greaterThanOrEqualTo(24),
        reason:
            'the composited castle must retain internal wall/window tones: '
            'wall=$wall window=$window',
      );
    });
  }
  for (final brightness in Brightness.values) {
    testWidgets('Home action tile ink and disabled opacity: $brightness', (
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
          expect(
            text.style!.color,
            brightness == Brightness.dark
                ? Colors.white
                : const Color(0xFF0E0E0E),
          );
          expect(text.style!.fontSize, 16);
          expect(text.style!.fontWeight, FontWeight.w500);
          expect(tester.widget<Semantics>(tile).properties.enabled, enabled);
          expect(
            tester
                .widget<Opacity>(
                  find
                      .descendant(of: tile, matching: find.byType(Opacity))
                      .first,
                )
                .opacity,
            enabled ? 1 : .4,
          );
          expect(tester.getSize(tile).height, 72);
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
      final labelBefore = tester.getRect(find.text('Scan Request'));
      final pointer = await tester.startGesture(tester.getCenter(scan));
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(tester.getRect(find.text('Scan Request')), labelBefore);
      expect(find.byType(AnimatedScale), findsNothing);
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
      final opacity = tester.widget<Opacity>(
        find.descendant(of: scan, matching: find.byType(Opacity)).first,
      );
      expect(opacity.opacity, .4);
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
}
