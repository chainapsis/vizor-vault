import 'dart:async';
import 'dart:ui' show Tristate;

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
  for (final isKeyboard in [true, false]) {
    final name = isKeyboard ? 'vaultKeyboard' : 'pinShuffle';
    testWidgets('$name separates read-only recovery from explicit changes', (
      tester,
    ) async {
      configureCaptureViewport(tester, captureViewports[1], safeArea: true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      var stored = false;
      var failRead = false;
      var commit = false;
      Completer<void>? pending;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'bootstrapPublicState') {
          return {
            'version': 1,
            'theme': 'system',
            'pinShuffle': stored,
            'setupComplete': false,
            'vaultKeyboard': stored,
          };
        }
        calls.add(call.method);
        if (call.method == '${name}Write') {
          if (commit) stored = call.arguments['enabled'] as bool;
          throw PlatformException(code: 'app_appearance_unavailable');
        }
        if (call.method == '${name}Read') {
          await pending?.future;
          if (failRead) {
            throw PlatformException(code: 'app_appearance_unavailable');
          }
        }
        return {'version': 1, 'enabled': stored};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      rig.vault.unlockSettings = VaultUnlockSettings(
        usesPassword: isKeyboard,
        biometricAvailable: true,
        biometricEnabled: false,
        biometricName: 'Biometrics',
      );
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      if (!isKeyboard) {
        final main = vaultControl(VaultSemanticIds.settingsUnlockMethod);
        await tester.ensureVisible(main);
        await tester.pumpAndSettle();
        await tester.tap(main);
        await tester.pumpAndSettle();
      }
      final control = vaultControl(
        isKeyboard
            ? VaultSemanticIds.settingsVaultKeyboard
            : VaultSemanticIds.settingsPinShuffle,
      );
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      final link = find.bySemanticsLabel('Check again');
      final description = isKeyboard
          ? 'Passwords, passphrases, and recovery phrases'
          : 'Shuffle digits for each PIN entry in all vaults.';
      final unknown = isKeyboard
          ? 'Couldn’t confirm. Using Vault for now.'
          : 'Couldn’t confirm. Shuffling for now.';
      final option = isKeyboard ? 'the Vault keyboard' : 'PIN shuffle';
      void check(bool value, String status) {
        final node = tester.getSemantics(control).getSemanticsData();
        expect(
          node.flagsCollection.isToggled,
          value ? Tristate.isTrue : Tristate.isFalse,
        );
        expect(find.bySemanticsLabel(status), findsOneWidget);
        expect(
          tester
              .getSemantics(find.text(status))
              .getSemanticsData()
              .flagsCollection
              .isLiveRegion,
          isTrue,
        );
        expect(link, status == unknown ? findsOneWidget : findsNothing);
      }

      calls.clear();
      if (!isKeyboard) {
        await tester.tap(find.text('Shuffle PIN keypad'));
        await tester.tap(find.text(description));
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
      }
      await tester.tap(control);
      await tester.pumpAndSettle();
      check(false, 'Couldn’t turn on $option.');
      expect(calls, ['${name}Write', '${name}Read']);
      failRead = true;
      calls.clear();
      if (isKeyboard) {
        await tester.tap(control);
      } else {
        await tester.drag(control, const Offset(42, 0));
      }
      await tester.pumpAndSettle();
      check(true, unknown);
      expect(calls, ['${name}Write', '${name}Read']);
      expect(tester.getSize(link).height, greaterThanOrEqualTo(48));
      calls.clear();
      pending = Completer();
      await tester.ensureVisible(link);
      await tester.pumpAndSettle();
      await tester.tap(link);
      await tester.pump();
      check(true, 'Checking setting…');
      expect(
        tester
            .getSemantics(control)
            .getSemanticsData()
            .flagsCollection
            .isEnabled,
        Tristate.isFalse,
      );
      await tester.tapAt(tester.getCenter(control));
      pending.complete();
      await tester.pumpAndSettle();
      check(true, unknown);
      expect(calls, ['${name}Read']);
      failRead = false;
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(calls, ['${name}Read', '${name}Read']);
      expect(stored, isFalse);
      expect(find.text(description), findsOneWidget);
      expect(link, findsNothing);
      expect(
        tester
            .getSemantics(control)
            .getSemanticsData()
            .flagsCollection
            .isToggled,
        Tristate.isFalse,
      );
      calls.clear();
      commit = true;
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      await tester.tap(control);
      await tester.pumpAndSettle();
      expect(stored, isTrue);
      expect(find.text(description), findsOneWidget);
      expect(calls, ['${name}Write', '${name}Read']);
      commit = false;
      await tester.tap(control);
      await tester.pumpAndSettle();
      check(true, 'Couldn’t turn off $option.');
      expect(stored, isTrue);
    });
  }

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
        'Settings Security and Unlock method preserve both preferences for $current ${viewport.name}',
        (tester) async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          configureCaptureViewport(tester, viewport, safeArea: true);
          const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
          final saved = {'pinShuffle': false, 'vaultKeyboard': false};
          var failRead = !password;
          final writes = <String>[];
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'bootstrapPublicState') {
              return {
                'version': 1,
                'theme': 'system',
                if (!failRead) 'pinShuffle': saved['pinShuffle'],
                'setupComplete': true,
                'vaultKeyboard': saved['vaultKeyboard'],
              };
            }
            if (call.method == 'pinShuffleSetupRead') {
              return {'version': 1, 'enabled': true};
            }
            if (failRead && call.method == 'pinShuffleRead') {
              throw PlatformException(code: 'app_appearance_unavailable');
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
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: ProductShell(controller: rig.app),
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

          const main = VaultSemanticIds.settingsUnlockMethod;
          const pin = VaultSemanticIds.settingsPinShuffle;
          const keyboard = VaultSemanticIds.settingsVaultKeyboard;
          const action = VaultSemanticIds.settingsChangePasscode;

          // Vault keyboard is directly in Settings -> Security; PIN shuffle is not.
          await show(main, alignment: .18);
          expect(vaultControl(pin), findsNothing);
          expect(vaultControl(keyboard), findsOneWidget);
          expect(
            tester.getSemantics(vaultControl(main)).label,
            'Unlock method, $current',
          );
          expect(
            tester
                .getSemantics(vaultControl(keyboard))
                .getSemanticsData()
                .flagsCollection
                .isToggled,
            Tristate.isFalse,
          );
          await tap(keyboard);
          expect(
            tester
                .getSemantics(vaultControl(keyboard))
                .getSemanticsData()
                .flagsCollection
                .isToggled,
            Tristate.isTrue,
          );

          // Unlock method focuses cleanly on Password/PIN + PIN shuffle only.
          await tap(main);
          expect(vaultControl(keyboard), findsNothing);
          expect(vaultControl(pin), findsOneWidget);
          expect(
            find.text(password ? 'Change password' : 'Change PIN'),
            findsOneWidget,
          );
          if (!password) {
            expect(rig.app.pinShuffle.confirmed, isNull);
            await show(pin);
            expect(
              tester
                  .getSemantics(vaultControl(pin))
                  .getSemanticsData()
                  .flagsCollection
                  .isToggled,
              Tristate.isTrue,
            );
            await tap(pin);
            expect(saved['pinShuffle'], isFalse);
            expect(rig.app.pinShuffle.confirmed, isFalse);
            failRead = false;
          }
          expect(
            tester
                .getSemantics(vaultControl(pin))
                .getSemanticsData()
                .flagsCollection
                .isToggled,
            Tristate.isFalse,
          );
          await tap(pin);
          expect(
            tester
                .getSemantics(vaultControl(pin))
                .getSemanticsData()
                .flagsCollection
                .isToggled,
            Tristate.isTrue,
          );
          expect(changes, 0);
          await tap(action);
          expect(changes, 1);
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
