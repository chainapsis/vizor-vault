import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/probes/motion_probe.dart';
import 'package:seal/ui/app_theme.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  testWidgets(
    'diagnostic runs without wallet services and never invents timings',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: const MotionProbe(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Run paper reveal').hitTestable(),
        150,
      );
      await tester.tap(find.text('Run paper reveal'));
      await tester.pump();
      expect(find.byKey(const ValueKey('vault-entry-reveal')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump();
      expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
      await tester.scrollUntilVisible(
        find.textContaining('missing-frame-evidence'),
        200,
      );
      expect(find.textContaining('missing-frame-evidence'), findsOneWidget);
      expect(
        find.textContaining('"windowCorrelationKey": "engineFrameNumber"'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('diagnostic disposal cancels observation and drain', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: MotionProbe()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Run paper reveal').hitTestable(),
      150,
    );
    await tester.tap(find.text('Run paper reveal'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
    expect(tester.takeException(), isNull);
  });

  for (final systemSetting in [false, true]) {
    testWidgets(
      '${systemSetting ? 'system' : 'diagnostic'} reduced motion has no reveal wait',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: systemSetting),
                child: const MotionProbe(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (!systemSetting) {
          await tester.scrollUntilVisible(
            find.text('Reduce motion for diagnostic').hitTestable(),
            150,
          );
          await tester.tap(find.byType(CheckboxListTile));
          await tester.pump();
        }
        await tester.scrollUntilVisible(
          find.text('Run paper reveal').hitTestable(),
          150,
        );
        await tester.tap(find.text('Run paper reveal'));
        await tester.pump();
        expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
        await tester.pump(const Duration(milliseconds: 1600));
        await tester.pump();
        await tester.scrollUntilVisible(find.textContaining('no-reveal'), 200);
        expect(find.textContaining('"reducedMotion": true'), findsOneWidget);
        expect(find.textContaining('missing-frame-evidence'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('background interruption hides the reveal without replay', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: MotionProbe()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Run paper reveal').hitTestable(),
      150,
    );
    await tester.tap(find.text('Run paper reveal'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsOneWidget);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    await tester.scrollUntilVisible(find.textContaining('interrupted'), 200);
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(find.textContaining('"outcome": "interrupted"'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
