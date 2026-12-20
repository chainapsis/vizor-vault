import 'dart:async';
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
  for (final password in [true, false]) {
    final name = password ? 'passwordKeyboard' : 'pinShuffle';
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
            'passwordKeyboard': stored,
          };
        }
        calls.add(call.method);
        if (call.method == '${name}Write') {
          if (commit) stored = call.arguments['enabled'] as bool;
          throw PlatformException(code: 'lost_reply');
        }
        if (call.method == '${name}Read') {
          await pending?.future;
          if (failRead) throw PlatformException(code: 'read_failed');
        }
        return {'version': 1, 'enabled': stored};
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
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      final main = vaultControl(VaultSemanticIds.settingsUnlockMethod);
      await tester.ensureVisible(main);
      await tester.pumpAndSettle();
      await tester.tap(main);
      await tester.pumpAndSettle();
      final control = vaultControl(
        password
            ? VaultSemanticIds.settingsPasswordKeyboard
            : VaultSemanticIds.settingsPinShuffle,
      );
      final link = find.bySemanticsLabel('Check again');
      final description = password
          ? 'Replace the system keyboard for all vaults.'
          : 'Shuffle digits for each PIN entry in all vaults.';
      final unknown = password
          ? 'Couldn’t confirm. Using Vault for now.'
          : 'Couldn’t confirm. Shuffling for now.';
      final option = password ? 'the Vault keyboard' : 'PIN shuffle';
      void check(bool value, String status) {
        final node = tester.getSemantics(control).getSemanticsData();
        expect(
          node.flagsCollection.isToggled,
          value ? Tristate.isTrue : Tristate.isFalse,
        );
        expect(node.hint, isEmpty);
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
      await tester.tap(
        find.text(
          password ? 'Vault keyboard for passwords' : 'Shuffle PIN keypad',
        ),
      );
      await tester.tap(find.text(description));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(control);
      await tester.pumpAndSettle();
      check(false, 'Couldn’t turn on $option.');
      expect(calls, ['${name}Write', '${name}Read']);
      failRead = true;
      calls.clear();
      await tester.drag(control, const Offset(42, 0));
      await tester.pumpAndSettle();
      check(true, unknown);
      expect(calls, ['${name}Write', '${name}Read']);
      expect(tester.getSize(link).height, greaterThanOrEqualTo(48));
      calls.clear();
      pending = Completer();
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
            if (call.method == 'bootstrapPublicState') {
              return {
                'version': 1,
                'theme': 'system',
                if (!failRead) 'pinShuffle': saved['pinShuffle'],
                'setupComplete': true,
                'passwordKeyboard': saved['passwordKeyboard'],
              };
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
