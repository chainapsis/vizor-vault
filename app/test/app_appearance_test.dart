import 'support/credential_terminal_fixture.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';

void main() {
  testWidgets('app follows OS appearance without reading a stored override', (
    tester,
  ) async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final appearanceCalls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'appAppearanceRead' ||
          call.method == 'appAppearanceWrite') {
        appearanceCalls.add(call.method);
        return {'version': 1, 'theme': 'dark'};
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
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
    Brightness renderedBrightness() =>
        Theme.of(tester.element(find.byType(ProductShell))).brightness;
    expect(renderedBrightness(), Brightness.light);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(renderedBrightness(), Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(renderedBrightness(), Brightness.light);
    expect(appearanceCalls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
