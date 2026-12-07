import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

Future<void> _paint(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}

VaultInventory _inventory(VaultState state) => VaultInventory.fromNative({
  'version': 1,
  'state': state.name,
  if (state == VaultState.locked) 'profile': 'android-strongbox',
  'recoveryEligible': state == VaultState.locked,
});

void main() {
  Future<VaultController> mount(
    WidgetTester tester,
    MemoryVaultService vault,
  ) async {
    RendererBinding.instance.resetFirstFrameSent();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final signer = VaultController(CustodyObservationNative());
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      signer.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        controller: signer,
        vaultService: vault,
        passphraseService: PassphraseFake(),
        connectionStateService: ConnectionFake(),
      ),
    );
    await _paint(tester);
    return signer;
  }

  testWidgets(
    'cold observation retains launch until the public route is ready',
    (tester) async {
      final observation = Completer<VaultInventory>();
      final vault = MemoryVaultService()
        ..onInventory = () => observation.future;
      await mount(tester, vault);
      expect(RendererBinding.instance.sendFramesToEngine, isFalse);
      expect(find.byType(WelcomeScreen), findsNothing);
      expect(find.text('Opening your wallet…'), findsNothing);
      observation.complete(_inventory(VaultState.empty));
      await _paint(tester);
      expect(RendererBinding.instance.sendFramesToEngine, isTrue);
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(vault.authenticatedInspections, 0);
    },
  );

  testWidgets('disposing a pending bootstrap balances its first-frame hold', (
    tester,
  ) async {
    final observation = Completer<VaultInventory>();
    final vault = MemoryVaultService()..onInventory = () => observation.future;
    await mount(tester, vault);
    expect(RendererBinding.instance.sendFramesToEngine, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(RendererBinding.instance.sendFramesToEngine, isTrue);
    observation.complete(_inventory(VaultState.empty));
    await _paint(tester);
    expect(find.byType(WelcomeScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'native opaque admission permits drawing without admitting Home',
    (tester) async {
      final entry = Completer<VaultEntryResult>();
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      )..onEntry = () => entry.future;
      await mount(tester, vault);
      expect(vault.authenticatedInspections, 1);
      expect(RendererBinding.instance.sendFramesToEngine, isFalse);
      const codec = StandardMethodCodec();
      final replies = <Object?>[];
      unawaited(
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'com.keplr.vizor.vault/native',
          codec.encodeMethodCall(
            const MethodCall('walletEntryPresentation', {
              'version': 2,
              'epoch': 91,
              'revision': 1,
              'surface': 'home',
            }),
          ),
          (value) =>
              replies.add(value == null ? null : codec.decodeEnvelope(value)),
        ),
      );
      await _paint(tester);
      expect(RendererBinding.instance.sendFramesToEngine, isTrue);
      expect(find.byType(StorageScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(replies, isEmpty);
      entry.complete(VaultEntryOpened(_inventory(VaultState.locked)));
      await _paint(tester);
      await _paint(tester);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(replies, [
        {
          'version': 2,
          'epoch': 91,
          'revision': 1,
          'surface': 'home',
          'rendered': true,
        },
      ]);
    },
  );
}
