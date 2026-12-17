import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const baseline = bool.fromEnvironment('VAULT_CAPTURE_BASELINE');
  const capturing = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY') != '';
  for (final viewport in [
    ...captureViewports,
    (
      name: 'wide-dark',
      size: const Size(680, 720),
      textScale: 1.0,
      brightness: Brightness.dark,
    ),
  ]) {
    for (final password in [false, true]) {
      final current = password ? 'Password' : 'PIN';
      testWidgets(
        'Unlock options preserve both preferences for $current ${viewport.name}',
        (tester) async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          configureCaptureViewport(tester, viewport, safeArea: true);
          const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
          final saved = {'pinShuffle': false, 'passwordKeyboard': false};
          var failRead = !password;
          final writes = <String>[];
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'appAppearanceRead') {
              return {'version': 1, 'theme': 'system'};
            }
            if (call.method == 'pinShuffleSetupRead') {
              return {'version': 1, 'enabled': true};
            }
            if (failRead && call.method == 'pinShuffleRead') {
              throw PlatformException(code: 'read_failed');
            }
            final key = saved.keys.singleWhere(call.method.startsWith);
            if (call.method.endsWith('Write')) {
              writes.add(key);
              saved[key] = call.arguments['enabled'] as bool;
            }
            return {'version': 1, 'enabled': saved[key]};
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          final rig = RetirementRig();
          addTearDown(rig.dispose);
          rig.vault.unlockSettings = VaultUnlockSettings(
            usesPassword: password,
            biometricAvailable: true,
            biometricEnabled: false,
            biometricName: 'Biometrics',
          );
          var changes = 0;
          rig.vault.onChangePasscode = (_) async {
            changes++;
            return PasscodeChangeOutcome.cancelled;
          };
          await rig.app.refreshInventory();
          rig.app.selectSection(AppSection.settings);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: ProductShell(controller: rig.app),
              ),
            ),
          );
          await tester.pumpAndSettle();
          Future<void> show(String id, {double alignment = .45}) async {
            await Scrollable.ensureVisible(
              tester.element(vaultControl(id)),
              alignment: alignment,
            );
            await tester.pumpAndSettle();
          }

          Future<void> tap(String id) async {
            await show(id);
            await tester.tap(vaultControl(id));
            await tester.pumpAndSettle();
          }

          Future<void> capture(String name, String id) async {
            if (!capturing) return;
            boundary.currentContext!.findRenderObject()!.markNeedsPaint();
            await tester.pump();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: '$name-${current.toLowerCase()}',
              viewport: viewport,
              primaryControls: [id],
              evidence: const {'fixture': 'synthetic settings'},
            );
          }

          const main = VaultSemanticIds.settingsUnlockMethod;
          const pin = VaultSemanticIds.settingsPinShuffle;
          const keyboard = VaultSemanticIds.settingsPasswordKeyboard;
          const action = VaultSemanticIds.settingsChangePasscode;
          await show(main, alignment: .18);
          await capture('security', main);
          if (!baseline) {
            expect(vaultControl(pin), findsNothing);
            expect(vaultControl(keyboard), findsNothing);
            expect(
              tester.getSemantics(vaultControl(main)).label,
              'Unlock method, $current',
            );
          }
          await tap(main);
          await capture('detail', action);
          if (baseline) return;
          final first = password ? keyboard : pin;
          final other = password ? pin : keyboard;
          String option(String id) => id == pin
              ? VaultSemanticIds.settingsInputPin
              : VaultSemanticIds.settingsInputPassword;
          void check(String id, bool enabled) {
            final choice = tester
                .getSemantics(vaultControl(option(id)))
                .getSemanticsData();
            expect(choice.flagsCollection.isChecked, CheckedState.isTrue);
            expect(choice.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
            expect(vaultControl(id == pin ? keyboard : pin), findsNothing);
            expect(
              tester
                  .getSemantics(vaultControl(id))
                  .getSemanticsData()
                  .flagsCollection
                  .isToggled,
              enabled ? Tristate.isTrue : Tristate.isFalse,
            );
            expect(
              find.text(password ? 'Change password' : 'Change PIN'),
              findsOneWidget,
            );
          }

          if (!password) {
            expect(rig.app.pinShuffle.confirmed, isNull);
            await show(pin);
            check(pin, true);
            await capture('unknown', pin);
            await tap(pin);
            expect(saved['pinShuffle'], isFalse);
            expect(rig.app.pinShuffle.confirmed, isFalse);
            expect(writes, ['pinShuffle']);
            failRead = false;
          }
          check(first, false);
          await tap(first);
          check(first, true);
          if (!password) {
            failRead = true;
            expect(await rig.app.pinShuffle.load(), isFalse);
            await tester.pumpAndSettle();
            await show(pin);
            check(pin, true);
            await capture('refresh', pin);
          }
          await tap(option(other));
          check(other, false);
          await tap(other);
          check(other, true);
          await show(other, alignment: .7);
          await capture('alternate', other);
          await tap(option(first));
          check(first, true);
          await tap(option(other));
          await tester.tap(vaultControl(VaultSemanticIds.actionBack).last);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(vaultControl(main)).label,
            'Unlock method, $current',
          );
          await tap(main);
          check(first, true);
          await tap(option(other));
          check(other, true);
          expect(changes, 0);
          await tap(action);
          expect(changes, 1);
          expect(
            find.text(password ? 'Change password' : 'Change PIN'),
            findsOneWidget,
          );
          expect(saved.values, everyElement(isTrue));
          expect(
            writes,
            unorderedEquals([...saved.keys, if (!password) 'pinShuffle']),
          );
        },
      );
    }
  }
}
