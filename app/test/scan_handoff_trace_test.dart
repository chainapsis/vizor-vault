import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:vizor_vault/features/address_check/state/address_controller.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/wallet_display_lookup_fake.dart';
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
      displayLookupClient: displayLookup,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      vaultService: vault,

      accountService: account,
      phraseService: phrase,
      sharedSpendService: request,
      requestCameraService: requestCamera,
      addressService: address,
      addressCameraService: addressCamera,
      unifiedScanService: unified,
      unifiedCameraService: unifiedCamera,
      waitForHiddenFrame: () async {
        hiddenFrames++;
        await hiddenFrameGate?.future;
      },
    );
  }

  final signer = VaultController(CustodyObservationNative());
  final displayLookup = WalletDisplayLookupFake.withNativeSelection(
    reply: const DisplayProjectionFixture.defaultReply(),
  );
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  late final walletSelections = vault.sessions;
  final account = RecordingAccountService();
  final phrase = RecordingPhraseService();
  final request = RecordingSharedSpendService();
  final address = RecordingAddressService();
  final requestCamera = RequestCamera();
  final addressCamera = RequestCamera();
  final unifiedCamera = RequestCamera();
  final RecordingUnifiedScanService unified;
  int hiddenFrames = 0;
  Completer<void>? hiddenFrameGate;
  late final AppController app;
  bool disposed = false;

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
    if (!disposed) app.dispose();
    signer.dispose();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
    await unified.dispose();
    await walletSelections.close();
  }
}

// Native-facing fixtures use public synthetic data. The snapshots deliberately
// retain equality between distinct opaque IDs rather than erasing all handles.
final class _Trace {
  _Trace(this.rig) {
    rig.app.addListener(observe);
  }
  final _Rig rig;
  final events = <Map<String, Object?>>[];
  final ids = <String, String>{};
  String label(String value) =>
      ids.putIfAbsent(value, () => 'opaque${ids.length}');
  void observe() => mark('notify');
  void mark(String event) {
    final a = rig.app;
    events.add({
      'event': event,
      'stage': a.stage.name,
      'unified': a.unified.phase.name,
      'unifiedOwner': a.unified.hasOwner,
      'request': a.requests.phase.name,
      'requestOwner': a.requests.hasOwner,
      'requestPending': a.requests.presentationPending,
      'addressOwner': a.addresses.hasOwner,
      'notice': a.unifiedScanFailureNotice?.supportCode,
      'starts': rig.unified.starts.map(label).toList(),
      'deliveryACK': rig.unified.selections.map(label).toList(),
      'frameACK': rig.unified.presentationAcknowledgements
          .map(
            (v) => {
              'id': label(v.id),
              'handle': label(v.handle),
              'kind': v.selection,
            },
          )
          .toList(),
      'neutralCancel': rig.unified.cancellations.map(label).toList(),
      'hiddenACK': rig.unified.cancelledHidden.map(label).toList(),
      'requestTerminate': rig.request.terminated.map(label).toList(),
      'addressCancel': rig.address.cancellations.map(label).toList(),
      'addressHidden': rig.address.acknowledgements.map(label).toList(),
      'hiddenFrames': rig.hiddenFrames,
    });
  }

