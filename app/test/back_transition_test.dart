import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/native/app_version_client.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';
import 'package:vizor_vault/features/setup/screens/setup_lock_screen.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';

Future<void> _predict(
  WidgetTester tester,
  String method, [
  double progress = 0,
]) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
  SystemChannels.backGesture.name,
  const StandardMethodCodec().encodeMethodCall(
    MethodCall(method, {
      'progress': progress,
      'swipeEdge': 0,
      'touchOffset': [0.0, 360.0],
    }),
  ),
  null,
);

Future<Future<void> Function(bool)> _drag(
  WidgetTester tester,
  TargetPlatform platform,
) async {
  if (platform == TargetPlatform.iOS) {
    final touch = await tester.startGesture(const Offset(2, 360));
    await touch.moveBy(const Offset(156, 0));
    await tester.pump();
    return (commit) => commit ? touch.up() : touch.cancel();
  }
  await _predict(tester, 'startBackGesture');
  await _predict(tester, 'updateBackGestureProgress', .4);
  await tester.pump();
  return (commit) =>
      _predict(tester, commit ? 'commitBackGesture' : 'cancelBackGesture');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets('a declined asynchronous back restores the same page', (
    tester,
  ) async {
    final gate = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
        home: VaultIosEdgeBack(
          enabled: true,
          identity: 'editor',
          dismissImmediately: true,
          backdrop: (_) => const Text('Preview'),
          onSystemBack: () {},
          onBack: () => gate.future,
          child: const Scaffold(body: Text('Editor')),
        ),
      ),
    );
    final commit = await _drag(tester, TargetPlatform.iOS);
    await commit(true);
    await tester.pump();
    expect(tester.getTopLeft(find.text('Editor')).dx, greaterThan(156));
    expect(find.text('Preview'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Editor')).dx, 0);
    expect(find.text('Preview'), findsNothing);
  });

  testWidgets('faster releases travel further on the first settling frame', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    Future<double> sample(double velocity) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
          home: VaultIosEdgeBack(
            key: ValueKey(velocity),
            enabled: true,
            identity: 'public',
            backdrop: (_) => const Text('Previous'),
            onSystemBack: () {},
            onBack: () {},
            child: const Scaffold(body: Text('Page')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.flingFrom(
        const Offset(2, 360),
        const Offset(140, 0),
        velocity,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final x = tester.getTopLeft(find.text('Page')).dx;
      await tester.pumpAndSettle();
      return x;
    }

    final slow = await sample(900);
    final fast = await sample(3000);
    expect(slow, greaterThan(140));
    expect(fast, greaterThan(slow + 10));
  });

  for (final addition in [false, true]) {
    testWidgets(
      'setup Back previews only the preceding public step, addition=$addition',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await rig.dispose();
        });
        if (!addition) rig.empty();
        await rig.app.refreshInventory();
        if (addition) rig.app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> preview(Type current, Type? previous) async {
          final end = await _drag(tester, TargetPlatform.iOS);
          expect(
            tester.getTopLeft(find.byType(current).last).dx,
            previous == null ? 0 : closeTo(156, .01),
          );
          if (previous != null) {
            expect(find.byType(previous), findsOneWidget);
          } else {
            expect(find.byKey(const ValueKey('vault-back-veil')), findsNothing);
          }
          await end(false);
          await tester.pumpAndSettle();
          expect(find.byType(current), findsOneWidget);
        }

        if (addition) {
          await rig.app.addWallet();
          await tester.pumpAndSettle();
          await preview(HowItWorksScreen, SettingsScreen);
          rig.app.continueAdditionIntroduction();
          await tester.pumpAndSettle();
        }
        await preview(WelcomeScreen, null);
        await rig.app.begin();
        await tester.pumpAndSettle();
        if (!addition) {
          await preview(HowItWorksScreen, WelcomeScreen);
          rig.app.continueSetupIntroduction();
          await tester.pumpAndSettle();
        }
        await preview(
          SetupPreparationScreen,
          addition ? WelcomeScreen : HowItWorksScreen,
        );
        await rig.app.inspectProtection();
        await tester.pump();
        final end = await _drag(tester, TargetPlatform.iOS);
        final steps = tester.widgetList<SetupPreparationScreen>(
          find.byType(SetupPreparationScreen),
        );
        expect(steps.map((step) => (step.checking, step.preview)), [
          (false, true),
          (true, false),
        ]);
        await end(false);
        await tester.pumpAndSettle();
        final run = rig.app.launchRecovery(rig.app.setupMode);
        await tester.pumpAndSettle();
        await preview(SetupLockScreen, null);
        final leave = await _drag(tester, TargetPlatform.iOS);
        await leave(true);
        await tester.pumpAndSettle();
        await run;
        expect(rig.app.setupFlow.active, isFalse);
        expect(
          rig.app.stage,
          addition ? AppStage.welcome : AppStage.protection,
        );
      },
    );
  }

  testWidgets('a settings preview makes no version channel request', (
    tester,
  ) async {
    final rig = RetirementRig();
    await rig.app.refreshInventory();
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    messenger.setMockMethodCallHandler(AppVersionClient.channel, (call) async {
      if (call.method == 'appVersion') reads++;
      throw MissingPluginException(call.method);
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(AppVersionClient.channel, null);
      await tester.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
    });
    for (final preview in [true, false]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
          home: SettingsScreen(
            key: ValueKey(preview),
            controller: rig.app,
            preview: preview,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reads, preview ? 0 : 1);
    }
  });

  testWidgets('keyboard descent does not rebuild the public preview', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    tester.view.viewInsets = const FakeViewPadding(bottom: 316);
    final insets = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
        home: VaultIosEdgeBack(
          enabled: true,
          identity: 'editor',
          backdrop: (context) {
            insets.add(MediaQuery.viewInsetsOf(context).bottom);
            return const Text('Preview');
          },
          onSystemBack: () {},
          onBack: () {},
          child: const Scaffold(body: Text('Page')),
        ),
      ),
    );
    final end = await _drag(tester, TargetPlatform.iOS);
    for (final bottom in [200.0, 100.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: bottom);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(insets, [0.0]);
    await end(false);
    await tester.pumpAndSettle();
  });

  for (final surface in ['preview', 'section', 'route', 'nested']) {
    for (final reduced in [false, true]) {
      testWidgets('$surface back parallax and veil, reduced=$reduced', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(400, 844);
        addTearDown(tester.view.reset);
        final nav = GlobalKey<NavigatorState>();
        final route = surface == 'route' || surface == 'nested';
        final section = surface == 'section';
        final done = ValueNotifier(false);
        addTearDown(done.dispose);
        const front = ValueKey('moving-front');
        const back = ValueKey('moving-back');
        const background = ColoredBox(key: back, color: Colors.white);
        const foreground = ColoredBox(key: front, color: Colors.blue);
        final page = ValueListenableBuilder(
          valueListenable: done,
          builder: (_, landed, _) => VaultIosEdgeBack(
            enabled: !landed,
            identity: landed,
            sectionBack: section && !landed,
            backdrop: section || landed ? null : (_) => background,
            onSystemBack: () {},
            onBack: () => done.value = true,
            child: section
                ? VaultSectionStack(
                    index: landed ? 0 : 1,
                    children: const [background, foreground],
                  )
                : landed
                ? background
                : foreground,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: child!,
            ),
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              transitionsBuilder: VaultBackPageRoute.transition,
              transitionDuration: Duration.zero,
              allowSnapshotting: false,
              pageBuilder: (_, _, _) => !route
                  ? page
                  : surface == 'nested'
                  ? const SizedBox.expand()
                  : background,
            ),
          ),
        );
        if (surface == 'nested') {
          nav.currentState!.push(
            VaultBackPageRoute(pageBuilder: (_, _, _) => background),
          );
          await tester.pumpAndSettle();
        }
        if (route) {
          nav.currentState!.push(
            VaultBackPageRoute(
              pageBuilder: (context, _, _) => VaultIosEdgeBack(
                enabled: true,
                onSystemBack: () => Navigator.pop(context),
                onBack: () => Navigator.pop(context),
                child: foreground,
              ),
            ),
          );
        }
        await tester.pumpAndSettle();
        final veil = find.byKey(const ValueKey('vault-back-veil'));
        expect(veil, findsNothing);
        final drag = await tester.startGesture(const Offset(2, 360));
        for (final delta in [100.0, 200.0, 400.0]) {
          await drag.moveTo(Offset(2 + delta, 360));
          await tester.pump();
          expect(
            tester.getTopLeft(find.byKey(front)).dx,
            closeTo(reduced ? 0 : delta, .1),
          );
          if (reduced) {
            expect(veil, findsNothing);
            expect(find.byKey(back), findsNothing);
            continue;
          }
          final depth = 1 - delta / 400;
          expect(
            tester.getTopLeft(find.byKey(back)).dx,
            closeTo(-120 * depth, .1),
          );
          if (depth == 0) {
            expect(veil, findsNothing);
          } else {
            expect(
              tester.widget<ColoredBox>(veil).color.a,
              closeTo(.10 * depth, .001),
            );
          }
        }
        await drag.up();
        await tester.pumpAndSettle();
        expect(veil, findsNothing);
        expect(tester.getTopLeft(find.byKey(back)).dx, 0);
        expect(find.byKey(front), findsNothing);
      });
    }
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    final viewport = (
      name: '390-light',
      size: const Size(390, 844),
      textScale: 1.0,
      brightness: Brightness.light,
    );
    testWidgets(
      '$platform page tracks progress and honors cancellation and fences',
      (tester) async {
        configureCaptureViewport(tester, viewport);
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
        final nav = GlobalKey<NavigatorState>();
        final fenced = ValueNotifier(false);
        addTearDown(fenced.dispose);
        var exits = 0;
        double? animationAtPop;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            navigatorKey: nav,
            home: const Scaffold(body: Text('Previous')),
          ),
        );
        nav.currentState!.push(
          VaultBackPageRoute(
            pageBuilder: (context, _, _) => ValueListenableBuilder(
              valueListenable: fenced,
              builder: (context, blocked, _) => StepScaffold(
                title: 'Details',
                backFenced: blocked,
                onBack: () {
                  animationAtPop = ModalRoute.of(context)!.animation!.value;
                  exits++;
                  Navigator.of(context).pop();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final page = find.byType(StepScaffold);
        double shift() => tester.getTopLeft(page).dx;
        final cancel = await _drag(tester, platform);
        expect(shift(), closeTo(156, .1));
        expect(find.text('Previous'), findsOneWidget);
        expect(exits, 0);
        await cancel(false);
        await tester.pumpAndSettle();
        expect(shift(), 0);
        expect(exits, 0);
        fenced.value = true;
        await tester.pump();
        final blocked = await _drag(tester, platform);
        expect(shift(), 0);
        await blocked(true);
        await tester.pumpAndSettle();
        expect(exits, 0);
        fenced.value = false;
        await tester.pump();
        final invalidated = await _drag(tester, platform);
        fenced.value = true;
        await tester.pump();
        await invalidated(true);
        await tester.pumpAndSettle();
        expect(shift(), 0);
        expect(exits, 0);
        fenced.value = false;
        await tester.pump();
        final commit = await _drag(tester, platform);
        await commit(true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(shift(), greaterThan(156));
        await tester.pumpAndSettle();
        expect(exits, 1);
        expect(animationAtPop, lessThan(.001));
        expect(nav.currentState!.canPop(), isFalse);
      },
    );

    testWidgets('$platform reduced motion still allows back without sliding', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          navigatorKey: nav,
          home: const Scaffold(body: Text('Previous')),
        ),
      );
      nav.currentState!.push(
        VaultBackPageRoute(
          pageBuilder: (context, _, _) => StepScaffold(
            title: 'Details',
            onBack: () => Navigator.pop(context),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final commit = await _drag(tester, platform);
      expect(tester.getTopLeft(find.byType(StepScaffold)).dx, 0);
      expect(find.text('Previous'), findsNothing);
      await commit(true);
      await tester.pumpAndSettle();
      expect(nav.currentState!.canPop(), isFalse);
    });

    testWidgets('$platform Settings reveals Home and returns only on commit', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport);
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      final rig = RetirementRig();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await rig.dispose();
      });
      await rig.app.refreshInventory();
      final boundary = GlobalKey();
      final covered = ValueNotifier(false);
      addTearDown(covered.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          home: RepaintBoundary(
            key: boundary,
            child: ValueListenableBuilder(
              valueListenable: covered,
              builder: (_, blocked, child) =>
                  VaultBackGate(blocked: blocked, child: child!),
              child: ProductShell(controller: rig.app),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      rig.app.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      final cancel = await _drag(tester, platform);
      expect(
        tester.getTopLeft(find.byType(SettingsScreen)).dx,
        closeTo(156, .1),
      );
      expect(find.byType(HomeScreen), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'settings-back-${platform.name}',
        viewport: viewport,
        primaryControls: const [],
      );
      await cancel(false);
      await tester.pumpAndSettle();
      expect(rig.app.section, AppSection.settings);
      expect(tester.getTopLeft(find.byType(SettingsScreen)).dx, 0);
      final interrupted = await _drag(tester, platform);
      covered.value = true;
      await tester.pump();
      await interrupted(true);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byType(SettingsScreen)).dx, 0);
      expect(rig.app.section, AppSection.settings);
      covered.value = false;
      await tester.pump();
      final commit = await _drag(tester, platform);
      await commit(true);
      await tester.pumpAndSettle();
      expect(rig.app.section, AppSection.home);
      expect(find.byType(SettingsScreen), findsNothing);
      rig.app.openAccountReveal();
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.accountReveal);
      final dismiss = await _drag(tester, platform);
      expect(find.byType(HomeScreen), findsOneWidget);
      await dismiss(false);
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.accountReveal);
      expect(find.byType(HomeScreen), findsNothing);
      if (platform == TargetPlatform.android) {
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(rig.app.stage, AppStage.accountReveal);
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.shell);
      }
    });
  }
}
