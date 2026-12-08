import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/liquid_metal.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'addition_retry_test.dart' show choose;
import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/design_capture.dart';

const _capture = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');

Future<Uint8List> pixels(WidgetTester tester, GlobalKey key) async =>
    (await tester.runAsync(() async {
      final image =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      try {
        return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
            .buffer
            .asUint8List();
      } finally {
        image.dispose();
      }
    }))!;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final mode in RecoveryMode.values) {
      for (final early in [false, true]) {
        testWidgets('${platform.name} $mode public transfer early=$early', (
          tester,
        ) async {
          configureCaptureViewport(tester, (
            name: '${platform.name}-375-light',
            size: const Size(375, 812),
            textScale: 1.0,
            brightness: Brightness.light,
          ), safeArea: true);
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          var frames = 0;
          final privatePaints = <int>[];
          final rig = RetirementRig(
            waitForHiddenFrame: () async {
              await binding.endOfFrame;
              frames++;
              // No private page may even remain mounted beneath public paint.
              privatePaints.add(
                find
                        .byType(SettingsScreen, skipOffstage: false)
                        .evaluate()
                        .length +
                    find
                        .byType(HomeContent, skipOffstage: false)
                        .evaluate()
                        .length,
              );
            },
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await rig.dispose();
          });
          final key = GlobalKey();
          await rig.app.refreshInventory();
          rig.app.selectSection(AppSection.settings);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: RepaintBoundary(
                key: key,
                child: ProductShell(controller: rig.app),
              ),
            ),
          );
          expect(
            find.byType(SettingsScreen, skipOffstage: false),
            findsOneWidget,
          );
          await rig.app.addWallet();
          await tester.pump();
          rig.app.continueAdditionIntroduction();
          await tester.pump();
          if (!early) {
            // Pixel comparisons also run without capture defines. Settle the
            // first asynchronous metal texture before recording the baseline.
            await tester.runAsync(() async {
              await ui.FragmentProgram.fromAsset(LiquidMetal.shaderAsset);
              for (final element in find.byType(LiquidMetal).evaluate()) {
                await precacheImage(
                  (element.widget as LiquidMetal).image,
                  element,
                );
              }
            });
            await precacheVisibleImages(tester);
            await tester.pumpAndSettle();
          }
          final welcome = tester.element(find.byType(WelcomeScreen));
          if (_capture.isNotEmpty && !early) {
            await captureDesignSurface(
              tester,
              boundaryKey: key,
              scenario: 'addition-${mode.name}-before',
              viewport: (
                name: '${platform.name}-375-light',
                size: const Size(375, 812),
                textScale: 1.0,
                brightness: Brightness.light,
              ),
              primaryControls: const [],
              evidence: const {
                'scope': 'public host rendering; no device custody proof',
              },
            );
          }
          final before = !early ? await pixels(tester, key) : null;
          final capacity = Completer<bool>();
          final transfer = Completer<WalletAdditionResult>();
          rig.vault.onCapacityReached = () => capacity.future;
          rig.vault.onBeginAddition = () => transfer.future;
          final running = choose(rig, mode);
          await tester.pump();
          expect(tester.element(find.byType(WelcomeScreen)), same(welcome));
          expect(
            find.byKey(const ValueKey('welcome-create')).hitTestable(),
            findsNothing,
          );
          if (before != null) {
            expect(
              listEquals(await pixels(tester, key), before),
              isTrue,
              reason: 'capacity wait must retain identical public pixels',
            );
          }
          capacity.complete(false);
          for (var i = 0; i < 4; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(
            rig.vault.additionPublicFrames,
            [true],
            reason:
                'Normal two-frame wait: frames=$frames, privatePaints=$privatePaints, preparing=${rig.app.preparingAdditionFromWelcome}',
          );
          expect(privatePaints, [0, 0]);
          expect(find.byType(WalletEntryPublicScreen), findsNothing);
          expect(
            find.byType(WelcomeScreen),
            findsOneWidget,
            reason:
                'stage=${rig.app.stage}, covered=${rig.app.recoveryPresentationCovered}, public=${rig.app.setupFlow.publicFrame}, additions=${rig.vault.walletAdditions}, frames=$frames',
          );
          expect(tester.element(find.byType(WelcomeScreen)), same(welcome));
          expect(
            find.byKey(const ValueKey('welcome-restore')).hitTestable(),
            findsNothing,
          );
          if (before != null) {
            expect(
              listEquals(await pixels(tester, key), before),
              isTrue,
              reason: 'native wait must retain identical public pixels',
            );
          }
          if (_capture.isNotEmpty && !early) {
            await captureDesignSurface(
              tester,
              boundaryKey: key,
              scenario: 'addition-${mode.name}-pending',
              viewport: (
                name: '${platform.name}-375-light',
                size: const Size(375, 812),
                textScale: 1.0,
                brightness: Brightness.light,
              ),
              primaryControls: const [],
              evidence: const {
                'scope': 'public host rendering; inert Welcome during held native transfer',
              },
            );
          }
          transfer.complete(WalletAdditionResult.locked);
          await running;
          expect(rig.app.stage, AppStage.checklist);
          expect(rig.app.walletEntryState, WalletEntryState.adding);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final failure in ['timeout', 'exception', 'background', 'retirement']) {
    testWidgets('$failure during public paint does not grant paint proof', (
      tester,
    ) async {
      final gate = Completer<void>();
      var waits = 0;
      final rig = RetirementRig(
        waitForHiddenFrame: () {
          waits++;
          if (failure == 'exception') throw StateError('paint failed');
          return gate.future;
        },
      );
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      rig.app.continueAdditionIntroduction();
      final running = rig.app.begin();
      await tester.pump();
      expect(waits, 1);
      expect(rig.vault.walletAdditions, failure == 'exception' ? 1 : 0);
      if (failure == 'background') {
        rig.app.onLifecycle(AppLifecycleState.paused);
      }
      if (failure == 'retirement') rig.walletSelections.retire(1);
      await tester.pump(const Duration(milliseconds: 101));
      await running;
      final interrupted = failure == 'background' || failure == 'retirement';
      expect(rig.vault.additionPublicFrames, interrupted ? isEmpty : [false]);
      // A late frame cannot upgrade or repeat a fallback transfer.
      gate.complete();
      await tester.pump();
      expect(rig.vault.walletAdditions, interrupted ? 0 : 1);
    });
  }

  test('a headless controller cannot invent a public paint proof', () async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.app.continueAdditionIntroduction();
    await rig.app.begin();
    expect(rig.vault.additionPublicFrames, [false]);
    await settle();
  });
}
