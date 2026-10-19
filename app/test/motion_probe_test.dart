import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/probes/motion_probe.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/design_tokens.dart';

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
      await tester.pump(
        HazeMotion.paperReveal + const Duration(milliseconds: 40),
      );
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

  for (final source in ['diagnostic', 'media', 'engine', 'ios']) {
    testWidgets(
      '$source reduced motion has no reveal wait and records its source',
      (tester) async {
        final systemSetting = source != 'diagnostic';
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(
              disableAnimations: source == 'engine',
              reduceMotion: source == 'ios',
            );
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => MediaQuery(
                data: source == 'media'
                    ? MediaQuery.of(context).copyWith(disableAnimations: true)
                    : MediaQuery.of(context),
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
        final report = jsonDecode(
          tester.widget<Text>(find.textContaining('no-reveal')).data!,
        ) as Map<String, dynamic>;
        expect(report['diagnosticReduceMotionOverride'], !systemSetting);
        expect(
          report['mediaDisableAnimations'],
          source == 'media' || source == 'engine',
        );
        expect(report['engineDisableAnimations'], source == 'engine');
        expect(report['engineReduceMotion'], source == 'ios');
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

  Future<void> scheduleInterruption(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: MotionProbe()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Schedule interruption run').hitTestable(),
      150,
    );
    await tester.tap(find.text('Schedule interruption run'));
    await tester.pump();
  }

  Map<String, dynamic> scheduledPlan(WidgetTester tester) {
    final node = tester.widget<Semantics>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.identifier == 'motion-schedule',
      ),
    );
    return jsonDecode(node.properties.value!) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> readReport(WidgetTester tester) async {
    final text = find.textContaining('"schema": "haze.motion-diagnostic.v1"');
    await tester.scrollUntilVisible(text, 200);
    return jsonDecode(tester.widget<Text>(text).data!) as Map<String, dynamic>;
  }

  testWidgets('scheduled run waits while idle and blocks duplicate input', (
    tester,
  ) async {
    await scheduleInterruption(tester);
    final plan = scheduledPlan(tester);
    expect(plan['state'], 'pending');
    expect(plan['runSerial'], 1);
    expect(plan['delayMs'], 4000);
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
      isNull,
    );
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).onChanged,
      isNull,
    );
    await tester.pump(const Duration(seconds: 3));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsOneWidget);
    await tester.pump(
      HazeMotion.paperReveal + const Duration(milliseconds: 40),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    final report = await readReport(tester);
    expect(report['runSerial'], 1);
    expect(report['schedule'], plan);
    expect(report['outcome'], 'reveal-hidden');
    expect(report['interruption'], isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('background before scheduled start cancels without a reveal', (
    tester,
  ) async {
    await scheduleInterruption(tester);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(scheduledPlan(tester)['state'], 'cancelled-before-start');
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('interruption latches first event and waits for resumed frame', (
    tester,
  ) async {
    await scheduleInterruption(tester);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsOneWidget);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 2));
    expect(
      find.textContaining('"schema": "haze.motion-diagnostic.v1"'),
      findsNothing,
    );
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(
      find.textContaining('"schema": "haze.motion-diagnostic.v1"'),
      findsNothing,
    );
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    final report = await readReport(tester);
    final event = report['interruption'] as Map<String, dynamic>;
    expect(report['outcome'], 'interrupted');
    expect(event['state'], 'inactive');
    expect(event['runSerial'], 1);
    expect(event['revealPresentAtLifecycle'], isTrue);
    expect(event['revealObservedBeforeLifecycle'], isTrue);
    expect(event['observedFrameCount'], greaterThan(0));
    expect(event['revealPresentOnFirstResumeFrame'], isFalse);
    expect(event['lifecycleAtPublication'], 'resumed');
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late lifecycle event cannot claim an in-flight interruption', (
    tester,
  ) async {
    await scheduleInterruption(tester);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(
      HazeMotion.paperReveal + const Duration(milliseconds: 40),
    );
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    final report = await readReport(tester);
    expect(report['outcome'], 'reveal-hidden');
    expect(
      (report['interruption'] as Map)['revealPresentAtLifecycle'],
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a second background during drain defers publication again', (
    tester,
  ) async {
    await scheduleInterruption(tester);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 200));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 2));
    expect(
      find.textContaining('"schema": "haze.motion-diagnostic.v1"'),
      findsNothing,
    );
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    final report = await readReport(tester);
    expect(
      (report['interruption'] as Map)['lifecycleAtPublication'],
      'resumed',
    );
    expect(
      (report['interruption'] as Map)['revealPresentOnFirstResumeFrame'],
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('disposing a pending schedule cancels its callback', (
    tester,
  ) async {
    await scheduleInterruption(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
    expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
