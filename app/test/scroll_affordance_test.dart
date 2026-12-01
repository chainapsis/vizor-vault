import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/scroll_affordance.dart';

void main() {
  testWidgets('product scroll behavior never injects platform scrollbars', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        scrollBehavior: const VaultScrollBehavior(),
        home: Scaffold(
          body: ListView(children: const [SizedBox(height: 1600)]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Scrollbar), findsNothing);
    expect(find.byType(RawScrollbar), findsNothing);
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.drag(find.byType(ListView), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
  });

  testWidgets('long content uses pointer-transparent smoothstep fades', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScrollAffordance(
            controller: controller,
            builder: (scroll) => ListView(
              controller: scroll,
              children: const [SizedBox(height: 1600)],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final topFade = find.byKey(const ValueKey('scroll-top-fade'));
    final bottomFade = find.byKey(const ValueKey('scroll-bottom-fade'));
    expect(controller.hasClients, isTrue);
    expect(find.byType(Scrollbar), findsNothing);
    expect(find.byType(RawScrollbar), findsNothing);
    expect(topFade, findsOneWidget);
    expect(bottomFade, findsOneWidget);
    expect(tester.getSize(topFade).height, 24);
    expect(tester.getSize(bottomFade).height, 32);
    expect(
      tester
          .element(topFade)
          .findAncestorWidgetOfExactType<IgnorePointer>()!
          .ignoring,
      isTrue,
    );
    expect(
      tester
          .element(bottomFade)
          .findAncestorWidgetOfExactType<IgnorePointer>()!
          .ignoring,
      isTrue,
    );

    LinearGradient gradient(Finder finder) {
      final decoration =
          tester.widget<DecoratedBox>(finder).decoration as BoxDecoration;
      return decoration.gradient! as LinearGradient;
    }

    expect(gradient(topFade).colors.every((color) => color.a == 0), isTrue);
    expect(
      gradient(bottomFade).colors.map((color) => color.a),
      orderedEquals(const [0, 0.15625, 0.5, 0.84375, 1]),
    );

    controller.jumpTo(6);
    await tester.pumpAndSettle();
    expect(gradient(topFade).colors.first.a, closeTo(0.15625, 0.001));
    expect(gradient(topFade).colors.last.a, 0);

    controller.jumpTo(24);
    await tester.pumpAndSettle();
    expect(
      gradient(topFade).colors,
      orderedEquals(gradient(bottomFade).colors.reversed),
    );
  });

  testWidgets('custom fades keep their requested heights and surface color', (
    tester,
  ) async {
    const surface = Color(0xFFABCDEF);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScrollAffordance(
            topFadeHeight: 20,
            bottomFadeHeight: 28,
            fadeColor: surface,
            builder: (scroll) => ListView(
              controller: scroll,
              children: const [SizedBox(height: 1600)],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final topFade = find.byKey(const ValueKey('scroll-top-fade'));
    final bottomFade = find.byKey(const ValueKey('scroll-bottom-fade'));
    expect(tester.getSize(topFade).height, 20);
    expect(tester.getSize(bottomFade).height, 28);
    final decoration =
        tester.widget<DecoratedBox>(bottomFade).decoration as BoxDecoration;
    final gradient = decoration.gradient! as LinearGradient;
    expect(gradient.colors.last, surface);
  });

  testWidgets('scan surfaces keep the fade disabled through scrolling', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScrollAffordance(
            controller: controller,
            fadeEnabled: false,
            builder: (scroll) => ListView(
              controller: scroll,
              children: const [SizedBox(height: 1600)],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.position.maxScrollExtent, greaterThan(0));
    expect(find.byKey(const ValueKey('scroll-top-fade')), findsNothing);
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    expect(find.byKey(const ValueKey('scroll-top-fade')), findsNothing);
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
  });

  testWidgets(
    'content fade disappears at the end and leaves scrolling usable',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ScrollAffordance(
              controller: controller,
              builder: (scroll) => ListView(
                controller: scroll,
                children: const [SizedBox(height: 1600)],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-top-fade')), findsOneWidget);
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-top-fade')), findsOneWidget);
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-top-fade')), findsOneWidget);
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
    },
  );

  testWidgets(
    'fade clears around a focused full control and never intercepts it',
    (tester) async {
      final controller = ScrollController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      var activations = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                height: 300,
                child: ScrollAffordance(
                  controller: controller,
                  builder: (scroll) => ListView(
                    controller: scroll,
                    children: [
                      const SizedBox(height: 400),
                      TextButton(
                        key: const ValueKey('inspect-full-details-test-action'),
                        focusNode: focus,
                        onPressed: () => activations++,
                        child: const Text('Inspect full details'),
                      ),
                      const SizedBox(height: 800),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      controller.jumpTo(200);
      await tester.pumpAndSettle();
      final control = find.byKey(
        const ValueKey('inspect-full-details-test-action'),
      );
      await Scrollable.ensureVisible(tester.element(control), alignment: 1);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
      await tester.tap(control);
      expect(activations, 1);
      focus.unfocus();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
    },
  );

  for (final overflow in [0.0, 12.0, 23.0, 24.0]) {
    testWidgets('overflow $overflow keeps the 24px fade threshold', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                height: 200,
                child: ScrollAffordance(
                  controller: controller,
                  builder: (scroll) => SingleChildScrollView(
                    controller: scroll,
                    child: SizedBox(height: 200 + overflow),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.position.maxScrollExtent, overflow);
      expect(
        find.byKey(const ValueKey('scroll-bottom-fade')),
        overflow >= 24 ? findsOneWidget : findsNothing,
      );
      if (overflow > 0) {
        controller.jumpTo(overflow / 2);
        await tester.pumpAndSettle();
        expect(controller.offset, overflow / 2);
        expect(
          find.byKey(const ValueKey('scroll-top-fade')),
          overflow >= 24 ? findsOneWidget : findsNothing,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('short content needs no fade', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScrollAffordance(
            builder: (scroll) => ListView(
              controller: scroll,
              children: const [Text('Complete information')],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('scroll-top-fade')), findsNothing);
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
  });
}
