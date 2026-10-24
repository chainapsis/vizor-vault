import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/unified_scan_controller.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';

Future<void> _flush([int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

final class _Rig {
  _Rig({required String selectionKind, String requestState = 'scanning'})
    : unified = RecordingUnifiedScanService(
        selectionKind: selectionKind,
        requestState: requestState,
      ) {
    request.installChannel();
    app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: vault,
      accountService: account,
      phraseService: phrase,
      sharedSpendService: request,
      requestCameraService: requestCamera,
      addressService: address,
      addressCameraService: addressCamera,
      unifiedScanService: unified,
      unifiedCameraService: unifiedCamera,
      waitForHiddenFrame: () async {},
    );
  }

  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final account = RecordingAccountService();
  final phrase = RecordingPhraseService();
  final request = RecordingSharedSpendService();
  final address = RecordingAddressService();
  final requestCamera = RequestCamera();
  final addressCamera = RequestCamera();
  final unifiedCamera = RequestCamera();
  final RecordingUnifiedScanService unified;
  late final AppController app;

  Future<void> ready() async {
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
  }

  Future<void> dispose() async {
    if (app.requests.hasOwner) await app.requests.close();
    if (app.addresses.hasOwner) await app.addresses.close();
    if (app.unified.hasOwner) await app.unified.close();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
    await unified.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final rigs = <_Rig>[];
  tearDown(() async {
    for (final rig in rigs.reversed) {
      await rig.dispose();
    }
    rigs.clear();
  });

  test(
    'request selection publishes no route until receipt and starts no second intake',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      rig.unified.selectionReceipt = Completer<void>();

      final opening = rig.app.openUnifiedScan();
      await _flush();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.unifiedCamera.permissions, 1);
      expect(rig.requestCamera.permissions, 0);
      rig.unified.emitCandidate();
      await _flush();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.app.requests.phase, RequestPhase.idle);
      expect(rig.app.requests.hasOwner, isTrue);
      expect(rig.request.starts, isEmpty);

      rig.unified.selectionReceipt!.complete();
      await opening;
      await _flush();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.phase, RequestPhase.scanning);
      expect(rig.requestCamera.permissions, 0);
      expect(rig.request.starts, isEmpty);
      expect(rig.unified.cancellations, isEmpty);
    },
  );

  test(
    'address selection enters result flow after receipt without permission or start',
    () async {
      final rig = _Rig(selectionKind: 'address');
      rigs.add(rig);
      await rig.ready();
      rig.unified.selectionReceipt = Completer<void>();

      await rig.app.openUnifiedScan();
      rig.unified.emitCandidate();
      await _flush();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.address.verifications, isEmpty);

      rig.unified.selectionReceipt!.complete();
      await _flush();
      expect(rig.app.stage, AppStage.addressCheck);
      expect(rig.addressCamera.permissions, 0);
      expect(rig.address.starts, isEmpty);
      expect(rig.address.verifications, [rig.unified.session.id]);
      expect(rig.app.addresses.verification, isNotNull);
      expect(rig.unified.cancellations, isEmpty);
    },
  );

  test('retained signing continuation bypasses unified intake', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openRequestReview();
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.request.starts, hasLength(1));
    expect(rig.unified.starts, isEmpty);
    expect(rig.unifiedCamera.permissions, 0);
  });

  test(
    'request cleanup retires prepared selection when ACK is not reached',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      var closing = false;
      rig.app.addListener(() {
        if (!closing &&
            rig.app.unified.phase == UnifiedScanPhase.adopting &&
            rig.unified.selections.isEmpty) {
          closing = true;
          unawaited(rig.app.closeUnifiedScan());
        }
      });

      await rig.app.openUnifiedScan();
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await _flush(10);
      expect(rig.unified.selections, isEmpty);
      expect(rig.request.terminated, [id]);
      expect(rig.unified.cancellations, isEmpty);
      expect(rig.app.stage, AppStage.shell);
      await rig.app.openUnifiedScan();
      expect(rig.unified.starts, hasLength(2));
    },
  );

  test(
    'request cleanup retires selection when native ACK reply is lost',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      rig.unified.selectionReceipt = Completer<void>();
      await rig.app.openUnifiedScan();
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await _flush();
      expect(rig.unified.selections, ['ef' * 32]);

      await rig.app.closeUnifiedScan();
      expect(rig.request.terminated, [id]);
      expect(rig.unified.cancellations, isEmpty);
      expect(rig.app.stage, AppStage.shell);
      await rig.app.openUnifiedScan();
      expect(rig.unified.starts, hasLength(2));
    },
  );

  test(
    'address cleanup joins passive handoff after lost native ACK reply',
    () async {
      final rig = _Rig(selectionKind: 'address');
      rigs.add(rig);
      await rig.ready();
      rig.unified.selectionReceipt = Completer<void>();
      await rig.app.openUnifiedScan();
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await _flush();
      expect(rig.unified.selections, ['b' * 64]);

      await rig.app.closeUnifiedScan();
      expect(rig.address.cancellations, [id]);
      expect(rig.address.acknowledgements, [id]);
      expect(rig.unified.cancellations, isEmpty);
      expect(rig.app.stage, AppStage.shell);
      await rig.app.openUnifiedScan();
      expect(rig.unified.starts, hasLength(2));
    },
  );
}
