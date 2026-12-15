import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/settings_toggle.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

Future<Uint8List> _pixels(WidgetTester tester, GlobalKey boundary) async =>
    (await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      try {
        return (await image.toByteData())!.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    }))!;

SemanticsProperties _properties(WidgetTester tester, Finder finder) =>
    tester.widget<Semantics>(finder).properties;

Future<GlobalKey> _mount(
  WidgetTester tester,
  RetirementRig rig,
  TargetPlatform platform, {
  Brightness brightness = Brightness.light,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.physicalSize = const Size(400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await rig.app.refreshInventory();
  rig.app.selectSection(AppSection.settings);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(brightness, platform: platform),
        home: ProductShell(controller: rig.app),
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await rig.dispose();
  });
  return boundary;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const native = MethodChannel('com.keplr.vizor.vault/native');
  setUpAll(loadCaptureFonts);

  void checkingCover(WidgetTester tester) {
    final cover = find.byType(WalletEntryPublicScreen);
    expect(cover, findsOneWidget);
    final mark = find.descendant(of: cover, matching: find.byType(Image));
    expect(tester.getSize(mark), const Size(88, 88));
    expect(tester.getRect(mark).center, tester.getRect(cover).center);
    expect(
      find.descendant(of: cover, matching: find.byType(Text)),
      findsNothing,
    );
    expect(vaultControl(VaultSemanticIds.settingsBiometrics), findsNothing);
    expect(vaultControl(VaultSemanticIds.actionBack), findsNothing);
  }

  for (final viaSigning in [false, true]) {
    testWidgets(
      'folded unlock method blocks input and returns to ${viaSigning ? 'signing' : 'settings'}',
      (tester) async {
        final rig = RetirementRig();
        final pending = Completer<void>();
        var requests = 0;
        rig.vault.onConfigureBiometrics = () {
          requests++;
          return pending.future;
        };
        await _mount(tester, rig, TargetPlatform.android);
        Future<void> open(Finder row) async {
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          await tester.tap(row);
          await tester.pumpAndSettle();
        }

        final origin = vaultControl(
          viaSigning
              ? VaultSemanticIds.settingsSigningUnlockMethod
              : VaultSemanticIds.settingsUnlockMethod,
        );
        if (viaSigning) {
          await open(vaultControl(VaultSemanticIds.settingsSigning));
        }
        await open(origin);

        const hinge = Rect.fromLTWH(420, 0, 24, 240);
        tester.view
          ..physicalSize = const Size(864, 240)
          ..displayFeatures = const [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        await tester.pumpAndSettle();
        final title = find.text('Unlock method');
        final back = vaultControl(VaultSemanticIds.actionBack);
        final change = vaultControl(VaultSemanticIds.settingsChangePasscode);
        final toggle = vaultControl(VaultSemanticIds.settingsBiometrics);
        for (final target in [title, back, change, toggle]) {
          expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
        }
        expect(
          find.ancestor(of: title, matching: find.byType(VaultTaskFrame)),
          findsOneWidget,
        );
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        expect(
          Scrollable.of(tester.element(toggle)).position.pixels,
          greaterThan(0),
        );
        expect(toggle.hitTestable(), findsOneWidget);
        await tester.tap(toggle);
        await tester.pump();
        for (final target in [back, change, toggle]) {
          expect(_properties(tester, target).enabled, isFalse);
        }
        await tester.tapAt(tester.getCenter(toggle));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(requests, 1);
        expect(toggle, findsOneWidget);

        pending.complete();
        await tester.pumpAndSettle();
        expect(_properties(tester, toggle).enabled, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(toggle, findsNothing);
        expect(origin, findsOneWidget);
        expect(rig.vault.signingSettingsChanges, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '${platform.name} unlock settings keeps centered cover through readback ${brightness.name}',
        (tester) async {
          final rig = RetirementRig();
          final osReply = Completer<void>();
          final readback = Completer<VaultUnlockSettings>();
          var hold = false;
          rig.vault.onConfigureBiometrics = () => osReply.future;
          rig.vault.onReadUnlockSettings = () =>
              hold ? readback.future : Future.value(rig.vault.unlockSettings);
          final boundary = await _mount(
            tester,
            rig,
            platform,
            brightness: brightness,
          );
          final row = vaultControl(VaultSemanticIds.settingsUnlockMethod);
          await tester.ensureVisible(row);
          await tester.tap(row);
          await tester.pumpAndSettle();
          final view = (
            name: '${platform.name}-400-${brightness.name}',
            size: const Size(400, 1000),
            textScale: 1.0,
            brightness: brightness,
          );
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'unlock-settings-origin',
            viewport: view,
            primaryControls: const [],
            evidence: const {
              'scope': 'Public fixture only; no OS biometric prompt evidence',
            },
          );
          hold = true;
          await tester.tap(vaultControl(VaultSemanticIds.settingsBiometrics));
          await tester.pump();
          rig.app.onLifecycle(AppLifecycleState.inactive);
          await tester.pump();
          rig.app.onLifecycle(AppLifecycleState.resumed);
          osReply.complete();
          await tester.pumpAndSettle();
          checkingCover(tester);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'unlock-settings-readback-cover',
            viewport: view,
            primaryControls: const [],
            evidence: const {
              'scope': 'Public fixture held readback after synthetic inactivity; no OS prompt evidence',
            },
          );
          readback.complete(rig.vault.unlockSettings);
          await tester.pumpAndSettle();
          expect(find.byType(WalletEntryPublicScreen), findsNothing);
          expect(
            _properties(
              tester,
              vaultControl(VaultSemanticIds.settingsBiometrics),
            ).enabled,
            isTrue,
          );
        },
      );
    }
    for (final resumeBeforeResult in [false, true]) {
      for (final readFails in [false, true]) {
        testWidgets(
          '${platform.name} biometric resume before result=$resumeBeforeResult read fails=$readFails',
          (tester) async {
            final rig = RetirementRig();
            final osReply = Completer<void>();
            final readback = Completer<VaultUnlockSettings>();
            var holdRead = false;
            rig.vault.onConfigureBiometrics = () => osReply.future;
            rig.vault.onReadUnlockSettings = () => holdRead
                ? readback.future
                : Future.value(rig.vault.unlockSettings);
            await _mount(tester, rig, platform);
            final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
            await tester.ensureVisible(unlock);
            await tester.tap(unlock);
            await tester.pumpAndSettle();
            final toggle = vaultControl(VaultSemanticIds.settingsBiometrics);
            final back = vaultControl(VaultSemanticIds.actionBack);
            holdRead = true;
            await tester.tap(toggle);
            await tester.pump();
            final readsBefore = rig.vault.unlockSettingsReads;
            rig.app.onLifecycle(AppLifecycleState.inactive);
            await tester.pump();
            if (resumeBeforeResult) {
              rig.app.onLifecycle(AppLifecycleState.resumed);
              await tester.pump();
            }
            osReply.complete();
            await tester.pump(const Duration(milliseconds: 16));
            if (!resumeBeforeResult) {
              expect(rig.vault.unlockSettingsReads, readsBefore);
              expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
              checkingCover(tester);
              rig.app.onLifecycle(AppLifecycleState.resumed);
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(rig.vault.unlockSettingsReads, greaterThan(readsBefore));
            checkingCover(tester);
            if (readFails) {
              readback.completeError(const NativeFailure('vault_unavailable'));
            } else {
              readback.complete(
                const VaultUnlockSettings(
                  usesPassword: false,
                  biometricName: 'Biometrics',
                  biometricEnabled: true,
                  biometricAvailable: true,
                ),
              );
            }
            await tester.pumpAndSettle();
            if (readFails) {
              expect(find.text('Couldn’t load. Tap to retry.'), findsOneWidget);
              expect(_properties(tester, toggle).onTap, isNotNull);
            } else {
              expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
              expect(_properties(tester, toggle).toggled, isTrue);
              expect(_properties(tester, toggle).enabled, isTrue);
            }
            expect(_properties(tester, back).enabled, isTrue);
            final settledReads = rig.vault.unlockSettingsReads;
            await tester.pump(const Duration(seconds: 1));
            expect(rig.vault.unlockSettingsReads, settledReads);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets(
      '${platform.name} biometric resume retries an interrupted readback',
      (tester) async {
        final rig = RetirementRig();
        final firstRead = Completer<VaultUnlockSettings>();
        final resumedRead = Completer<VaultUnlockSettings>();
        var holdRead = false, afterResume = false;
        rig.vault.onReadUnlockSettings = () => !holdRead
            ? Future.value(rig.vault.unlockSettings)
            : afterResume
            ? resumedRead.future
            : firstRead.future;
        await _mount(tester, rig, platform);
        final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
        await tester.ensureVisible(unlock);
        await tester.tap(unlock);
        await tester.pumpAndSettle();
        final toggle = vaultControl(VaultSemanticIds.settingsBiometrics);
        holdRead = true;
        await tester.tap(toggle);
        await tester.pump(const Duration(milliseconds: 16));
        final firstReads = rig.vault.unlockSettingsReads;
        rig.app.onLifecycle(AppLifecycleState.inactive);
        firstRead.complete(rig.vault.unlockSettings);
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
        checkingCover(tester);
        afterResume = true;
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 16));
        expect(rig.vault.unlockSettingsReads, greaterThan(firstReads));
        checkingCover(tester);
        resumedRead.complete(rig.vault.unlockSettings);
        await tester.pumpAndSettle();
        expect(_properties(tester, toggle).enabled, isTrue);
        expect(_properties(tester, toggle).toggled, isFalse);
        expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    for (final replaceWallet in [false, true]) {
      testWidgets(
        '${platform.name} biometric resume wait retires on ${replaceWallet ? 'wallet replacement' : 'page disposal'}',
        (tester) async {
          final rig = RetirementRig();
          final osReply = Completer<void>();
          rig.vault.onConfigureBiometrics = () => osReply.future;
          await _mount(tester, rig, platform);
          final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
          await tester.ensureVisible(unlock);
          await tester.tap(unlock);
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.settingsBiometrics));
          await tester.pump();
          rig.app.onLifecycle(AppLifecycleState.inactive);
          osReply.complete();
          await tester.pump(const Duration(milliseconds: 16));
          final reads = rig.vault.unlockSettingsReads;
          final epoch = rig.app.walletPresentationEpoch;
          if (replaceWallet) {
            rig.walletSelections.retire(99);
            await tester.pumpAndSettle();
            expect(rig.app.walletPresentationEpoch, isNot(epoch));
          } else {
            await tester.pumpWidget(const SizedBox.shrink());
          }
          rig.app.onLifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(rig.vault.unlockSettingsReads, reads);
          expect(tester.takeException(), isNull);
        },
      );
    }

    for (final enabledAfterRead in [false, true]) {
      testWidgets(
        '${platform.name} stale initial read cannot replace pending biometric toggle $enabledAfterRead',
        (tester) async {
          final rig = RetirementRig();
          final osReply = Completer<void>();
          var mutations = 0;
          rig.vault.onConfigureBiometrics = () async {
            mutations++;
            await osReply.future;
          };
          final boundary = await _mount(tester, rig, platform);
          final initial = Completer<VaultUnlockSettings>();
          final fresh = Completer<VaultUnlockSettings>();
          var reads = 0;
          rig.vault.onReadUnlockSettings = () =>
              ++reads == 1 ? initial.future : fresh.future;
          final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
          await tester.ensureVisible(unlock);
          await tester.pumpAndSettle();
          await tester.tap(unlock);
          await tester.pumpAndSettle();
          expect(reads, 1);
          final toggle = vaultControl(VaultSemanticIds.settingsBiometrics);
          final back = vaultControl(VaultSemanticIds.actionBack);
          final geometry = tester.getRect(toggle);
          final idle = await _pixels(tester, boundary);
          await tester.tap(toggle);
          await tester.pump(const Duration(milliseconds: 16));
          expect(mutations, 1);
          expect(rig.app.busy, isTrue);
          initial.complete(rig.vault.unlockSettings);
          await tester.pump(const Duration(milliseconds: 16));
          expect(rig.app.busy, isTrue);
          expect(_properties(tester, toggle).toggled, isFalse);
          expect(_properties(tester, toggle).enabled, isFalse);
          expect(tester.getRect(toggle), geometry);
          expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
          expect(await _pixels(tester, boundary), orderedEquals(idle));
          expect(
            reads,
            1,
            reason: 'Do not re-read while the OS action owns admission',
          );
          await tester.tap(toggle, warnIfMissed: false);
          await tester.tap(back);
          osReply.complete();
          await tester.pump(const Duration(milliseconds: 16));
          expect(rig.app.busy, isFalse);
          // The covered Settings page also refreshes this public metadata
          // after the controller releases its native operation.
          expect(reads, greaterThan(1));
          expect(_properties(tester, toggle).toggled, isFalse);
          expect(_properties(tester, toggle).enabled, isFalse);
          expect(_properties(tester, back).enabled, isFalse);
          expect(mutations, 1);
          fresh.complete(
            VaultUnlockSettings(
              usesPassword: false,
              biometricName: 'Biometrics',
              biometricEnabled: enabledAfterRead,
              biometricAvailable: true,
            ),
          );
          await tester.pumpAndSettle();
          expect(_properties(tester, toggle).enabled, isTrue);
          expect(_properties(tester, toggle).toggled, enabledAfterRead);
          expect(_properties(tester, back).enabled, isTrue);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        '${platform.name} biometric fence spans OS result and native readback $enabledAfterRead',
        (tester) async {
          final rig = RetirementRig();
          final osReply = Completer<void>();
          final readback = Completer<VaultUnlockSettings>();
          var holdRead = false, mutations = 0;
          rig.vault.onConfigureBiometrics = () async {
            mutations++;
            await osReply.future;
          };
          rig.vault.onReadUnlockSettings = () => holdRead
              ? readback.future
              : Future.value(rig.vault.unlockSettings);
          final boundary = await _mount(tester, rig, platform);
          final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
          await tester.ensureVisible(unlock);
          await tester.pumpAndSettle();
          await tester.tap(unlock);
          await tester.pumpAndSettle();
          final toggle = vaultControl(VaultSemanticIds.settingsBiometrics);
          final control = find.descendant(
            of: toggle,
            matching: find.byType(VaultSettingsToggle),
          );
          final back = vaultControl(VaultSemanticIds.actionBack);
          final geometry = tester.getRect(toggle);
          final backGeometry = tester.getRect(back);
          final idle = await _pixels(tester, boundary);
          holdRead = true;
          await tester.tap(toggle);
          await tester.pump();
          final readsBefore = rig.vault.unlockSettingsReads;
          for (var elapsed = 16; elapsed <= 288; elapsed += 16) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(_properties(tester, toggle).enabled, isFalse);
            expect(_properties(tester, toggle).toggled, isFalse);
            expect(_properties(tester, toggle).onTap, isNull);
            expect(_properties(tester, back).enabled, isFalse);
            expect(tester.getRect(toggle), geometry);
            expect(tester.getRect(back), backGeometry);
            expect(find.byType(CircularProgressIndicator), findsNothing);
            if (elapsed == 16 || elapsed == 288) {
              expect(await _pixels(tester, boundary), orderedEquals(idle));
            }
          }
          await tester.tap(toggle, warnIfMissed: false);
          await tester.tap(control, warnIfMissed: false);
          await tester.tap(back);
          await tester.binding.handlePopRoute();
          await tester.pump(const Duration(milliseconds: 16));
          expect(mutations, 1);
          expect(find.text('Unlock method'), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);

          osReply.complete();
          await tester.pump(const Duration(milliseconds: 16));
          expect(rig.app.busy, isFalse);
          expect(rig.vault.unlockSettingsReads, greaterThan(readsBefore));
          expect(_properties(tester, toggle).enabled, isFalse);
          expect(_properties(tester, toggle).toggled, isFalse);
          expect(_properties(tester, back).enabled, isFalse);
          await tester.tap(toggle, warnIfMissed: false);
          await tester.tap(control, warnIfMissed: false);
          await tester.tap(back);
          await tester.binding.handlePopRoute();
          await tester.pump(const Duration(milliseconds: 16));
          expect(mutations, 1);
          expect(find.text('Unlock method'), findsOneWidget);

          readback.complete(
            VaultUnlockSettings(
              usesPassword: false,
              biometricName: 'Biometrics',
              biometricEnabled: enabledAfterRead,
              biometricAvailable: true,
            ),
          );
          await tester.pumpAndSettle();
          expect(_properties(tester, toggle).enabled, isTrue);
          expect(_properties(tester, toggle).toggled, enabledAfterRead);
          expect(_properties(tester, back).enabled, isTrue);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(tester.getRect(toggle), geometry);
          await tester.tap(back);
          await tester.pumpAndSettle();
          expect(find.text('Settings'), findsOneWidget);
          expect(mutations, 1);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        '${platform.name} experimental toggle keeps paint until native response $enabledAfterRead',
        (tester) async {
          final rig = RetirementRig();
          final reply = Completer<Map<String, Object>>();
          var mutations = 0;
          messenger.setMockMethodCallHandler(native, (call) async {
            switch (call.method) {
              case 'walletSelectionSession':
                return {'version': 1, 'session': '0100000000000000'};
              case 'oneTimeAddressVerificationRead':
                return {'version': 1, 'enabled': false};
              case 'oneTimeAddressVerificationSet':
                mutations++;
                return reply.future;
              default:
                throw MissingPluginException(call.method);
            }
          });
          addTearDown(() => messenger.setMockMethodCallHandler(native, null));
          final boundary = await _mount(tester, rig, platform);
          final toggle = vaultControl(
            VaultSemanticIds.settingsOneTimeAddressVerification,
          );
          await tester.ensureVisible(toggle);
          await tester.pumpAndSettle();
          final geometry = tester.getRect(toggle);
          final idle = await _pixels(tester, boundary);
          final back = vaultControl(VaultSemanticIds.actionBack);
          await tester.tap(toggle);
          await tester.pump();
          for (var elapsed = 16; elapsed <= 384; elapsed += 16) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(_properties(tester, toggle).enabled, isFalse);
            expect(_properties(tester, toggle).toggled, isFalse);
            expect(_properties(tester, back).enabled, isFalse);
            expect(tester.getRect(toggle), geometry);
            if (elapsed == 16 || elapsed == 288) {
              expect(await _pixels(tester, boundary), orderedEquals(idle));
            }
            expect(find.byType(CircularProgressIndicator), findsNothing);
          }
          await tester.tap(toggle, warnIfMissed: false);
          await tester.tap(back);
          expect(mutations, 1);
          expect(rig.app.section, AppSection.settings);
          reply.complete({'version': 1, 'enabled': enabledAfterRead});
          await tester.pumpAndSettle();
          expect(_properties(tester, toggle).enabled, isTrue);
          expect(_properties(tester, toggle).toggled, enabledAfterRead);
          expect(_properties(tester, back).enabled, isTrue);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(tester.getRect(toggle), geometry);
          expect(mutations, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
