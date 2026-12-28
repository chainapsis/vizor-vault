import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'appVersion') {
            return {
              'version': 1,
              'name': '0.1.0',
              'build': '20261204',
              'supportedNetworkUpgrade': 'NU6.3, NU7',
            };
          }
          throw MissingPluginException();
        }),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final viewport in remainingScreenViewports.where(
      (item) => !item.name.startsWith('375'),
    )) {
      testWidgets(
        'offline update instructions and back for ${platform.name} ${viewport.name}',
        (tester) async {
          configureCaptureViewport(
            tester,
            viewport,
            safeArea: true,
            devicePixelRatio: 3,
          );
          final signer = VaultController(CustodyObservationNative());
          final controller = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            passphraseService: PassphraseFake(),
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            controller.dispose();
            signer.dispose();
          });
          await controller.refreshInventory();
          controller.selectSection(AppSection.settings);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness, platform: platform),
              debugShowCheckedModeBanner: false,
              home: RepaintBoundary(
                key: boundary,
                child: ProductShell(controller: controller),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final row = vaultControl(VaultSemanticIds.settingsOfflineUpdate);
          await tester.scrollUntilVisible(
            row,
            260,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(tester.element(row), alignment: .5);
          await tester.pumpAndSettle();
          expect(row.hitTestable(), findsOneWidget);
          await tester.tap(row);
          await tester.pumpAndSettle();

          final ios = platform == TargetPlatform.iOS;
          final copy = ScreenCopy.updateCopy(ios: ios);
          final screen = vaultControl(VaultSemanticIds.screenOfflineUpdate);
          final done = vaultControl(VaultSemanticIds.offlineUpdateDone);
          expect(screen.hitTestable(), findsOneWidget);
          expect(done.hitTestable(), findsOneWidget);
          expect(find.text(ScreenCopy.offlineUpdate), findsOneWidget);
          expect(find.text(copy.source), findsOneWidget);
          final expected = copy.steps;
          final others = [
            for (final other in [
              ScreenCopy.appStoreUpdate,
              ScreenCopy.googlePlayUpdate,
              ScreenCopy.apkUpdate,
            ])
              if (other != copy) ...other.steps,
          ];
          for (final step in expected) {
            expect(find.text(step.title), findsOneWidget);
            expect(find.text(step.detail), findsOneWidget);
          }
          for (final step in others) {
            if (!expected.any((item) => item.title == step.title)) {
              expect(find.text(step.title), findsNothing);
            }
          }
          final apk = copy == ScreenCopy.apkUpdate;
          expect(find.textContaining('APK'), apk ? findsWidgets : findsNothing);
          expect(
            find.textContaining('microSD'),
            apk ? findsOneWidget : findsNothing,
          );
          expect(find.textContaining('SHA-256'), findsNothing);
          final semantics = tester.ensureSemantics();
          try {
            for (final (index, step) in expected.indexed) {
              await Scrollable.ensureVisible(
                tester.element(find.text(step.title)),
              );
              await tester.pumpAndSettle();
              expect(
                find.bySemanticsLabel(RegExp('^Step ${index + 1}\\b')),
                findsOneWidget,
              );
            }
          } finally {
            semantics.dispose();
          }
          final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
          scroll.position.jumpTo(0);
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '${platform.name}-offline-update',
            viewport: viewport,
            primaryControls: [VaultSemanticIds.offlineUpdateDone],
            devicePixelRatio: 3,
          );
          await tester.ensureVisible(find.text(expected.last.detail));
          await tester.pumpAndSettle();
          expect(find.text(expected.last.detail).hitTestable(), findsOneWidget);
          expect(done.hitTestable(), findsOneWidget);
          if (viewport.name.contains('200')) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: '${platform.name}-offline-update-end',
              viewport: viewport,
              primaryControls: [VaultSemanticIds.offlineUpdateDone],
              devicePixelRatio: 3,
            );
          }
          if (viewport.name.endsWith('light')) {
            await tester.tap(done);
          } else if (ios && viewport.name.contains('200')) {
            await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          } else if (ios) {
            await tester.dragFrom(const Offset(3, 190), const Offset(185, 0));
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          expect(screen, findsNothing);
          expect(controller.stage, AppStage.shell);
          expect(controller.section, AppSection.settings);

          final split = viewport.name == '320-200-light';
          if (split) {
            tester.view
              ..physicalSize = const Size(864 * 3, 800 * 3)
              ..displayFeatures = const [
                ui.DisplayFeature(
                  bounds: Rect.fromLTWH(420, 0, 24, 800),
                  type: ui.DisplayFeatureType.hinge,
                  state: ui.DisplayFeatureState.postureHalfOpened,
                ),
              ];
            addTearDown(tester.view.resetDisplayFeatures);
            await tester.pumpAndSettle();
          }
          controller.openOfflineUpdate();
          await tester.pumpAndSettle();
          expect(screen.hitTestable(), findsOneWidget);
          if (split) {
            expect(find.byType(VaultTaskFrame), findsOneWidget);
            final last = find.text(expected.last.detail);
            for (final target in [
              find.text(ScreenCopy.offlineUpdate),
              last,
              done,
              vaultControl(VaultSemanticIds.actionBack),
            ]) {
              expect(tester.getRect(target).right, lessThanOrEqualTo(420));
            }
            expect(last.hitTestable(), findsNothing);
            await tester.ensureVisible(last);
            await tester.pumpAndSettle();
            expect(last.hitTestable(), findsOneWidget);
            expect(done.hitTestable(), findsOneWidget);
          }
          controller.onLifecycle(AppLifecycleState.paused);
          await tester.pumpAndSettle();
          // Approved grace behaviour keeps this public guide and Settings route open.
          expect(screen, findsOneWidget);
          expect(controller.stage, AppStage.offlineUpdate);
          controller.closeOfflineUpdate();
          expect(controller.stage, AppStage.offlineUpdate);
          controller.onLifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(screen, findsOneWidget);
          controller.closeOfflineUpdate();
          await tester.pumpAndSettle();
          expect(controller.stage, AppStage.shell);
          expect(controller.section, AppSection.settings);
        },
      );
    }
  }
}
