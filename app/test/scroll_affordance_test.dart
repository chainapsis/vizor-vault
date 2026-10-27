import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/scroll_affordance.dart';

void main() {
  testWidgets('uses the transient Vault scrollbar geometry and theme color', (
    tester,
  ) async {
    const thumbColor = Color(0xFF345678);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          scrollbarTheme: const ScrollbarThemeData(
            thumbColor: WidgetStatePropertyAll(thumbColor),
          ),
        ),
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

    final scrollbar = tester.widget<RawScrollbar>(find.byType(RawScrollbar));
    expect(scrollbar.controller, same(controller));
    expect(scrollbar.thumbVisibility, isFalse);
    expect(scrollbar.trackVisibility, isFalse);
    expect(scrollbar.thickness, 6);
    expect(scrollbar.radius, const Radius.circular(3));
    expect(scrollbar.mainAxisMargin, 12);
    expect(scrollbar.thumbColor, thumbColor);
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
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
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
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
      controller.jumpTo(0);
      await tester.pumpAndSettle();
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
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
  });
}