  void save(String name) {
    if (!rig.disposed) rig.app.removeListener(observe);
    final dir = Platform.environment['VAULT_SCAN_TRACE_DIR'];
    if (dir != null) {
      final file = File('$dir/$name.json')..parent.createSync(recursive: true);
      file.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(events)}\n',
      );
    }
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  final dir = Platform.environment['VAULT_SCAN_CAPTURE_DIR'];
  if (dir == null) return;
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$dir/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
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

  for (final failed in [false, true]) {
    testWidgets(
      'public neutral ${failed ? 'failed' : 'waiting'} close preserves destination',
      (tester) async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        tester.view.physicalSize = const Size(430, 932);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await rig.ready();
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: RepaintBoundary(
              key: key,
              child: ProductShell(
                controller: rig.app,
                cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        );
        final opening = rig.app.openUnifiedScan();
        await tester.pump();
        await opening;
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        if (failed) {
          rig.unified.cancelFailure = const NativeFailure('vault_storage');
        }
        final exit = Completer<void>();
        var exits = 0;
        final closing = rig.app.closeUnifiedScan(
          afterHidden: () {
            exits++;
            return exit.future;
          },
        );
        await tester.pump();
        await tester.pump();
        try {
          expect(
            rig.app.stage,
            failed ? AppStage.storageBlocked : AppStage.unifiedScan,
          );
          expect(exits, failed ? 0 : 1);
          expect(rig.app.unified.hasOwner, isFalse);
          await _capture(
            tester,
            key,
            failed ? 'neutral-close-failed' : 'neutral-close-waiting',
          );
        } finally {
          exit.complete();
          await closing;
        }
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          rig.app.stage,
          failed ? AppStage.storageBlocked : AppStage.shell,
        );
        await _capture(
          tester,
          key,
          failed ? 'neutral-close-failed-result' : 'neutral-close-result',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('public background retirement rejects the stale scan exit', (
    tester,
  ) async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await rig.ready();
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: RepaintBoundary(
          key: key,
          child: ProductShell(
            controller: rig.app,
            cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
          ),
        ),
      ),
    );
    final opening = rig.app.openUnifiedScan();
    await tester.pump();
    await opening;
    final exit = Completer<void>();
    final closing = rig.app.closeUnifiedScan(afterHidden: () => exit.future);
    await tester.pump();
    await tester.pump();
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.walletSelections.retire(1);
    await tester.pump();
    await tester.pump();
    exit.complete();
    await closing;
    await tester.pump();
    await tester.pumpAndSettle();
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.app.stage, isNot(AppStage.shell));
    await _capture(tester, key, 'background-stale-exit');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final kind in ['partial', 'ready', 'address']) {
    testWidgets('public $kind scan handoff preserves camera and frame gates', (
      tester,
    ) async {
      final rig = _Rig(
        selectionKind: kind == 'address' ? 'address' : 'request',
        requestState: kind == 'ready' ? 'scanReady' : 'scanning',
      );
      rigs.add(rig);
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await rig.ready();
      final key = GlobalKey();
      var cameraCreates = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RepaintBoundary(
            key: key,
            child: ProductShell(
              controller: rig.app,
              cameraBuilder: (_, _) {
                cameraCreates++;
                return const ColoredBox(color: Colors.black);
              },
            ),
          ),
        ),
      );
      final opening = rig.app.openUnifiedScan();
      await tester.pump();
      await opening;
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(cameraCreates, greaterThan(0));
      await _capture(tester, key, '$kind-neutral');
      rig.unified.selectionReceipt = Completer<void>();
      rig.unified.emitCandidate();
      await tester.pump();
      await tester.pump();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.unified.presentationAcknowledgements, isEmpty);
      await _capture(tester, key, '$kind-delivery-waiting');
      rig.unified.selectionReceipt!.complete();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(
        rig.app.stage,
        kind == 'address' ? AppStage.addressCheck : AppStage.requestReview,
      );
      expect(rig.unifiedCamera.permissions, 1);
      expect(rig.request.starts, isEmpty);
      expect(rig.address.starts, isEmpty);
      if (kind == 'partial') {
        expect(rig.app.requests.phase, RequestPhase.scanning);
        expect(rig.app.requests.presentationPending, isTrue);
        expect(rig.unified.presentationAcknowledgements, isEmpty);
      } else {
        expect(rig.unified.presentationAcknowledgements, hasLength(1));
      }
      await _capture(tester, key, '$kind-selected');
      if (kind == 'address') {
        await rig.app.closeAddressCheck();
      } else {
        await rig.app.closeRequestReview();
      }
      await tester.pump();
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.shell);
      await _capture(tester, key, '$kind-closed');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('prepared request delegates follow the live child epoch', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    // Exercise the prepared API independently of engine delivery. The actual
    // App callback still checks and transfers its real current lease/route.
    final prepared = rig.app.unified.prepareSelection(rig.unified.selected);
    expect(prepared.acceptsSelectedState, isFalse);
    final epoch = prepared.selectedStateEpoch;
    prepared.commit();
    expect(prepared.acceptsSelectedState, isTrue);
    rig.hiddenFrameGate = Completer<void>();
    rig.request.emitScanReady(rig.unified.session.id);
    await _flush();
    try {
      expect(rig.app.requests.phase, RequestPhase.verifying);
      expect(prepared.acceptsSelectedState, isFalse);
      expect(prepared.selectedStateEpoch, greaterThan(epoch));
    } finally {
      rig.hiddenFrameGate!.complete();
      await _flush();
    }
    await rig.app.closeRequestReview();
  });

  for (final kind in ['request', 'address']) {
    test(
      '$kind prepareCommit refusal preserves scan route and same lease',
      () async {
        final rig = _Rig(selectionKind: kind);
        rigs.add(rig);
        await rig.ready();
        await rig.app.openUnifiedScan();
        final prepared = rig.app.unified.prepareSelection(rig.unified.selected);
        // The merged contract has no Dart lifetime argument. A non-idle child
        // still refuses preparation before transferring the scan lease.
        if (kind == 'request') {
          rig.app.requests.phase = RequestPhase.verifying;
        } else {
          rig.app.addresses.phase = AddressPhase.verifying;
        }
        expect(prepared.commit, throwsA(isA<NativeFailure>()));
        expect(
          kind == 'request'
              ? rig.app.requests.phase == RequestPhase.verifying
              : rig.app.addresses.phase == AddressPhase.verifying,
          isTrue,
        );
        // Restore the prepared child's readiness; the same public scan route
        // and prepared delegate must still be able to transfer the same lease.
        if (kind == 'request') {
          rig.app.requests.phase = RequestPhase.idle;
        } else {
          rig.app.addresses.phase = AddressPhase.idle;
        }
        expect(rig.app.stage, AppStage.unifiedScan);
        expect(rig.app.requests.phase, RequestPhase.idle);
        expect(prepared.acceptsSelectedState, isFalse);
        prepared.commit();
        expect(
          rig.app.stage,
          kind == 'request' ? AppStage.requestReview : AppStage.addressCheck,
        );
        if (kind == 'request') {
          await rig.app.closeRequestReview();
        } else {
          await rig.app.closeAddressCheck();
        }
      },
    );

    test(
      '$kind handoff separates delivery, commit and selected cleanup',
      () async {
        final rig = _Rig(selectionKind: kind);
        rigs.add(rig);
        await rig.ready();
        final trace = _Trace(rig);
        rig.app.addListener(() {
          if (rig.app.requests.phase == RequestPhase.scanning) {
            expect(rig.app.stage, AppStage.requestReview);
          }
        });
        final delivery = Completer<void>();
        rig.unified.selectionReceipt = delivery;
        await rig.app.openUnifiedScan();
        trace.mark('started');
        final id = rig.unified.session.id;
        rig.unified.emitCandidate();
        await _flush();
        trace.mark('deliveryWaiting');
        expect(rig.app.stage, AppStage.unifiedScan);
        expect(rig.unified.selections, [rig.unified.selected.selectedHandle]);
        expect(rig.unified.presentationAcknowledgements, isEmpty);
        expect(rig.app.requests.phase, RequestPhase.idle);
        delivery.complete();
        await _flush(12);
        trace.mark('committed');
        expect(
          rig.app.stage,
          kind == 'request' ? AppStage.requestReview : AppStage.addressCheck,
        );
        expect(rig.unifiedCamera.permissions, 1);
        expect(rig.request.starts, isEmpty);
        expect(rig.address.starts, isEmpty);
        expect(rig.requestCamera.permissions, 0);
        expect(rig.addressCamera.permissions, 0);
        expect(rig.unified.presentationAcknowledgements, isEmpty);
        if (kind == 'request') {
          await rig.app.closeRequestReview();
        } else {
          await rig.app.closeAddressCheck();
        }
        trace.mark('closed');
        expect(rig.app.stage, AppStage.shell);
        expect(rig.unified.cancellations, isEmpty);
        expect(rig.unified.presentationAcknowledgements, [
          (
            id: id,
            handle: rig.unified.selected.selectedHandle,
            selection: kind,
          ),
        ]);
        expect(
          kind == 'request'
              ? rig.request.terminated
              : rig.address.cancellations,
          [id],
        );
        trace.save('$kind-delivery-close');
      },
    );

    test(
      '$kind lost delivery reply cleans selected owner and fences successor',
      () async {
        final rig = _Rig(selectionKind: kind);
        rigs.add(rig);
        await rig.ready();
        final trace = _Trace(rig);
        final delivery = Completer<void>();
        rig.unified.selectionReceipt = delivery;
        await rig.app.openUnifiedScan();
        rig.unified.emitCandidate();
        await _flush();
        trace.mark('deliveryLost');
        await rig.app.closeUnifiedScan();
        trace.mark('selectedClosed');
        expect(rig.app.stage, AppStage.shell);
        expect(rig.unified.cancellations, isEmpty);
        expect(rig.unified.presentationAcknowledgements, hasLength(1));
        rig.unified.selectionReceipt = null;
        await rig.app.openUnifiedScan();
        expect(rig.unified.starts, hasLength(2));
        expect(rig.unified.starts[0], isNot(rig.unified.starts[1]));
        delivery.complete();
        await _flush(12);
        trace.mark('lateReply');
        expect(rig.app.stage, AppStage.unifiedScan);
        expect(rig.app.requests.phase, RequestPhase.idle);
        expect(rig.unified.presentationAcknowledgements, hasLength(1));
        expect(rig.unified.cancellations, isEmpty);
        await rig.app.closeUnifiedScan();
        trace.mark('successorClosed');
        expect(rig.unified.cancellations, [rig.unified.starts.last]);
        trace.save('$kind-lost-reply-successor');
      },
    );
  }

  test(
    'disposed app joins prepared cleanup without route publication',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final trace = _Trace(rig);
      final delivery = Completer<void>();
      rig.unified.selectionReceipt = delivery;
      await rig.app.openUnifiedScan();
      rig.unified.emitCandidate();
      await _flush();
      final cleanup = Completer<void>();
      rig.request.onTerminate = (_) => cleanup.future;
      final closing = rig.app.closeUnifiedScan();
      await _flush();
      expect(rig.request.terminated, hasLength(1));
      expect(rig.unified.presentationAcknowledgements, isEmpty);
      trace.mark('cleanupWaiting');
      rig.app.dispose();
      rig.disposed = true;
      cleanup.complete();
      delivery.complete();
      await closing;
      await _flush(12);
      trace.mark('disposedCleanupJoined');
      expect(rig.unified.cancellations, isEmpty);
      expect(rig.unified.presentationAcknowledgements, hasLength(1));
      expect(rig.app.stage, isNot(AppStage.requestReview));
      trace.save('dispose-prepared-cleanup');
    },
  );

  test(
    'neutral hidden and presentation exit are independent barriers',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final trace = _Trace(rig);
      await rig.app.openUnifiedScan();
      final hidden = Completer<void>();
      rig.hiddenFrameGate = hidden;
      final exit = Completer<void>();
      var exitCalls = 0;
      final closing = rig.app.closeUnifiedScan(
        afterHidden: () {
          exitCalls++;
          return exit.future;
        },
      );
      await _flush();
      trace.mark('hiddenWaiting');
      expect(rig.unified.cancellations, hasLength(1));
      expect(rig.unified.cancelledHidden, isEmpty);
      expect(exitCalls, 0);
      hidden.complete();
      await _flush();
      trace.mark('exitWaiting');
      expect(rig.unified.cancelledHidden, hasLength(1));
      expect(exitCalls, 1);
      expect(rig.app.unified.hasOwner, isFalse);
      expect(rig.app.stage, AppStage.unifiedScan);
      exit.complete();
      await closing;
      trace.mark('closed');
      expect(rig.app.stage, AppStage.shell);
      trace.save('neutral-hidden-exit');
    },
  );

  test('late exit cannot publish after background retirement', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    final trace = _Trace(rig);
    await rig.app.openUnifiedScan();
    final exit = Completer<void>();
    final closing = rig.app.closeUnifiedScan(afterHidden: () => exit.future);
    await _flush();
    trace.mark('exitWaiting');
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.walletSelections.retire(1);
    await _flush();
    trace.mark('retired');
    exit.complete();
    await closing;
    trace.mark('lateExit');
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.app.stage, isNot(AppStage.shell));
    trace.save('late-exit-retirement');
  });

  test(
    'failed neutral cleanup dominates notice and skips exit animation',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final trace = _Trace(rig);
      await rig.app.openUnifiedScan();
      rig.unified.cancelFailure = const NativeFailure('vault_storage');
      var exitCalls = 0;
      await rig.app.closeUnifiedScan(
        afterHidden: () async {
          exitCalls++;
        },
      );
      trace.mark('failed');
      expect(exitCalls, 0);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.unifiedScanFailureNotice, isNull);
      expect(rig.app.unified.hasCleanupFault, isTrue);
      await rig.app.openUnifiedScan();
      expect(rig.unified.starts, hasLength(1));
      trace.save('failed-cleanup');
    },
  );

  test(
    'terminal notice preserves occurrence through unrelated notification',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final trace = _Trace(rig);
      await rig.app.openUnifiedScan();
      rig.emitUnifiedError('native');
      await _flush(12);
      final notice = rig.app.unifiedScanFailureNotice;
      expect(notice, isNotNull);
      trace.mark('notice');
      await rig.app.refreshInventory();
      expect(rig.app.unifiedScanFailureNotice, same(notice));
      rig.app.dismissUnifiedScanFailure();
      trace.mark('dismissed');
      expect(rig.app.unifiedScanFailureNotice, isNull);
      trace.save('notice-occurrence');
    },
  );
}
