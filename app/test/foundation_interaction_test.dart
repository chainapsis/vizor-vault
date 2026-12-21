import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/motion/reveal.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';

void main() {
  testWidgets('dark button keeps its readable endpoint on each first frame', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: Center(
            child: VaultButton(label: 'Continue', onPressed: () {}),
          ),
        ),
      ),
    );
    final colors = tester.element(find.byType(VaultButton)).colors;
    Color label() => tester.widget<Text>(find.text('Continue')).style!.color!;
    Color fill() =>
        (tester
                    .widget<Container>(
                      find
                          .descendant(
                            of: find.byType(VaultButton),
                            matching: find.byType(Container),
                          )
                          .first,
                    )
                    .decoration!
                as ShapeDecoration)
            .color!;
    final finger = await tester.startGesture(
      tester.getCenter(find.text('Continue')),
    );
    await tester.pump();
    expect(fill(), colors.primary);
    expect(label(), colors.onPrimary);
    await tester.pump(const Duration(milliseconds: 16));
    expect(fill(), isNot(colors.primary));
    expect(fill(), isNot(colors.primaryPressed));
    expect(label(), isNot(colors.onPrimary));
    expect(label(), isNot(colors.onPrimaryPressed));
    await tester.pump(const Duration(milliseconds: 120));
    expect(fill(), colors.primaryPressed);
    expect(label(), colors.onPrimaryPressed);
    await finger.cancel();
    await tester.pump();
    expect(fill(), colors.primaryPressed);
    expect(label(), colors.onPrimaryPressed);
    await tester.pump(const Duration(milliseconds: 120));
    expect(fill(), colors.primary);
    expect(label(), colors.onPrimary);
  });

  testWidgets(
    'operational dark button also keeps its first-frame label color',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: Scaffold(
            body: VaultButton(label: 'Try again', onPressed: () {}),
          ),
        ),
      );
      Color label() =>
          tester.widget<Text>(find.text('Try again')).style!.color!;
      final resting = label();
      final finger = await tester.startGesture(
        tester.getCenter(find.text('Try again')),
      );
      await tester.pump();
      expect(label(), resting);
      await tester.pump(const Duration(milliseconds: 120));
      final pressed = label();
      expect(pressed, isNot(resting));
      await finger.cancel();
      await tester.pump();
      expect(label(), pressed);
      await tester.pump(const Duration(milliseconds: 120));
      expect(label(), resting);
    },
  );

  testWidgets('operational button becoming busy cancels an active pointer', (
    tester,
  ) async {
    var busy = false, calls = 0;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return VaultButton(
                label: 'Continue',
                busy: busy,
                onPressed: () => calls++,
              );
            },
          ),
        ),
      ),
    );
    final finger = await tester.startGesture(
      tester.getCenter(find.text('Continue')),
    );
    await tester.pump(const Duration(milliseconds: 16));
    update(() => busy = true);
    await tester.pump();
    await finger.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(calls, 0);
    expect(
      tester
          .widget<Pressable>(
            find.descendant(
              of: find.byType(VaultButton),
              matching: find.byType(Pressable),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
    update(() => busy = false);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });

  testWidgets('disabled shared Close cannot pop its containing task', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(body: Text('Home')),
      ),
    );
    navigator.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const Scaffold(
          body: VaultCloseButton(
            label: 'Cancel request',
            identifier: 'test.close',
            onPressed: null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(VaultCloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(VaultCloseButton), findsOneWidget);
    expect(navigator.currentState!.canPop(), isTrue);
    final colors = tester.element(find.byType(VaultCloseButton)).colors;
    final closeIcon = tester.widget<Icon>(
      find.descendant(
        of: find.byType(VaultCloseButton),
        matching: find.byType(Icon),
      ),
    );
    expect(closeIcon.color, colors.inkSecondary);
  });

  testWidgets('task title stays in navigation while setup keeps its heading', (
    tester,
  ) async {
    Future<void> show(StepPosition? progress) => tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: StepScaffold(
          key: ValueKey(progress),
          title: 'Name and picture',
          progress: progress,
          content: const [Text('Public content')],
        ),
      ),
    );
    await show(null);
    await tester.pumpAndSettle();
    expect(find.text('Name and picture'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('Name and picture')).style!.fontSize,
      17,
    );
    expect(tester.getTopLeft(find.text('Name and picture')).dy, lessThan(52));
    await show(const StepPosition(index: 0, count: 3));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.text('Name and picture')).style!.fontSize,
      30,
    );
    expect(
      tester.getTopLeft(find.text('Name and picture')).dy,
      greaterThan(52),
    );
  });

  testWidgets(
    'large bold navigation title stays clear of its scrolling content',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(boldText: true);
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: const StepScaffold(
            title: 'Connect Vizor Wallet',
            content: [Text('Public content')],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final title = tester.getRect(find.text('Connect Vizor Wallet'));
      final content = tester.getRect(find.text('Public content'));
      expect(title.height, greaterThan(44));
      expect(title.top, greaterThanOrEqualTo(0));
      expect(title.bottom, lessThan(content.top));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('returning reveal descends after a page but not after a dialog', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(body: Reveal(child: Text('Retained task'))),
      ),
    );
    await tester.pumpAndSettle();
    Finder descendant(Type type) =>
        find.descendant(of: find.byType(Reveal), matching: find.byType(type));
    final context = tester.element(find.text('Retained task'));
    showDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(title: Text('Dialog')),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pump();
    expect(
      tester.widget<FadeTransition>(descendant(FadeTransition)).opacity.value,
      1,
    );
    await tester.pumpAndSettle();
    navigator.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const Scaffold(body: Text('Covered')),
      ),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pump();
    expect(
      tester.widget<FadeTransition>(descendant(FadeTransition)).opacity.value,
      lessThan(1),
    );
    expect(
      tester
          .widget<Transform>(descendant(Transform))
          .transform
          .getTranslation()
          .y,
      lessThan(0),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<FadeTransition>(descendant(FadeTransition)).opacity.value,
      1,
    );
  });
}
