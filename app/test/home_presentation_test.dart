import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/scroll_affordance.dart';
import 'package:vault/ui/vault_icon.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

class _NonlinearScanLabelScaler extends TextScaler {
  const _NonlinearScanLabelScaler(this.labelScale, this.otherScale);

  final double labelScale, otherScale;

  @override
  double scale(double fontSize) =>
      fontSize * (fontSize == 17 ? labelScale : otherScale);

  @override
  double get textScaleFactor => otherScale;
}

Widget _home({
  HomeArt art = HomeArt.letter,
  String networkLabel = 'Zcash mainnet',
  Brightness brightness = Brightness.light,
  double scale = 1,
  TextScaler? textScaler,
  bool reduced = false,
  Size logicalSize = const Size(390, 844),
  VoidCallback? action,
  HomeGuidanceCard? guidance,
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
        art: art,
        busy: false,
        header: const SafeArea(child: Text('Account 0')),
        network: HomeNetworkChip(label: networkLabel),
        guidance: guidance,
        connect: HomeActionTile(
          label: 'Connect a wallet app',
          icon: VaultGlyph.link,
          identifier: 'connect',
          onTap: action,
        ),
        receive: HomeActionTile(
          label: 'Check receive address',
          icon: VaultGlyph.shieldCheck,
          identifier: 'receive',
          onTap: action,
        ),
        scan: HomeScanPictureButton(
          art: art,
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
  testWidgets('Testnet stays explicit in text and semantics in compact Home', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _home(
          networkLabel: 'Zcash testnet',
          logicalSize: const Size(320, 640),
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Zcash testnet'), findsOneWidget);
      expect(find.bySemanticsLabel('Zcash testnet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
  void viewport(WidgetTester tester, [Size size = const Size(390, 844)]) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
          ('connect', 'Connect a wallet app'),
          ('receive', 'Check receive address'),
        ]) {
          final tile = find.byKey(ValueKey(id));
          final text = tester.widget<Text>(
            find.descendant(of: tile, matching: find.text(label)),
          );
          expect(
            text.style!.color,
            brightness == Brightness.dark
                ? Colors.white
                : const Color(0xFF141818),
          );
          expect(text.style!.fontSize, 15);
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
            enabled ? 1 : .38,
          );
          expect(tester.getSize(tile).height, 96);
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'Home fullbleed/panel geometry survives system insets: $brightness',
      (tester) async {
        viewport(tester);
        await tester.pumpWidget(
          _home(
            brightness: brightness,
            action: () {},
            guidance: const HomeGuidanceCard(
              icon: VaultGlyph.info,
              message: 'Connect a wallet app.',
              kind: 'introduction',
            ),
          ),
        );
        await tester.pumpAndSettle();
        final art = tester.getRect(find.byKey(const ValueKey('home-artwork')));
        final panel = tester.getRect(
          find.byKey(const ValueKey('home-action-panel')),
        );
        expect(art.top, 0);
        expect(art.height, 610);
        expect(panel.top, 586);
        expect(panel.height, 258);
        expect(panel.bottom, 844);
        expect(art.bottom - panel.top, 24);
        final connect = tester.getRect(find.byKey(const ValueKey('connect')));
        final receive = tester.getRect(find.byKey(const ValueKey('receive')));
        final scan = tester.getRect(find.byKey(const ValueKey('scan')));
        expect(connect.height, 96);
        expect(receive.height, 96);
        expect(scan.height, 96);
        expect(connect.left, 16);
        expect(receive.left - connect.right, 12);
        expect(scan.top - connect.bottom, 12);
        expect(panel.bottom - scan.bottom, 34);
        expect(
          tester
              .getRect(find.byKey(const ValueKey('home-guidance-introduction')))
              .bottom,
          panel.top - 12,
        );
        expect(find.byType(Scrollbar), findsNothing);
        expect(
          find.byKey(const ValueKey('home-scan-label-scrim')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Scan label scrim follows effective 17px scaling in either theme',
    (tester) async {
      viewport(tester);
      for (final brightness in Brightness.values) {
        for (final (scaler, expected) in <(TextScaler, bool)>[
          (const TextScaler.linear(1.29), false),
          (const TextScaler.linear(1.3), true),
          (const TextScaler.linear(2), true),
          (const _NonlinearScanLabelScaler(1.3, 1), true),
          (const _NonlinearScanLabelScaler(1.29, 2), false),
        ]) {
          await tester.pumpWidget(
            _home(brightness: brightness, textScaler: scaler, action: () {}),
          );
          await tester.pumpAndSettle();
          final scrim = find.byKey(const ValueKey('home-scan-label-scrim'));
          expect(scrim, expected ? findsOneWidget : findsNothing);
          if (!expected) continue;
          final decoration =
              tester.widget<DecoratedBox>(scrim).decoration as BoxDecoration;
          final gradient = decoration.gradient! as LinearGradient;
          expect(gradient.begin, Alignment.bottomCenter);
          expect(gradient.end, Alignment.topCenter);
          expect(gradient.stops, [0, .35, .75]);
          expect(gradient.colors.first.a, closeTo(.72, 1 / 255));
          expect(gradient.colors[1], gradient.colors.first);
          expect(gradient.colors.last.a, 0);
          expect(
            gradient.colors.first.withValues(alpha: 1),
            const Color(0xFF141818),
          );
          final stack = tester.widget<Stack>(
            find.ancestor(of: scrim, matching: find.byType(Stack)).first,
          );
          final shades = stack.children
              .whereType<Positioned>()
              .where((child) => child.child is DecoratedBox)
              .toList();
          expect(shades, hasLength(2));
          expect(
            shades.last.child.key,
            const ValueKey('home-scan-label-scrim'),
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'Home compact text stacks actions and scrolls instead of clipping',
    (tester) async {
      viewport(tester, const Size(320, 693));
      await tester.pumpWidget(
        _home(
          scale: 2,
          logicalSize: const Size(320, 693),
          action: () {},
          guidance: const HomeGuidanceCard(
            icon: VaultGlyph.info,
            message: 'Choose to connect Vizor Vault in your wallet app, then scan this phone’s account QR.',
            kind: 'introduction',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(const ValueKey('home-artwork'))).height,
        260,
      );
      final panel = tester.getRect(
        find.byKey(const ValueKey('home-action-panel')),
      );
      final notice = tester.getRect(
        find.byKey(const ValueKey('home-guidance-introduction')),
      );
      expect(panel.top, 236);
      expect(notice.top, panel.top + 20);
      final connect = tester.getRect(find.byKey(const ValueKey('connect')));
      final receive = tester.getRect(find.byKey(const ValueKey('receive')));
      expect(receive.top - connect.bottom, 12);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('scan')),
        200,
        scrollable: find.byType(Scrollable),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scan')).hitTestable(), findsOneWidget);
      expect(find.byType(Scrollbar), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'Home Scan press moves only image and respects reduced motion: $reduced',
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
        final image = tester.renderObject<RenderBox>(
          find.descendant(
            of: find.byKey(const ValueKey('home-scan-image-scale')),
            matching: find.byType(Image),
          ),
        );
        final transform = image.getTransformTo(tester.renderObject(scan));
        expect(transform.storage[0], closeTo(reduced ? 1 : 1.03, .00001));
        expect(tester.getRect(find.text('Scan request')), labelBefore);
        expect(
          find.byKey(const ValueKey('home-scan-pressed-overlay')),
          findsOneWidget,
        );
        expect(calls, 0);
        await pointer.up();
        await tester.pumpAndSettle();
        expect(calls, 1);
        expect(
          find.byKey(const ValueKey('home-scan-pressed-overlay')),
          findsNothing,
        );
      },
    );
  }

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
      expect(opacity.opacity, .38);
      expect(
        tester.getSemantics(scan).getSemanticsData().label,
        'Scan request',
      );
      await tester.tap(scan);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home-scan-pressed-overlay')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Connection guidance has one action over icon, body and row', (
    tester,
  ) async {
    viewport(tester);
    var calls = 0;
    await tester.pumpWidget(
      _home(
        action: () {},
        guidance: HomeGuidanceCard(
          kind: 'connection',
          identifier: 'connection',
          icon: VaultGlyph.warning,
          iconColor: const Color(0xFFD7B481),
          message: 'Airplane Mode is off. Wi-Fi is on.',
          onTap: () => calls++,
          actions: const [Text('Open connection settings')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('home-guidance-connection'));
    for (final point in [
      tester.getCenter(
        find.descendant(of: card, matching: find.byType(VaultIcon)),
      ),
      tester.getCenter(find.text('Airplane Mode is off. Wi-Fi is on.')),
      tester.getCenter(find.text('Open connection settings')),
    ]) {
      final before = calls;
      await tester.tapAt(point);
      await tester.pump();
      expect(calls, before + 1);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'only dismissible guidance exposes a non-overlapping 44px Close action',
    (tester) async {
      viewport(tester, const Size(320, 740));
      const message =
          'The scan could not be completed. Start a new scan and try again.';
      var dismissals = 0;
      await tester.pumpWidget(
        _home(
          scale: 2,
          logicalSize: const Size(320, 740),
          action: () {},
          guidance: HomeGuidanceCard(
            icon: VaultGlyph.info,
            message: message,
            kind: 'notice',
            onClose: () => dismissals++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final close = vaultControl(VaultSemanticIds.actionClose);
      final card = find.byKey(const ValueKey('home-guidance-notice'));
      expect(close, findsOneWidget);
      expect(tester.getSize(close), const Size.square(44));
      expect(tester.getSemantics(close).label, 'Close');
      final hitRect = tester.getRect(close);
      final cardRect = tester.getRect(card);
      final iconRect = tester.getRect(
        find.descendant(of: close, matching: find.byType(VaultIcon)),
      );
      expect(cardRect.contains(hitRect.topLeft), isTrue);
      expect(cardRect.contains(hitRect.bottomRight), isTrue);
      expect(cardRect.right - iconRect.right, 16);
      expect(iconRect.center, hitRect.center);
      expect(
        tester
            .widget<Material>(
              find.ancestor(of: close, matching: find.byType(Material)).first,
            )
            .type,
        MaterialType.transparency,
      );
      expect(
        find.descendant(of: card, matching: find.byType(Tooltip)),
        findsNothing,
      );
      expect(
        tester.getRect(find.text(message)).right,
        lessThanOrEqualTo(tester.getRect(close).left),
      );

      await tester.tap(close);
      await tester.pump(const Duration(milliseconds: 139));
      expect(dismissals, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(dismissals, 1);

      for (final kind in [
        'unavailable',
        'busy',
        'unconfirmed',
        'connection',
        'introduction',
      ]) {
        await tester.pumpWidget(
          _home(
            action: () {},
            guidance: HomeGuidanceCard(
              icon: VaultGlyph.info,
              message: kind,
              kind: kind,
            ),
          ),
        );
        await tester.pump();
        expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
      }
    },
  );

  testWidgets('all four Close hit-target corners work without a tooltip', (
    tester,
  ) async {
    var dismissals = 0;
    await tester.pumpWidget(
      _home(
        reduced: true,
        action: () {},
        guidance: HomeGuidanceCard(
          icon: VaultGlyph.info,
          message: 'Failure',
          kind: 'notice',
          onClose: () => dismissals++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final close = vaultControl(VaultSemanticIds.actionClose);
    final rect = tester.getRect(close).deflate(1);
    for (final point in [
      rect.topLeft,
      rect.topRight,
      rect.bottomLeft,
      rect.bottomRight,
    ]) {
      await tester.tapAt(point);
    }
    expect(dismissals, 4);
    final press = await tester.startGesture(rect.center);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(Tooltip), findsNothing);
    await press.up();
  });

  testWidgets('reduced motion dismisses guidance without a fade delay', (
    tester,
  ) async {
    var dismissals = 0;
    await tester.pumpWidget(
      _home(
        reduced: true,
        action: () {},
        guidance: HomeGuidanceCard(
          icon: VaultGlyph.info,
          message: 'Failure',
          kind: 'notice',
          onClose: () => dismissals++,
        ),
      ),
    );
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    expect(dismissals, 1);
  });

  testWidgets(
    'All approved Home and Scan covers use literal manifest alignments',
    (tester) async {
      viewport(tester);
      final manifest = jsonDecode(
        File('../design/home-art/manifest.json').readAsStringSync(),
      ) as Map;
      for (final art in HomeArt.values) {
        await tester.pumpWidget(_home(art: art, action: () {}));
        await tester.pumpAndSettle();
        for (final (kind, asset) in [
          ('home', art.homeAsset),
          ('scan', art.scanAsset),
        ]) {
          final image = tester.widget<Image>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is Image &&
                  widget.image is AssetImage &&
                  (widget.image as AssetImage).assetName == asset,
            ),
          );
          final position = (manifest[kind][art.name]['alignment'] as List)
              .cast<num>();
          expect(image.fit, BoxFit.cover);
          expect(
            image.alignment,
            Alignment(position[0].toDouble(), position[1].toDouble()),
          );
        }
      }
    },
  );
}
