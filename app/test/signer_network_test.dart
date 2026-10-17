import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_service.dart';
import 'package:seal/data/address_service.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/review.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/data/signer_network.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/request_screen.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/independent_batch_fakes.dart';
import 'support/multiple_recipient_fakes.dart';
import 'support/request_fakes.dart';
import 'support/passphrase_fakes.dart';

Map<String, dynamic> jsonFixture(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  final foreignNetwork = kSignerNetwork == 'mainnet' ? 'testnet' : 'mainnet';

  test(
    'bootstrap compares the exact public native network before custody',
    () async {
      const channel = MethodChannel('com.chainapsis.seal/native');
      final messenger = binding.defaultBinaryMessenger;
      final expected = kSignerNetwork == 'mainnet' ? 1 : 2;
      Object? nativeNetwork = expected;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'signerNetwork');
        expect(call.arguments, isNull);
        return nativeNetwork;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await PlatformVaultService().verifyNetwork();
      for (final invalid in [
        expected == 1 ? 2 : 1,
        expected.toDouble(),
        3,
        null,
        'mainnet',
      ]) {
        nativeNetwork = invalid;
        await expectLater(
          PlatformVaultService().verifyNetwork(),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test(
    'a mismatched native build cannot inspect, set up or open a vault',
    () async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      vault.onVerifyNetwork = () =>
          Future.error(const NativeFailure('vault_network_mismatch'));
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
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

  test('account presentation accepts only the build-selected network', () {
    // Structural presentation checks only; actual QR account bytes are verified
    // independently in the native original-PCZT lane.
    final source = jsonFixture('test/fixtures/account-display.json');
    source['network'] = kSignerNetwork;
    final account = AccountDisplay.fromNative(source);
    account.close();
    source['network'] = foreignNetwork;
    expect(
      () => AccountDisplay.fromNative(source),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('ordinary review presentation rejects the other network', () {
    final fields = jsonFixture('../fixtures/ordinary-send/review.json');
    fields['network'] = kSignerNetwork;
    final envelope = {
      'ok': true,
      'handle': 'a' * 64,
      'reviewHash': 'b' * 64,
      'requestDigest': 'c' * 64,
      'effectHash': 'd' * 64,
      'review': fields,
    };
    expect(
      TransactionReview.fromNative(envelope).fields['network'],
      kSignerNetwork,
    );
    fields['network'] = foreignNetwork;
    expect(() => TransactionReview.fromNative(envelope), throwsFormatException);
  });

  test(
    'expanded review presentation accepts only the build-selected network',
    () {
      final multiple = multipleRecipientReview();
      expect(
        TransactionReview.fromNative(multiple).fields['network'],
        kSignerNetwork,
      );
      (multiple['review'] as Map<String, dynamic>)['network'] = foreignNetwork;
      expect(
        () => TransactionReview.fromNative(multiple),
        throwsFormatException,
      );

      final batch = independentBatchReview();
      expect(
        IndependentBatchReview.fromNative(batch).fields['network'],
        kSignerNetwork,
      );
      final batchFields = batch['review'] as Map<String, dynamic>;
      batchFields['network'] = foreignNetwork;
      for (final item in batchFields['items'] as List<dynamic>) {
        ((item as Map<String, dynamic>)['review']
                as Map<String, dynamic>)['network'] =
            foreignNetwork;
      }
      expect(
        () => IndependentBatchReview.fromNative(batch),
        throwsFormatException,
      );

      final itemDrift = independentBatchReview();
      final itemFields = itemDrift['review'] as Map<String, dynamic>;
      final firstItem =
          (itemFields['items'] as List<dynamic>).first as Map<String, dynamic>;
      (firstItem['review'] as Map<String, dynamic>)['network'] = foreignNetwork;
      expect(
        () => IndependentBatchReview.fromNative(itemDrift),
        throwsFormatException,
      );
    },
  );

  test(
    'address presentation and network must agree with the native selection',
    () {
      final prefix = kSignerNetwork == 'mainnet' ? 'u1' : 'utest1';
      final envelope = <String, dynamic>{
        'version': 1,
        'id': 'a' * 64,
        'verification': {
          'handle': 'b' * 64,
          'network': kSignerNetwork,
          'accountIndex': 0,
          'ownership': 'external',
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
      (envelope['verification'] as Map)['network'] = foreignNetwork;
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

  test('every supported profile can change the request owner', () async {
    final service = RecordingReviewScanService();
    final controller = RequestController(
      service,
      camera: RequestCamera(),
      waitForHiddenFrame: () async {},
    );
    addTearDown(controller.dispose);
    addTearDown(service.privacy.close);
    controller.selectProfile(ReviewScanProfile.multipleRecipientV1);
    expect(controller.selectedProfile, ReviewScanProfile.multipleRecipientV1);
    await controller.start();
    expect(service.startProfiles.single, controller.selectedProfile);
    await controller.close();
  });

  testWidgets(
    'Home displays the selected network and offers every signing profile',
    (tester) async {
      final signer = SealController(CustodyObservationNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        SealApp(
          passphraseService: PassphraseFake(),
          controller: signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'ios-keychain-device-passcode',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(kSignerNetworkLabel.replaceAll(' ', '\u00A0')),
        findsOneWidget,
      );

      final service = RecordingReviewScanService();
      final requests = RequestController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(requests.dispose);
      addTearDown(service.privacy.close);
      await tester.pumpWidget(
        MaterialApp(
          home: RequestScreen(controller: requests, onExit: () async {}),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('One recipient'), findsOneWidget);
      expect(find.text('Multiple recipients'), findsOneWidget);
      expect(find.text('Multiple transactions'), findsOneWidget);
    },
  );
}
