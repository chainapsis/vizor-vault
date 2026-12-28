import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';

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
