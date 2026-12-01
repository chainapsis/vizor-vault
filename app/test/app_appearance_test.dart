import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/appearance/app_appearance_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';

import 'package:vizor_vault/app/appearance/app_appearance_controller.dart';

class _Store implements AppAppearanceClient {
  AppAppearance value = AppAppearance.system;
  Completer<void>? pending;
  bool fails = false;
  int writes = 0;
  @override
  Future<AppAppearance> read() async => value;
  @override
  Future<void> write(AppAppearance next) async {
    writes++;
    await pending?.future;
    if (fails) throw StateError('public test storage failure');
    value = next;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets(
    'VaultApp leaves an injected appearance controller owned by its caller',
    (tester) async {
      final appearance = AppAppearanceController(_Store());
      await appearance.load();
      final signer = VaultController(CustodyObservationNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          controller: signer,
          appearance: appearance,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(await appearance.select(AppAppearance.dark), isTrue);
      appearance.dispose();
    },
  );

  test('platform methods use the exact app-wide contract and ACK', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {
        'version': 1,
        'theme': call.method == 'appAppearanceRead' ? 'system' : 'dark',
      };
    });
    final store = PlatformAppAppearanceClient();
    expect(await store.read(), AppAppearance.system);
    await store.write(AppAppearance.dark);
    expect(calls.map((call) => call.method), [
      'appAppearanceRead',
      'appAppearanceWrite',
    ]);
    expect(calls[0].arguments, {'version': 1});
    expect(calls[1].arguments, {'version': 1, 'theme': 'dark'});
  });

  test('malformed or mismatched replies never acknowledge a choice', () async {
    for (final reply in <Object?>[
      null,
      {'version': true, 'theme': 'dark'},
      {'version': 1.0, 'theme': 'dark'},
      {'version': 1, 'theme': 'dark', 'network': 0},
      {'version': 1, 'theme': 'other'},
      {'version': 1, 'theme': 'light'},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        PlatformAppAppearanceClient().write(AppAppearance.dark),
        throwsFormatException,
      );
    }
  });

  test('theme changes only after one successful native ACK', () async {
    final store = _Store()..pending = Completer<void>();
    final controller = AppAppearanceController(store);
    addTearDown(controller.dispose);
    await controller.load();
    final selected = controller.select(AppAppearance.dark);
    expect(controller.value, AppAppearance.system);
    expect(controller.busy, isTrue);
    expect(await controller.select(AppAppearance.light), isFalse);
    expect(store.writes, 1);
    store.pending!.complete();
    expect(await selected, isTrue);
    expect(controller.value, AppAppearance.dark);
    expect(controller.busy, isFalse);
    final reopened = AppAppearanceController(store);
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.value, AppAppearance.dark);
  });

  test(
    'failed write retains the last acknowledged mode and can retry',
    () async {
      final store = _Store()..value = AppAppearance.light;
      final controller = AppAppearanceController(store);
      addTearDown(controller.dispose);
      await controller.load();
      store.fails = true;
      expect(await controller.select(AppAppearance.dark), isFalse);
      expect(controller.value, AppAppearance.light);
      expect(controller.message, AppMessage.appearanceSaveFailed);
      expect(
        AppCopy.optional(controller.message),
        'Theme could not be saved. Try again.',
      );
      store.fails = false;
      expect(await controller.select(AppAppearance.dark), isTrue);
      expect(controller.message, isNull);
    },
  );
}
