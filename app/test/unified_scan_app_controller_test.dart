import 'package:vault/ui/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/native_support_diagnostic.dart';
import 'package:vault/data/unified_scan_service.dart';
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

  void emitUnifiedError(String code) {
    final session = unified.session;
    unified.eventsController.add(
      UnifiedScanEvent.fromNative({
        'version': 1,
        'id': session.id,
        'handle': session.handle,
        'generation': session.generation,
        'phase': 'error',
        'result': {'code': code},
      }),
    );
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

  test('request selection publishes no route until receipt and starts no second intake', () async {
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
  });

  test(
    'selected scan-ready refusal remains visible on its request route',
    () async {
      final rig = _Rig(selectionKind: 'request', requestState: 'scanReady');
      rigs.add(rig);
      await rig.ready();
      final diagnostic = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'signing-admission',
        'reason': 'inactive',
        'nativeStatus': 5,
      });
      rig.request.onScanAcknowledge = (_) async =>
          throw NativeFailure('vendor-private-failure', diagnostic: diagnostic);

      await rig.app.openUnifiedScan();
      rig.unified.emitCandidate();
      await _flush(10);

      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.phase, RequestPhase.idle);
      expect(
        controllerMessageText(rig.app.requests.message!),
        'The request could not be verified. Try scanning again.',
      );
      expect(rig.app.requests.responseFailureCode, 'response_unavailable');
      expect(rig.app.requests.supportDiagnostic, same(diagnostic));
      expect(rig.request.starts, isEmpty);
      expect(rig.unified.cancellations, isEmpty);
    },
  );

  test('address selection enters result flow after receipt without permission or start', () async {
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
  });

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

  test('terminal failure reaches Home with exact bounded notice', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();

    rig.emitUnifiedError('native');
    await _flush();

    expect(rig.app.stage, AppStage.shell);
    expect(
      rig.app.unifiedScanFailureNotice?.message,
      UnifiedScanController.failureMessage,
    );
    expect(rig.app.unifiedScanFailureNotice?.supportCode, 'native');
    expect(AppCopy.optional(rig.app.recoveryMessage), isNull);
  });

  test(
    'explicit Back stays notice-free and retry clears an old failure',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      await rig.app.openUnifiedScan();
      await rig.app.goBack();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.unifiedScanFailureNotice, isNull);

      await rig.app.openUnifiedScan();
      rig.emitUnifiedError('expired');
      await _flush();
      expect(rig.app.unifiedScanFailureNotice?.supportCode, 'expired');

      await rig.app.openUnifiedScan();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.app.unifiedScanFailureNotice, isNull);
      expect(rig.app.unified.terminalFailure, isNull);
    },
  );

  test('wallet reset clears old scan notice', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    rig.emitUnifiedError('native');
    await _flush();
    expect(rig.app.unifiedScanFailureNotice, isNotNull);

    rig.vault.state = VaultState.empty;
    rig.vault.profile = null;
    await rig.app.refreshInventory();
    expect(rig.app.unifiedScanFailureNotice, isNull);
    expect(rig.app.unified.terminalFailure, isNull);
  });

  test(
    'cleanup failure keeps storage fault stronger than scan notice',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      rig.unified.cancelFailure = StateError('cleanup failed');
      await rig.app.openUnifiedScan();

      rig.emitUnifiedError('native');
      await _flush();

      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.unifiedScanFailureNotice, isNull);
      expect(rig.app.unified.terminalFailure, isNull);
      expect(
        AppCopy.optional(rig.app.recoveryMessage),
        controllerMessageText(UnifiedScanController.cleanupMessage),
      );
    },
  );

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
