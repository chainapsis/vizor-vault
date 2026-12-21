import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';
import 'support/account_display_native_fake.dart';

import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/unified_scan_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hidden close during grace is adopted while a camera permission modal owns the host', () async {
    final signer = VaultController(CustodyObservationNative());
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    final permission = Completer<bool>();
    final camera = RequestCamera()..onPermission = () => permission.future;
    final app = AppController(
      signer,
      vaultService: vault,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      unifiedScanService: RecordingUnifiedScanService(),
      unifiedCameraService: camera,
    );
    addTearDown(app.dispose);
    addTearDown(signer.dispose);
    final events = PlatformPrivacyEventClient.instance;
    addTearDown(events.endCameraPermissionRequest);
    await app.refreshInventory();
    vault.sessions.openHidden();
    installAccountDisplayNativeFake(
      name: () =>
          vault.sessions.current?.context.kind == WalletContextKind.passphrase
          ? 'Valiant Pioneer'
          : defaultAccountDisplayName,
    );
    await app.refreshInventory();
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.hasViewingContext, isTrue);
    expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
    final authenticates = vault.authenticatedInspections;
    final opening = app.openUnifiedScan();
    await Future<void>.delayed(Duration.zero);
    events.beginCameraPermissionRequest();
    const codec = StandardMethodCodec();
    Object? ack;
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'com.keplr.vizor.vault/native',
          codec.encodeMethodCall(
            const MethodCall('cameraPermissionTicketArmed', {'version': 1}),
          ),
          (value) => ack = codec.decodeEnvelope(value!),
        );
    expect(ack, {'version': 1, 'accepted': true});
    expect(app.nativePresentationCovered, isTrue);
    app.onLifecycle(AppLifecycleState.paused);
    expect(
      app.hasPassphraseWallet,
      isTrue,
      reason: 'Flutter visibility cannot predict a hidden close',
    );
    vault.sessions.closing();
    vault.sessions.openBase();
    expect(app.hasPassphraseWallet, isFalse);
    expect(
      app.hasViewingContext,
      isTrue,
      reason: 'Base selection survives Rust grace',
    );
    permission.complete(false);
    await opening;
    events.endCameraPermissionRequest();
    app.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(vault.walletLocks, 0);
    expect(vault.authenticatedInspections, authenticates);
  });

  test('a backwards snapshot cannot restore a retired hidden label or clear a fault', () async {
    final signer = VaultController(CustodyObservationNative());
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    final app = AppController(signer, vaultService: vault);
    addTearDown(app.dispose);
    addTearDown(signer.dispose);
    await app.refreshInventory();
    final hidden = vault.sessions.openHidden();
    expect(app.hasPassphraseWallet, isTrue);
    final base = vault.sessions.openBase();
    vault.sessions.events.add(hidden);
    expect(app.hasPassphraseWallet, isFalse);
    expect(app.hasViewingContext, isTrue);
    vault.sessions.fault();
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasViewingContext, isFalse);
    vault.sessions.events.add(base);
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasViewingContext, isFalse);
  });
}
