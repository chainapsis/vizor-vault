import 'support/credential_terminal_fixture.dart';

import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/current_account_display_fixture.dart';
import 'support/passphrase_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  final foreignNetwork = kSignerNetwork == 'mainnet' ? 'testnet' : 'mainnet';

  test(
    'bootstrap compares the exact public native network before custody',
    () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger = binding.defaultBinaryMessenger;
      final expected = kSignerNetwork == 'mainnet' ? 1 : 2;
      Object? nativeNetwork = {
        'version': 1,
        'network': expected,
        'epoch': signerNetworkState.epoch,
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'networkState');
        expect(call.arguments, isNull);
        return nativeNetwork;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await PlatformVaultClient().verifyNetwork();
      for (final invalid in [
        {
          'version': 1,
          'network': expected == 1 ? 2 : 1,
          'epoch': signerNetworkState.epoch,
        },
        expected.toDouble(),
        3,
        null,
        'mainnet',
      ]) {
        nativeNetwork = invalid;
        await expectLater(
          PlatformVaultClient().verifyNetwork(),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test(
    'invalid native network state cannot inspect, set up or open a vault',
    () async {
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      vault.onVerifyNetwork = () =>
          Future.error(const NativeFailure('vault_network_mismatch'));
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(sessions: vault.sessions),
        vaultService: vault,
      );
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      await app.refreshInventory();
      expect(vault.inspections, 0);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.title, 'Signing network mismatch');
      expect(app.hasLockedVault, isFalse);
      expect(app.canAttemptRecovery, isFalse);
      app.openAccountReveal();
      app.openRequestReview();
      expect(app.stage, AppStage.storageBlocked);
    },
  );

  test('account presentation accepts only the native-selected network', () {
    // Structural presentation checks only; actual QR account bytes are verified
    // independently in the native original-PCZT lane.
    final source = currentAccountDisplayFixture();
    final account = AccountDisplay.fromNative(
      source,
      lifetime: const TimedQrLifetime(Duration(seconds: 120)),
    );
    account.close();
    source['network'] = foreignNetwork;
    expect(
      () => AccountDisplay.fromNative(
        source,
        lifetime: const TimedQrLifetime(Duration(seconds: 120)),
      ),
      throwsA(isA<NativeFailure>()),
    );
  });

  test(
    'address presentation and network must agree with the native selection',
    () {
      final prefix = kSignerNetwork == 'mainnet' ? 'u1' : 'utest1';
      final envelope = <String, dynamic>{
        'version': 2,
        'id': 'a' * 64,
        'verification': {
          'handle': 'b' * 64,
          'accountIndex': 0,
          'verdict': 'ownedReceive',
          'addressKind': 'UA',
          'activeNetwork': kSignerNetwork,
          'detectedNetwork': kSignerNetwork,
          'receiverMask': 1,
          'orchardState': 'ownedReceive',
          'saplingState': 'absent',
          'transparentState': 'absent',
          'unsupportedMask': 0,
          'searchLimit': 0,
          // Only presentation sanity: native canonical decoding owns checksum
          // validation and address derivation.
          'address': prefix + 'q' * 104,
        },
      };
      final address = AddressVerification.fromReply(
        envelope,
        id: 'a' * 64,
        handle: 'b' * 64,
      );
      expect(address.address, startsWith(prefix));
      address.close();
      (envelope['verification'] as Map)['activeNetwork'] = foreignNetwork;
      expect(
        () => AddressVerification.fromReply(
          envelope,
          id: 'a' * 64,
          handle: 'b' * 64,
        ),
        throwsA(isA<NativeFailure>()),
      );
    },
  );

  testWidgets('Home shows the selected Testnet status for a fixture', (
    tester,
  ) async {
    final signer = VaultController(CustodyObservationNative());
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      // Startup may have briefly mounted Prepare and started public advice.
      await tester.pump(const Duration(milliseconds: 1500));
      signer.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        credentialClient: appCredentialClient(),
        passphraseService: PassphraseFake(),
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'ios-keychain-device-passcode',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(kSignerNetwork, 'testnet');
    expect(find.text('Testnet'), findsOneWidget);
    expect(find.text('Zcash mainnet'), findsNothing);
  });
}
