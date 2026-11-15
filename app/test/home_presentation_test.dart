import 'dart:ui' show SemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/scroll_affordance.dart';
import 'package:vault/ui/vault_icon.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

Widget _home({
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
  for (final brightness in Brightness.values) {
    testWidgets('dark Home hero keeps status icons legible in $brightness', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_home(brightness: brightness));
      final overlay = find.descendant(
        of: find.byType(HomePresentation),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is AnnotatedRegion<SystemUiOverlayStyle> &&
              widget.value.statusBarBrightness == Brightness.dark &&
              widget.value.statusBarIconBrightness == Brightness.light,
        ),
      );
      expect(overlay, findsOneWidget);
    });
  }
  for (final brightness in Brightness.values) {
    testWidgets(
      'compact Home keeps panel content on the panel surface in $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          _home(
            brightness: brightness,
            logicalSize: const Size(320, 568),
            guidance: const HomeGuidanceCard(
              icon: VaultGlyph.link,
              message: 'Message',
              kind: 'panel-surface',
            ),
          ),
        );
        final dark = brightness == Brightness.dark;
        final surface = dark ? AppColors.darkBase : Colors.white;
        final onSurface = buildAppTheme(brightness).colorScheme.onSurface;
        final panel = find.byKey(const ValueKey('home-action-panel'));
        Color boxColor(Finder of) =>
            (tester
                        .widget<DecoratedBox>(
                          find
                              .descendant(
                                of: of,
                                matching: find.byType(DecoratedBox),
                              )
                              .first,
                        )
                        .decoration
                    as BoxDecoration)
                .color!;
        final card = find.descendant(
          of: panel,
          matching: find.byKey(const ValueKey('home-guidance-panel-surface')),
        );
        expect(boxColor(card), surface);
        expect(
          tester
              .renderObject<RenderParagraph>(find.text('Message'))
              .text
              .style!
              .color,
          onSurface,
        );
        final chip = find.descendant(
          of: panel,
          matching: find.byType(HomeNetworkChip),
        );
        expect(boxColor(chip), surface);
        expect(
          tester
              .renderObject<RenderParagraph>(find.text('Zcash mainnet'))
              .text
              .style!
              .color,
          onSurface,
        );
        expect(
          (tester.widget<Container>(panel).padding! as EdgeInsets).bottom,
          16 + 34,
          reason: 'The last tile clears the home indicator.',
        );
      },
    );
  }

  for (final size in const [Size(390, 844), Size(320, 568)]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'a warning card keeps a legible warning mark at ${size.width} $brightness',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            _home(
              brightness: brightness,
              logicalSize: size,
              guidance: const HomeGuidanceCard(
                icon: VaultGlyph.warning,
                warning: true,
                message: 'Turn off Wi-Fi.',
                kind: 'connection',
              ),
            ),
          );
          final card = find.byKey(const ValueKey('home-guidance-connection'));
          final surface =
              (tester
                          .widget<DecoratedBox>(
                            find
                                .descendant(
                                  of: card,
                                  matching: find.byType(DecoratedBox),
                                )
                                .first,
                          )
                          .decoration
                      as BoxDecoration)
                  .color!;
          final mark = tester
              .widget<VaultIcon>(
                find.descendant(of: card, matching: find.byType(VaultIcon)),
              )
              .color!;
          final a = mark.computeLuminance() + .05;
          final b = surface.computeLuminance() + .05;
          expect(
            a > b ? a / b : b / a,
            greaterThanOrEqualTo(3),
            reason: 'The mark is what tells this card from ordinary guidance.',
          );
          expect(
            mark,
            isNot(
              tester
                  .renderObject<RenderParagraph>(find.text('Turn off Wi-Fi.'))
                  .text
                  .style!
                  .color,
            ),
          );
        },
      );
    }
  }

  testWidgets(
    'compact Home never fades its dark hero toward the light ground',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_home(logicalSize: const Size(320, 568)));
      await tester.pumpAndSettle();
      final scroll = find.byKey(const ValueKey('home-compact-scroll'));
      await tester.drag(scroll, const Offset(0, -80));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        greaterThan(24),
      );
      final topFade = find.byKey(const ValueKey('scroll-top-fade'));
      expect(
        topFade.evaluate().isEmpty || tester.getSize(topFade).height == 0,
        isTrue,
        reason: 'A ground-colored fade over the hero reads as white haze.',
      );
      await tester.drag(scroll, const Offset(0, 80));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
    },
  );

  testWidgets('short guidance takes its content height above the panel', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _home(
        logicalSize: const Size(430, 932),
        guidance: const HomeGuidanceCard(
          icon: VaultGlyph.info,
          message: 'One line.',
          kind: 'short',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = tester.getRect(
      find.byKey(const ValueKey('home-guidance-short')),
    );
    final panel = tester.getRect(
      find.byKey(const ValueKey('home-action-panel')),
    );
    expect(card.height, 76, reason: 'No empty surface below one line.');
    expect(card.bottom, panel.top - 12);
  });

  for (final size in const [Size(375, 812), Size(390, 844), Size(430, 932)]) {
    testWidgets(
      'two lines and an action row fit above the panel at ${size.width}x${size.height}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Widget home(String message) => _home(
          logicalSize: size,
          action: () {},
          guidance: HomeGuidanceCard(
            kind: 'notice',
            icon: VaultGlyph.info,
            message: message,
            onClose: () {},
            actions: const [
              Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('Details for support'),
              ),
            ],
          ),
        );
        await tester.pumpWidget(
          home('The scan could not be completed. Start a new scan and try.'),
        );
        await tester.pumpAndSettle();
        final panel = tester.getRect(
          find.byKey(const ValueKey('home-action-panel')),
        );
        final card = tester.getRect(
          find.byKey(const ValueKey('home-guidance-notice')),
        );
        final message = tester.getRect(find.textContaining('The scan could'));
        final action = tester.getRect(find.text('Details for support'));
        expect(message.height, 44, reason: 'The fixture wraps to two lines.');
        expect(card.bottom, panel.top - 12);
        expect(message.top, greaterThanOrEqualTo(card.top + 14));
        expect(action.bottom, lessThanOrEqualTo(card.bottom - 14));
        expect(find.text('Details for support').hitTestable(), findsOneWidget);
        expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
        final dial = tester.getRect(vaultControl('scan'));
        expect(dial.size, const Size.square(254));
        expect(
          tester.getRect(find.text('Scan request')).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byType(HomeNetworkChip)).top - 12,
          ),
        );

        await tester.pumpWidget(
          home(List.filled(6, 'The scan could not be completed.').join(' ')),
        );
        await tester.pumpAndSettle();
        expect(tester.getRect(vaultControl('scan')), dial);
        final pinned = tester.getRect(find.text('Details for support'));
        final longCard = tester.getRect(
          find.byKey(const ValueKey('home-guidance-notice')),
        );
        expect(pinned.bottom, lessThanOrEqualTo(longCard.bottom - 14));
        expect(find.text('Details for support').hitTestable(), findsOneWidget);
        expect(
          find.byKey(const ValueKey('scroll-bottom-fade')),
          findsOneWidget,
          reason: 'Only the message scrolls.',
        );
      },
    );
  }

  testWidgets('long guidance keeps the dial fixed and its action reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var opened = 0;
    await tester.pumpWidget(
      _home(
        action: () {},
        guidance: HomeGuidanceCard(
          kind: 'notice',
          icon: VaultGlyph.info,
          message: List.filled(6, 'The scan could not be completed.').join(' '),
          actions: [
            TextButton(
              onPressed: () => opened++,
              child: const Text('Details for support'),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final dial = tester.getRect(vaultControl('scan'));
    final guidance = tester.getRect(find.byType(HomeGuidanceCard));
    expect(dial.center, const Offset(195, 339));
    expect(guidance.top, greaterThanOrEqualTo(dial.bottom + 22 + 22 + 12));
    expect(guidance.bottom, 682);
    final overflow = tester.widget<ScrollAffordance>(
      find.descendant(
        of: find.byType(HomeGuidanceCard),
        matching: find.byType(ScrollAffordance),
      ),
    );
    expect(
      overflow.fadeColor,
      AppColors.darkBase,
      reason: 'Dark guidance must not fade to the light page ground',
    );
    await tester.ensureVisible(find.text('Details for support'));
    await tester.tap(find.text('Details for support'));
    await tester.pump();
    expect(opened, 1);
    expect(tester.getRect(vaultControl('scan')), dial);
    expect(tester.takeException(), isNull);
  });
  testWidgets('dial is the only 254 point scan target and stays fixed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    try {
      for (final guidance in <HomeGuidanceCard?>[
        null,
        const HomeGuidanceCard(
          icon: VaultGlyph.info,
          message: 'Connect a wallet app.',
          kind: 'introduction',
        ),
      ]) {
        await tester.pumpWidget(_home(action: () {}, guidance: guidance));
        await tester.pumpAndSettle();
        final scan = find.byKey(const ValueKey('scan'));
        expect(tester.getSize(scan), const Size.square(254));
        expect(tester.getCenter(scan), const Offset(195, 339));
        expect(find.bySemanticsLabel('Scan request'), findsOneWidget);
        expect(find.text('Scan request'), findsOneWidget);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('home-action-panel')))
              .height,
          150,
        );
      }
    } finally {
      semantics.dispose();
    }
  });
  for (final size in const [Size(390, 844), Size(320, 568)]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'Home marks Testnet with the caution ink at ${size.width} $brightness',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          Color ink(String label) => tester
              .renderObject<RenderParagraph>(find.text(label))
              .text
              .style!
              .color!;
          Widget home(String label, {required bool caution}) => MaterialApp(
            theme: buildAppTheme(brightness),
            home: MediaQuery(
              data: MediaQueryData(size: size),
              child: Scaffold(
                body: HomePresentation(
                  header: const SizedBox.shrink(),
                  network: HomeNetworkChip(label: label, caution: caution),
                  connect: const SizedBox.shrink(),
                  receive: const SizedBox.shrink(),
                  scan: const SizedBox.shrink(),
                ),
              ),
            ),
          );
          await tester.pumpWidget(home('Zcash mainnet', caution: false));
          final plain = ink('Zcash mainnet');
          await tester.pumpWidget(home('Zcash testnet', caution: true));
          final context = tester.element(find.byType(HomeNetworkChip));
          final onPanel = size.height < 812;
          expect(
            ink('Zcash testnet'),
            onPanel ? context.warningMark : AppColors.warning,
          );
          expect(ink('Zcash testnet'), isNot(plain));
          expect(
            tester
                .widget<VaultIcon>(
                  find.descendant(
                    of: find.byType(HomeNetworkChip),
                    matching: find.byType(VaultIcon),
                  ),
                )
                .color,
            ink('Zcash testnet'),
          );
        },
      );
    }
  }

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
            enabled ? 1 : .4,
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
        final art = tester.getRect(
          find.byKey(const ValueKey('home-dial-ground')),
        );
        final panel = tester.getRect(
          find.byKey(const ValueKey('home-action-panel')),
        );
        expect(art.top, 0);
        expect(art.height, 718);
        expect(panel.top, 694);
        expect(panel.height, 150);
        expect(panel.bottom, 844);
        expect(art.bottom - panel.top, 24);
        final connect = tester.getRect(find.byKey(const ValueKey('connect')));
        final receive = tester.getRect(find.byKey(const ValueKey('receive')));
        final scan = tester.getRect(find.byKey(const ValueKey('scan')));
        expect(connect.height, 96);
        expect(receive.height, 96);
        expect(scan.height, 254);
        expect(connect.left, 16);
        expect(receive.left - connect.right, 12);
        expect(scan.bottom, lessThan(connect.top));
        expect(panel.bottom - connect.bottom, 34);
        expect(
          tester
              .getRect(find.byKey(const ValueKey('home-guidance-introduction')))
              .bottom,
          panel.top - 12,
        );
        expect(find.byType(Scrollbar), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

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
        tester.getSize(find.byKey(const ValueKey('home-dial-ground'))).height,
        377,
      );
      final panel = tester.getRect(
        find.byKey(const ValueKey('home-action-panel')),
      );
      final notice = tester.getRect(
        find.byKey(const ValueKey('home-guidance-introduction')),
      );
      expect(panel.top, 353);
      expect(
        notice.top,
        tester.getRect(find.byType(HomeNetworkChip)).bottom + 12,
      );
      final connect = tester.getRect(find.byKey(const ValueKey('connect')));
      final receive = tester.getRect(find.byKey(const ValueKey('receive')));
      expect(receive.top - connect.bottom, 12);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('receive')),
        200,
        scrollable: find.byType(Scrollable),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('receive')).hitTestable(),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('scan')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scan')).hitTestable(), findsOneWidget);
      expect(find.byType(Scrollbar), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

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
          warning: true,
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
    viewport(tester);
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
    viewport(tester);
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
    'compact Home uses dark status icons once the light panel covers the status bar',
    (t) async {
      t.view.physicalSize = const Size(320, 740);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 740),
              padding: EdgeInsets.only(top: 47, bottom: 34),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              body: HomePresentation(
                header: const SafeArea(child: Text('Account 0')),
                network: const HomeNetworkChip(label: 'Zcash mainnet'),
                connect: HomeActionTile(
                  label: 'Connect a wallet app',
                  icon: VaultGlyph.link,
                  identifier: 'connect',
                  onTap: () {},
                ),
                receive: HomeActionTile(
                  label: 'Check receive address',
                  icon: VaultGlyph.shieldCheck,
                  identifier: 'receive',
                  onTap: () {},
                ),
                scan: HomeDialButton(
                  label: 'Scan request',
                  identifier: 'scan',
                  onTap: () {},
                ),
                guidance: HomeGuidanceCard(
                  kind: 'connection',
                  warning: true,
                  icon: VaultGlyph.warning,
                  message: 'Airplane Mode is off. Wi-Fi is on. Bluetooth is on. USB debugging is on.',
                  actions: const [
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('Open connection settings'),
                    ),
                    Text(
                      'Connection settings could not be opened. Open system settings manually and check again.',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.drag(
        find.byKey(const ValueKey('home-compact-scroll')),
        const Offset(0, -1000),
      );
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(find.byKey(const ValueKey('home-action-panel'))).dy,
        lessThan(0),
      );
      expect(
        SystemChrome.latestStyle?.statusBarIconBrightness,
        Brightness.dark,
      );
    },
  );
}
