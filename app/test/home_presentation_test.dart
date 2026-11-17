import 'dart:ui' show SemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/scroll_affordance.dart';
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
          label: 'Scan request',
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

  testWidgets('reference dark card and tiles use the exact draft sizes', (
    t,
  ) async {
    viewport(t, const Size(393, 852));
    await t.pumpWidget(_home(logicalSize: const Size(393, 852), action: () {}));
    await t.pumpAndSettle();
    expect(
      t.getSize(find.byKey(const ValueKey('home-vault-card'))),
      const Size(360, 494),
    );
    expect(
      t.getSize(find.byKey(const ValueKey('scan'))),
      const Size.square(254),
    );
    expect(t.getSize(find.byKey(const ValueKey('connect'))).height, 134);
    expect(t.getSize(find.byKey(const ValueKey('receive'))).height, 134);
    expect(t.getRect(find.byKey(const ValueKey('scan'))).top, 228);
    expect(t.getRect(find.byKey(const ValueKey('home-vault-card'))).left, 17);
    expect(t.getRect(find.byKey(const ValueKey('scan'))).left, 71);
    final box = t.widget<DecoratedBox>(
      find.byKey(const ValueKey('home-vault-card')),
    );
    final gradient =
        (box.decoration as BoxDecoration).gradient! as LinearGradient;
    expect((gradient.begin as Alignment).x, closeTo(1.094, .002));
    expect((gradient.begin as Alignment).y, closeTo(-.942, .002));
  });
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
          expect(tester.getSize(tile).height, 134);
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final reduced in [false, true]) {
    testWidgets(
      'Home dial press keeps geometry and only changes its stroke: $reduced',
      (tester) async {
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
        final labelBefore = tester.getRect(find.text('Scan request'));
        final pointer = await tester.startGesture(tester.getCenter(scan));
        await tester.pump(const Duration(milliseconds: 110));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        HomeDialPainter paint() =>
            tester
                    .widget<CustomPaint>(
                      find.byWidgetPredicate(
                        (w) => w is CustomPaint && w.painter is HomeDialPainter,
                      ),
                    )
                    .painter!
                as HomeDialPainter;
        expect(paint().pressed, isTrue);
        expect(tester.getRect(find.text('Scan request')), labelBefore);
        expect(find.byType(AnimatedScale), findsNothing);
        expect(calls, 0);
        await pointer.up();
        await tester.pumpAndSettle();
        expect(calls, 1);
        expect(paint().pressed, isFalse);
      },
    );
  }

  testWidgets('dial activates inside the circle only and exposes one tap', (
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
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      await tester.tapAt(rect.topLeft + const Offset(12, 12));
      await tester.tapAt(rect.bottomRight - const Offset(12, 12));
      await tester.pump();
      expect(taps, 0, reason: 'The square corners are outside the dial.');
      await tester.tapAt(rect.center - const Offset(0, 118));
      await tester.pump();
      expect(taps, 1, reason: 'The tick ring belongs to the dial.');
      final gesture = await tester.startGesture(rect.center);
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        (tester
                    .widget<CustomPaint>(
                      find.descendant(
                        of: scan,
                        matching: find.byType(CustomPaint),
                      ),
                    )
                    .painter!
                as HomeDialPainter)
            .pressed,
        isTrue,
      );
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
      expect(opacity.opacity, .35);
      expect(
        tester.getSemantics(scan).getSemanticsData().label,
        'Scan request',
      );
      expect(
        tester
            .getSemantics(scan)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse,
      );
      final gesture = await tester.startGesture(tester.getCenter(scan));
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        (tester
                    .widget<CustomPaint>(
                      find.descendant(
                        of: scan,
                        matching: find.byType(CustomPaint),
                      ),
                    )
                    .painter!
                as HomeDialPainter)
            .pressed,
        isFalse,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
