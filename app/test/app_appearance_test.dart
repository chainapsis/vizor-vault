import 'support/credential_terminal_fixture.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';
import 'support/connection_state_fake.dart';

void main() {
  for (final failure in [
    'missing plugin',
    'platform exception',
    'malformed reply',
    'no reply',
  ]) {
    testWidgets('startup releases its frame in System after $failure', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.detached,
        ),
      );
      final pending = Completer<Object?>();
      const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async {
        switch (failure) {
          case 'missing plugin':
            throw MissingPluginException();
          case 'platform exception':
            throw PlatformException(code: 'app_appearance_unavailable');
          case 'malformed reply':
            return {'version': 1, 'theme': 'unknown'};
          default:
            return pending.future;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      final signer = VaultController(CustodyObservationNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          credentialClient: appCredentialClient(),
          controller: signer,
          connectionStateService: ConnectionFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      );
      await tester.pump();
      if (failure == 'no reply') {
        await tester.pump(const Duration(milliseconds: 1499));
        expect(tester.binding.sendFramesToEngine, isFalse);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        expect(tester.binding.sendFramesToEngine, isTrue);
        expect(
          Theme.of(tester.element(find.byType(ProductShell))).brightness,
          Brightness.dark,
        );
      }
      await tester.pumpAndSettle();
      final released = tester.binding.sendFramesToEngine;
      // Settle the synthetic transport without letting a late value take effect.
      if (!pending.isCompleted) {
        pending.complete({'version': 1, 'theme': 'light'});
      }
      await tester.pumpAndSettle();
      final rendered = Theme.of(tester.element(find.byType(ProductShell)))
          .brightness;
      await tester.pumpWidget(const SizedBox.shrink());
      expect(released, isTrue);
      expect(rendered, Brightness.dark);
    });
  }

  testWidgets('the first owned frame waits for the persisted theme reply', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final reply = Completer<Object?>();
    const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) => reply.future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final signer = VaultController(CustodyObservationNative());
    addTearDown(signer.dispose);
    await tester.pumpWidget(
      VaultApp(
        credentialClient: appCredentialClient(),
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      ),
    );
    await tester.pump();
    expect(tester.binding.sendFramesToEngine, isFalse);
    reply.complete({'version': 1, 'theme': 'dark'});
    await tester.pump();
    // A channel reply can arrive after this frame's build. Paint the newly
    // admitted app without advancing the theme animation clock.
    if (find.byType(ProductShell).evaluate().isEmpty) {
      await tester.pump();
    }
    expect(tester.binding.sendFramesToEngine, isTrue);
    expect(
      Theme.of(tester.element(find.byType(ProductShell))).brightness,
      Brightness.dark,
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      Theme.of(tester.element(find.byType(ProductShell))).brightness,
      Brightness.dark,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await tester.pump(const Duration(seconds: 2));
  });

  for (final selection in ['system', 'light', 'dark']) {
    testWidgets(
      'app loads $selection before following or overriding OS appearance',
      (tester) async {
        const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final appearanceCalls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'bootstrapPublicState') {
            appearanceCalls.add(call.method);
            return {
              'version': 1,
              'theme': selection,
              'pinShuffle': false,
              'setupComplete': false,
              'vaultKeyboard': false,
            };
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        final signer = VaultController(CustodyObservationNative());
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          VaultApp(
            credentialClient: appCredentialClient(),
            controller: signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            ),
          ),
        );
        await tester.pumpAndSettle();
        Brightness renderedBrightness() =>
            Theme.of(tester.element(find.byType(ProductShell))).brightness;
        for (final os in [
          Brightness.light,
          Brightness.dark,
          Brightness.light,
        ]) {
          tester.platformDispatcher.platformBrightnessTestValue = os;
          await tester.pumpAndSettle();
          expect(
            renderedBrightness(),
            selection == 'system'
                ? os
                : selection == 'dark'
                ? Brightness.dark
                : Brightness.light,
          );
        }
        expect(appearanceCalls, ['bootstrapPublicState']);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
