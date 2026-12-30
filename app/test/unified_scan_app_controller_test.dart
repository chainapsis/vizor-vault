import 'package:flutter/services.dart';
import 'package:vizor_vault/features/scanning/widgets/scan_progress_bar.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/features/scanning/state/unified_scan_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'package:vizor_vault/core/wallet/signer_network_client.dart';

import 'support/vault_semantic_finders.dart';
import 'support/wallet_display_lookup_fake.dart';
import 'support/receive_address_fixture.dart';
import 'support/connection_state_fake.dart';

import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/features/scanning/screens/unified_scan_screen.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';

import 'support/address_fakes.dart';
import 'support/credential_operation_actor.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/wallet_context_fixture.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';

Future<void> _armNativePermissionTicket() async {
  final events = PlatformPrivacyEventClient.instance;
  events.beginCameraPermissionRequest();
  const codec = StandardMethodCodec();
  Object? ack;
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'com.keplr.vizor.vault/native',
        codec.encodeMethodCall(
          const MethodCall('cameraPermissionTicketArmed', {'version': 1}),
        ),
        (bytes) => ack = codec.decodeEnvelope(bytes!),
      );
  expect(ack, {'version': 1, 'accepted': true});
}

Future<void> _flush([int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

final class _StableCameraProbe extends StatefulWidget {
  const _StableCameraProbe({required this.handle});

  final String handle;

  static int initializations = 0;
  static int disposals = 0;
  static final handles = <String>[];

  static void reset() {
    initializations = 0;
    disposals = 0;
    handles.clear();
  }

  @override
  State<_StableCameraProbe> createState() => _StableCameraProbeState();
}

final class _StableCameraProbeState extends State<_StableCameraProbe> {
  @override
  void initState() {
    super.initState();
    _StableCameraProbe.initializations++;
    _StableCameraProbe.handles.add(widget.handle);
  }

  @override
  void didUpdateWidget(covariant _StableCameraProbe oldWidget) {
    super.didUpdateWidget(oldWidget);
    _StableCameraProbe.handles.add(widget.handle);
  }

  @override
  void dispose() {
    _StableCameraProbe.disposals++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Colors.black);
}

/// Hold the decoded native completion until the synthetic PIN is submitted.
final class _PinSigningRunner extends TerminalCredentialRunner {
  _PinSigningRunner(this.native, this.credentials);

  final CredentialOperationActor native;
  final CredentialRouteController credentials;

  @override
  Future<CredentialResult> run(
    String operation,
    CredentialFlow flow,
    Future<CredentialStep> Function() start,
  ) => credentials.run(operation, flow, () async {
    native.terminal = await super.run(operation, flow, start);
    return native.need(operation, purpose: CredentialPurpose.authorize);
  });
}

final class _Rig {
  _Rig({
    required String selectionKind,
    String requestState = 'scanning',
    ConnectionStateController? connections,
  }) : unified = RecordingUnifiedScanService(
         selectionKind: selectionKind,
         requestState: requestState,
       ) {
    request.installChannel();
    app = AppController(
      signer,
      displayLookupClient: displayLookup,
      connections: connections,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      vaultService: vault,

      accountService: account,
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
  final request = RecordingSharedSpendService();
  final address = RecordingAddressService();
  final requestCamera = RequestCamera();
  final addressCamera = RequestCamera();
  final unifiedCamera = RequestCamera();
  final RecordingUnifiedScanService unified;
  int hiddenFrames = 0;
  Completer<void>? hiddenFrameGate;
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
    await walletSelections.close();
  }
}

void _useFold(WidgetTester tester) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(864, 800)
    ..displayFeatures = const [
      ui.DisplayFeature(
        bounds: Rect.fromLTWH(420, 0, 24, 800),
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
    ];
  addTearDown(tester.view.reset);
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
    'camera intake is independent of the native display reply handler',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      rig.request.onDisplayLookup = () async =>
          throw StateError('Camera fixture must not read display wire data');
      await rig.ready();
      await rig.app.openUnifiedScan();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.unifiedCamera.permissions, 1);
      expect(rig.unified.starts, hasLength(1));
      expect(rig.request.displayLookupCalls, 0);
      expect(rig.displayLookup.reads, isNotEmpty);
    },
  );

  test(
    'scan exit retires the native owner before its presentation ends',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      await rig.app.openUnifiedScan();
      final hidden = Completer<void>();
      rig.hiddenFrameGate = hidden;
      final presentation = Completer<void>();
      var presentationStarted = false;
      final closing = rig.app.closeUnifiedScan(
        afterHidden: () {
          presentationStarted = true;
          return presentation.future;
        },
      );
      await _flush();
      expect(rig.unified.cancellations, hasLength(1));
      expect(presentationStarted, isFalse);
      hidden.complete();
      await _flush();
      try {
        expect(presentationStarted, isTrue);
        expect(rig.unified.cancelledHidden, hasLength(1));
        expect(rig.app.unified.hasOwner, isFalse);
        expect(rig.app.stage, AppStage.unifiedScan);
      } finally {
        presentation.complete();
        await closing;
      }
      expect(rig.app.stage, AppStage.shell);
    },
  );

  test('failed native close never waits for scan exit presentation', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    rig.unified.cancelFailure = const NativeFailure('vault_storage');
    var called = false;
    await rig.app.closeUnifiedScan(
      afterHidden: () async {
        called = true;
      },
    );
    expect(called, isFalse);
    expect(rig.app.stage, AppStage.storageBlocked);
  });

  for (final selected in [false, true]) {
    testWidgets(
      '${selected ? 'request' : 'unified'} close navigates after a cancelled presentation future',
      (tester) async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        await rig.ready();
        if (selected) {
          await rig.app.openRequestReview();
        } else {
          await rig.app.openUnifiedScan();
        }
        var retiredBeforeHook = false;
        final closing = selected
            ? rig.app.closeRequestReview(
                afterHidden: () {
                  retiredBeforeHook = !rig.app.requests.hasOwner;
                  return Future<void>.error(TickerCanceled());
                },
              )
            : rig.app.closeUnifiedScan(
                afterHidden: () {
                  retiredBeforeHook = !rig.app.unified.hasOwner;
                  return Future<void>.error(TickerCanceled());
                },
              );
        await tester.pump();
        await closing;
        expect(retiredBeforeHook, isTrue);
        expect(rig.app.stage, AppStage.shell);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${selected ? 'request' : 'unified'} close bounds a non-completing presentation after native hidden ACK',
      (tester) async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        await rig.ready();
        if (selected) {
          await rig.app.openRequestReview();
        } else {
          await rig.app.openUnifiedScan();
        }
        final hidden = Completer<void>();
        rig.hiddenFrameGate = hidden;
        final presentation = Completer<void>();
        var started = false;
        var done = false;
        Future<void> afterHidden() {
          started = true;
          return presentation.future;
        }

        final closing =
            (selected
                    ? rig.app.closeRequestReview(afterHidden: afterHidden)
                    : rig.app.closeUnifiedScan(afterHidden: afterHidden))
                .then((_) => done = true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(started, isFalse);
        expect(done, isFalse);
        hidden.complete();
        await tester.pump();
        try {
          expect(started, isTrue);
          expect(
            selected ? rig.app.requests.hasOwner : rig.app.unified.hasOwner,
            isFalse,
          );
          if (selected) {
            expect(rig.request.terminated, hasLength(1));
            expect(rig.hiddenFrames, 1);
          } else {
            expect(rig.unified.cancellations, hasLength(1));
            expect(rig.unified.cancelledHidden, hasLength(1));
          }
          await tester.pump(const Duration(milliseconds: 439));
          expect(done, isFalse);
          expect(
            rig.app.stage,
            selected ? AppStage.requestReview : AppStage.unifiedScan,
          );
          await tester.pump(const Duration(milliseconds: 1));
          expect(done, isTrue);
          expect(rig.app.stage, AppStage.shell);
        } finally {
          presentation.complete();
          await closing;
        }
      },
    );
  }

  test('late scan presentation exit cannot undo background locking', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    final presentation = Completer<void>();
    final closing = rig.app.closeUnifiedScan(
      afterHidden: () => presentation.future,
    );
    await _flush();
    expect(rig.app.stage, AppStage.unifiedScan);
    expect(rig.app.unified.hasOwner, isFalse);
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.walletSelections.retire(1);
    await _flush();
    presentation.complete();
    await closing;
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.app.stage, isNot(AppStage.shell));
  });

  for (final retired in [false, true]) {
    test(
      'camera prompt pause retains only a live native selection retired=$retired',
      () async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        await rig.ready();
        final permission = Completer<bool>();
        rig.unifiedCamera.onPermission = () => permission.future;
        final opening = rig.app.openUnifiedScan();
        await _flush();
        expect(rig.app.unified.phase, UnifiedScanPhase.permission);
        await _armNativePermissionTicket();
        addTearDown(
          PlatformPrivacyEventClient.instance.endCameraPermissionRequest,
        );
        rig.app.onLifecycle(AppLifecycleState.inactive);
        rig.app.onLifecycle(AppLifecycleState.paused);
        if (retired) rig.walletSelections.retire(1);
        await _flush();
        expect(rig.unified.starts, isEmpty);
        if (retired) {
          expect(rig.app.hasLockedVault, isFalse);
          expect(rig.app.hasViewingContext, isFalse);
          permission.complete(true);
          await opening;
          expect(rig.unified.starts, isEmpty);
        } else {
          expect(rig.app.walletEntryState, WalletEntryState.opened);
          expect(rig.app.hasLockedVault, isTrue);
          expect(rig.app.stage, AppStage.unifiedScan);
          permission.complete(true);
          await _flush();
          expect(rig.unified.starts, isEmpty);
          rig.app.onLifecycle(AppLifecycleState.resumed);
          await opening;
          expect(rig.unified.starts, hasLength(1));
          expect(rig.vault.authenticatedInspections, 1);
        }
      },
    );
  }

  test(
    'detached camera permission cannot preserve wallet or start a late scan',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final permission = Completer<bool>();
      rig.unifiedCamera.onPermission = () => permission.future;
      final opening = rig.app.openUnifiedScan();
      await _flush();
      rig.app.onLifecycle(AppLifecycleState.detached);
      rig.walletSelections.retire(1);
      permission.complete(true);
      await opening;
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.unified.starts, isEmpty);
    },
  );

  for (final kind in ['request', 'address']) {
    for (final retired in [false, true]) {
      test(
        '$kind permission pause remains subordinate to native retirement=$retired',
        () async {
          final rig = _Rig(selectionKind: 'request');
          rigs.add(rig);
          await rig.ready();
          final permission = Completer<bool>();
          final camera = kind == 'request'
              ? rig.requestCamera
              : rig.addressCamera;
          camera.onPermission = () => permission.future;
          final Future<void> opening;
          if (kind == 'request') {
            opening = rig.app.openRequestReview();
          } else {
            rig.app.openAddressCheck();
            opening = rig.app.addresses.start();
          }
          await _flush();
          await _armNativePermissionTicket();
          addTearDown(
            PlatformPrivacyEventClient.instance.endCameraPermissionRequest,
          );
          rig.app.onLifecycle(AppLifecycleState.inactive);
          rig.app.onLifecycle(AppLifecycleState.paused);
          if (retired) rig.walletSelections.retire(1);
          await _flush();
          final starts = kind == 'request'
              ? rig.request.starts
              : rig.address.starts;
          expect(starts, isEmpty);
          if (retired) {
            expect(rig.app.hasLockedVault, isFalse);
            permission.complete(true);
            await opening;
            expect(starts, isEmpty);
          } else {
            expect(rig.app.hasLockedVault, isTrue);
            permission.complete(true);
            await _flush();
            expect(starts, isEmpty);
            rig.app.onLifecycle(AppLifecycleState.resumed);
            await opening;
            expect(starts, hasLength(1));
          }
        },
      );
    }
  }

  for (final purpose in UnifiedScanPurpose.values) {
    test(
      'Home entry passes immutable native purpose ${purpose.name}',
      () async {
        final rig = _Rig(
          selectionKind: purpose == UnifiedScanPurpose.address
              ? 'address'
              : 'request',
        );
        rigs.add(rig);
        await rig.ready();
        await rig.app.openUnifiedScan(purpose: purpose);
        expect(rig.unified.purposes, [purpose]);
        expect(rig.app.stage, AppStage.unifiedScan);
        expect(rig.request.starts, isEmpty);
        await rig.app.closeUnifiedScan();
      },
    );
  }

  test(
    'request and address intake preserve unrelated recovery notices',
    () async {
      for (final purpose in UnifiedScanPurpose.values) {
        final rig = _Rig(
          selectionKind: purpose == UnifiedScanPurpose.address
              ? 'address'
              : 'request',
        );
        rigs.add(rig);
        await rig.ready();
        rig.app.recoveryMessage = AppMessage.setupExpired;
        await rig.app.openUnifiedScan(purpose: purpose);
        expect(rig.app.recoveryMessage, AppMessage.setupExpired);
        expect(rig.unified.starts, hasLength(1));
      }
    },
  );

  void prepareReceive(_Rig rig) {
    rig.account.onReceiveAddressReveal = () async => receiveDisplayFixture({
      'ok': true,
      'kind': 'receiveAddress',
      'quantumSafe': postQuantumHalfFixture(),
      'network': kSignerNetwork,
      'address': '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'q' * 76}',
      'frameSize': 21,
    });
  }

  testWidgets(
    'Check an address keeps My address concealed until the scanner covers it',
    (tester) async {
      final rig = _Rig(selectionKind: 'address');
      rigs.add(rig);
      await rig.ready();
      prepareReceive(rig);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.keplr.vizor.vault/native'),
        (call) async {
          if (call.method != 'beginQrPresentation' &&
              call.method != 'endQrPresentation') {
            return null;
          }
          return {
            'version': 1,
            'id': (call.arguments as Map)['id'],
            'status': call.method == 'beginQrPresentation' ? 'active' : 'ended',
          };
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(
            controller: rig.app,
            cameraBuilder: (handle, _) => _StableCameraProbe(handle: handle),
          ),
        ),
      );
      rig.app.openReceiveAddress();
      await tester.pumpAndSettle();
      final display = rig.app.accountDisplay!;
      final receive = find.byType(ReceiveAddressScreen);
      final check = vaultControl(VaultSemanticIds.homeCheckReceiveAddress);
      final qr = vaultControl(VaultSemanticIds.receiveAddressQr);
      final plate = find.byKey(const ValueKey('qr-plate-square'));
      expect(qr, findsOneWidget);
      final plateRect = tester.getRect(plate);
      final stages = <AppStage>[];
      void record() => stages.add(rig.app.stage);
      rig.app.addListener(record);
      final hidden = rig.hiddenFrameGate = Completer<void>();
      final cancel = Completer<void>();
      rig.account.onCancel = () => cancel.future;
      await tester.tap(check);
      await tester.pump();
      expect(display.isClosed, isTrue);
      expect(rig.account.cancellations, isEmpty);
      expect(rig.hiddenFrames, 1);
      hidden.complete();
      await tester.pump();
      expect(rig.account.cancellations, rig.account.receiveAddressReveals);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 60));
        expect(rig.app.stage, AppStage.accountReveal);
        expect(find.byType(HomeScreen), findsNothing);
        expect(receive, findsOneWidget);
        expect(tester.getRect(plate), plateRect);
        expect(qr, findsNothing);
        expect(
          vaultControl(VaultSemanticIds.receiveAddressValue),
          findsNothing,
        );
        expect(find.text(ScreenCopy.showMyAddress), findsNothing);
        expect(find.text(ScreenCopy.addressCannotBeShown), findsNothing);
        expect(check.hitTestable(), findsNothing);
        expect(find.text(ScreenCopy.done).hitTestable(), findsNothing);
        expect(rig.unifiedCamera.permissions, 0);
        expect(rig.unified.starts, isEmpty);
      }
      cancel.complete();
      await tester.pump();
      await tester.pump();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.unified.purposes, [UnifiedScanPurpose.address]);
      expect(rig.unifiedCamera.permissions, 1);
      for (var i = 0; i < 10; i++) {
        expect(find.byType(UnifiedScanScreen), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);
        expect(tester.getRect(plate), plateRect);
        expect(qr, findsNothing);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 100));
      expect(receive, findsNothing);
      expect(find.byType(_StableCameraProbe), findsOneWidget);
      expect(stages.toSet(), {AppStage.accountReveal, AppStage.unifiedScan});
      rig.app.removeListener(record);
      await rig.app.closeUnifiedScan();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('native scan refusal after My address releases both owners', () async {
    final rig = _Rig(selectionKind: 'address');
    rigs.add(rig);
    await rig.ready();
    prepareReceive(rig);
    rig.app.openReceiveAddress();
    await _flush();
    rig.unified.startFailure = const NativeFailure('vault_busy');
    await rig.app.checkFromReceiveAddress();
    expect(rig.account.cancellations, rig.account.receiveAddressReveals);
    expect(rig.unified.purposes, [UnifiedScanPurpose.address]);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.unified.hasOwner, isFalse);
    expect(rig.app.accountDisplay, isNull);
    rig.unified.startFailure = null;
    await rig.app.openUnifiedScan();
    expect(rig.app.stage, AppStage.unifiedScan);
    expect(rig.unified.starts, hasLength(2));
  });

  for (final change in [
    'republish',
    'retire',
    'switch',
    'inactive',
    'resume',
    'background',
    'back',
    'blocked',
    'refused',
    'cleanup failure',
  ]) {
    test('Check address during display close with $change', () async {
      final service = ConnectionFake();
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      final rig = _Rig(selectionKind: 'address', connections: connections);
      rigs.add(rig);
      await rig.ready();
      prepareReceive(rig);
      rig.app.openReceiveAddress();
      await _flush(10);
      expect(rig.app.accountDisplay, isNotNull);
      final before = rig.app.sessionProjection.sessionRevision;
      final epoch = rig.app.walletPresentationEpoch;
      rig.account.onCancel = () async {
        final state = rig.walletSelections.current!;
        switch (change) {
          case 'republish':
            rig.walletSelections.publish(
              selection: state.selection,
              hidden: state.hidden,
              context: state.context,
            );
          case 'retire':
            rig.walletSelections.retire(1);
          case 'switch':
            rig.walletSelections.openBase();
          case 'background':
            rig.app.onLifecycle(AppLifecycleState.paused);
            rig.app.onLifecycle(AppLifecycleState.resumed);
          case 'back':
            unawaited(rig.app.goBack());
          case 'blocked':
            service.result = const ConnectionObservation(
              support: ConnectionSupport.observed,
              airplaneMode: ConnectionSetting.off,
              wifi: ConnectionSetting.on,
              bluetooth: ConnectionSetting.off,
              locationServices: ConnectionSetting.off,
              usbDebugging: UsbDebuggingSetting.unknown,
            );
            await connections.refresh();
            expect(rig.app.homeConnectionBlocked, isTrue);
            service.result = quietConnections;
            await connections.refresh();
          case 'refused':
            rig.app.unified.onLifecycle(AppLifecycleState.inactive);
          case 'cleanup failure':
            throw const NativeFailure('vault_storage');
          case 'inactive':
          case 'resume':
            rig.app.setActive(false);
            if (change == 'resume') rig.app.setActive(true);
        }
      };
      await rig.app.checkFromReceiveAddress();
      expect(rig.account.cancellations, hasLength(1));
      if (change == 'republish') {
        expect(rig.app.sessionProjection.sessionRevision, greaterThan(before));
        expect(rig.app.walletPresentationEpoch, epoch);
        expect(rig.unified.purposes, [UnifiedScanPurpose.address]);
        expect(rig.app.stage, AppStage.unifiedScan);
      } else {
        if (change == 'retire') {
          expect(rig.app.walletPresentationEpoch, greaterThan(epoch));
        }
        expect(rig.unifiedCamera.permissions, 0);
        expect(rig.unified.starts, isEmpty);
        expect(rig.app.accountDisplay, isNull);
        expect(rig.app.accountBusy, isFalse);
        expect(rig.app.leavingReceiveAddressForScan, isFalse);
        if (change == 'retire') {
          expect(rig.app.stage, isNot(AppStage.accountReveal));
        } else {
          expect(
            rig.app.stage,
            change == 'cleanup failure'
                ? AppStage.storageBlocked
                : AppStage.shell,
          );
        }
      }
    });
  }

  for (final purpose in UnifiedScanPurpose.values) {
    testWidgets('Home tile dispatches ${purpose.name} purpose', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final rig = _Rig(selectionKind: 'address');
      if (purpose == UnifiedScanPurpose.address) {
        rig.account.onReceiveAddressReveal = () async =>
            throw const NativeFailure('vault_busy');
      }
      rigs.add(rig);
      await rig.ready();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(
            controller: rig.app,
            cameraBuilder: (handle, _) => _StableCameraProbe(handle: handle),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final control = vaultControl(
        purpose == UnifiedScanPurpose.address
            ? VaultSemanticIds.homeShowMyAddress
            : VaultSemanticIds.actionScanRequest,
      );
      await tester.ensureVisible(control);
      await tester.tap(control);
      if (purpose == UnifiedScanPurpose.address) {
        await tester.pumpAndSettle();
        await tester.tap(
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        );
      }
      await tester.pump();
      expect(rig.unified.purposes, [purpose]);
      expect(rig.request.starts, isEmpty);
      await tester.runAsync(rig.app.closeUnifiedScan);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('address-purpose request selection cannot prepare or publish a signing route', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan(purpose: UnifiedScanPurpose.address);
    final id = rig.unified.starts.single;
    rig.unified.emitCandidate();
    await _flush(20);
    expect(rig.app.requests.phase, RequestPhase.idle);
    expect(rig.app.requests.hasOwner, isFalse);
    expect(rig.request.starts, isEmpty);
    expect(rig.request.approvals, isEmpty);
    expect(
      controllerMessageText(rig.app.unified.terminalFailure!.message),
      'This is a signing request. Use Scan request on Home.',
    );
    expect(rig.unified.selections, isEmpty);
    expect(rig.unified.cancellations, [id]);
    expect(rig.unified.cancelledHidden, [id]);
    expect(
      rig.app.unified.terminalFailure?.supportCode,
      'scan_purpose_request_not_allowed',
    );
  });

  testWidgets(
    'known purpose guidance omits support while retaining its occurrence',
    (tester) async {
      _useFold(tester);
      final rig = (await tester.runAsync(() async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        await rig.ready();
        await rig.app.openUnifiedScan(purpose: UnifiedScanPurpose.address);
        rig.unified.emitCandidate();
        await _flush(20);
        return rig;
      }))!;
      final occurrence = rig.app.pendingHomeAttention;
      expect(occurrence, isNotNull);
      expect(occurrence!.supportCode, 'scan_purpose_request_not_allowed');
      final message = controllerMessageText(occurrence.controllerMessage!);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home-attention-sheet')),
        findsOneWidget,
      );
      expect(find.text('Notice'), findsOneWidget);
      expect(tester.getRect(find.text(message)).right, lessThanOrEqualTo(420));
      expect(find.text(message), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
      expect(rig.request.starts, isEmpty);
      expect(rig.request.approvals, isEmpty);
      expect(rig.app.pendingHomeAttention?.occurrence, occurrence.occurrence);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(rig.app.pendingHomeAttention, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
    'early direct progress before selection receipt closes to Home notice',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final phases = <UnifiedScanPhase>[];
      rig.app.unified.addListener(() {
        final phase = rig.app.unified.phase;
        if (phases.isEmpty || phases.last != phase) phases.add(phase);
      });
      rig.unified.selectionReceipt = Completer<void>();
      final opening = rig.app.openUnifiedScan();
      await _flush();
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await _flush();
      expect(rig.unified.selections, hasLength(1));
      rig.request.emitProgress(id, uniqueFragments: 2, expectedFragments: 9);
      rig.unified.selectionReceipt!.complete();
      await opening;
      await _flush(10);

      expect(rig.app.stage, AppStage.shell);
      expect(
        rig.app.unifiedScanFailureNotice?.message,
        UnifiedScanController.failureMessage,
      );
      expect(
        rig.app.unifiedScanFailureNotice?.supportCode,
        'unified_scan_unavailable',
      );
      expect(rig.app.requests.phase, RequestPhase.idle);
      expect(
        phases,
        containsAllInOrder([
          UnifiedScanPhase.candidate,
          UnifiedScanPhase.adopting,
          UnifiedScanPhase.closing,
          UnifiedScanPhase.idle,
        ]),
      );
    },
  );

  test(
    'early direct scanReady before selection receipt closes to Home notice',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final phases = <UnifiedScanPhase>[];
      rig.app.unified.addListener(() {
        final phase = rig.app.unified.phase;
        if (phases.isEmpty || phases.last != phase) phases.add(phase);
      });
      rig.unified.selectionReceipt = Completer<void>();
      final opening = rig.app.openUnifiedScan();
      await _flush();
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await _flush();
      expect(rig.unified.selections, hasLength(1));
      rig.request.emitScanReady(id);
      rig.unified.selectionReceipt!.complete();
      await opening;
      await _flush(10);

      expect(rig.app.stage, AppStage.shell);
      expect(
        rig.app.unifiedScanFailureNotice?.message,
        UnifiedScanController.failureMessage,
      );
      expect(
        rig.app.unifiedScanFailureNotice?.supportCode,
        'unified_scan_unavailable',
      );
      expect(rig.app.requests.phase, RequestPhase.idle);
      expect(
        phases,
        containsAllInOrder([
          UnifiedScanPhase.candidate,
          UnifiedScanPhase.adopting,
          UnifiedScanPhase.closing,
          UnifiedScanPhase.idle,
        ]),
      );
    },
  );

  test('scanReady delivered through selected mailbox reaches review without direct event', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    rig.unified.selectionReceipt = Completer<void>();
    final opening = rig.app.openUnifiedScan();
    await _flush();
    rig.unified.emitCandidate();
    await _flush();
    expect(rig.unified.selections, hasLength(1));

    rig.unified.selectionReceipt!.complete();
    await opening;
    await _flush(10);
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.phase, RequestPhase.scanning);

    rig.unified
      ..selectedPhase = 'scanReady'
      ..selectedRevision = 2
      ..selectedUniqueFragments = 1
      ..emitSelectedHint();
    await _flush(10);

    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.phase, RequestPhase.reviewing);
    expect(rig.app.unifiedScanFailureNotice, isNull);
    expect(rig.app.unified.terminalFailure, isNull);
    expect(rig.request.terminated, isEmpty);
  });

  testWidgets('partial request transfer keeps one camera widget identity', (
    tester,
  ) async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    _StableCameraProbe.reset();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(
          controller: rig.app,
          cameraBuilder: (handle, _) => _StableCameraProbe(handle: handle),
        ),
      ),
    );
    final opening = rig.app.openUnifiedScan();
    await tester.pump();
    await opening;
    await tester.pump();
    expect(_StableCameraProbe.initializations, 0);
    expect(
      find.byKey(const ValueKey('scan-entry-camera-placeholder')),
      findsOneWidget,
    );
    // The simultaneous entry fade keeps the camera concealed until the 220 ms boundary.
    await tester.pump(const Duration(milliseconds: 219));
    await tester.pump();
    expect(_StableCameraProbe.initializations, 0);
    await tester.pump(const Duration(milliseconds: 2));
    await tester.pump();
    expect(_StableCameraProbe.initializations, 1);
    expect(_StableCameraProbe.disposals, 0);
    expect(_StableCameraProbe.handles.last, rig.unified.session.handle);

    // A slow handoff can paint both intermediate phases before selection.
    rig.unified.adoptReply = Completer<UnifiedScanSelection>();
    rig.unified.selectionReceipt = Completer<void>();
    rig.unified.emitCandidate();
    await tester.pump();
    expect(rig.app.unified.phase, UnifiedScanPhase.candidate);
    expect(find.byType(ScanProgressBar), findsNothing);
    rig.unified.adoptReply!.complete(rig.unified.selected);
    await tester.pump();
    expect(rig.app.unified.phase, UnifiedScanPhase.adopting);
    expect(find.byType(ScanProgressBar), findsNothing);
    rig.unified.selectionReceipt!.complete();
    await tester.pump();
    await tester.pump();
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.phase, RequestPhase.scanning);
    expect(_StableCameraProbe.initializations, 1);
    expect(_StableCameraProbe.disposals, 0);
    expect(
      _StableCameraProbe.handles.last,
      rig.unified.selected.selectedHandle,
    );

    Future<void> expectProgress(int received) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final paint = tester.widget<CustomPaint>(
        find.byKey(const ValueKey('scan-card-progress')),
      );
      expect(
        (paint.painter! as ScanProgressBarPainter).progress,
        closeTo(received / 9, .001),
      );
      expect(
        find.text(ScreenCopy.receivingRequest((received * 100) ~/ 9)),
        findsOneWidget,
      );
    }

    await expectProgress(1);
    rig.request.emitProgress(
      rig.unified.session.id,
      uniqueFragments: 3,
      expectedFragments: 9,
    );
    await expectProgress(3);
    await rig.app.closeRequestReview();
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<_Rig> openPendingRequest() async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    rig.unified.emitCandidate();
    await _flush();
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.phase, RequestPhase.scanning);
    expect(rig.app.requests.presentationPending, isTrue);
    return rig;
  }

  test('transient cover preserves the pending multipart request', () async {
    final rig = await openPendingRequest();
    final id = rig.unified.session.id;
    final requests = rig.app.requests;
    rig.request.emitProgress(id, uniqueFragments: 3, expectedFragments: 9);
    await _flush();
    expect(requests.uniqueFragments, 3);

    rig.app.onLifecycle(AppLifecycleState.inactive);
    await _flush();
    expect(requests.operationId, id);
    expect(requests.presentationPending, isTrue);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _flush();

    expect(rig.app.stage, AppStage.requestReview);
    expect(requests.phase, RequestPhase.scanning);
    expect(requests.presentationPending, isTrue);
    expect(requests.operationId, id);
    expect(requests.scanHandle, rig.unified.selected.selectedHandle);
    expect(requests.uniqueFragments, 3);
    expect(requests.expectedFragments, 9);
    expect(requests.message, isNull);
    expect(requests.responseFailureCode, isNull);
    expect(rig.request.cancellations, isEmpty);
    expect(rig.request.terminated, isEmpty);
    expect(rig.request.starts, isEmpty);
    expect(rig.unified.starts, hasLength(1));
  });

  test('background terminates the pending multipart request', () async {
    final rig = await openPendingRequest();
    final id = rig.unified.session.id;
    rig.app.onLifecycle(AppLifecycleState.inactive);
    rig.app.onLifecycle(AppLifecycleState.paused);
    await _flush();
    expect(rig.request.terminated, [id]);
    expect(rig.app.requests.hasOwner, isFalse);

    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _flush();
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.requests.phase, RequestPhase.idle);
    expect(rig.app.requests.scanHandle, isNull);
    expect(rig.request.starts, isEmpty);
    expect(rig.unified.starts, hasLength(1));
  });

  testWidgets(
    'pending scan survives transient cover until native revocation closes the request',
    (tester) async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      final opening = rig.app.openUnifiedScan();
      await tester.pump();
      await opening;
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await tester.pump();
      await tester.pump();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.presentationPending, isTrue);

      rig.app.onLifecycle(AppLifecycleState.inactive);
      await tester.pump();
      await tester.pump();
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();

      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.phase, RequestPhase.scanning);
      expect(rig.app.requests.operationId, id);
      expect(rig.request.cancellations, isEmpty);
      rig.request.emitRevoked(id);
      await tester.pump();
      await tester.pump();
      expect(rig.app.requests.phase, RequestPhase.idle);
      expect(
        controllerMessageText(rig.app.requests.message!),
        'Request closed. Start a new scan when you are ready.',
      );
      expect(rig.app.requests.responseFailureCode, isNull);
      expect(rig.request.cancellations, [id]);
      expect(rig.request.terminated, isEmpty);
      expect(rig.request.starts, isEmpty);
      expect(rig.unified.starts, hasLength(1));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pump();
      expect(find.text('Request closed'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Details for support'), findsNothing);
      expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
      expect(find.text('Code: inactive'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'post-commit selected read failure closes visibly with bounded diagnostic',
    (tester) async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      rig.unified.selectionReceipt = Completer<void>();
      final opening = rig.app.openUnifiedScan();
      await tester.pump();
      await opening;
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await tester.pump();
      await tester.pump();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.app.requests.phase, RequestPhase.idle);

      final diagnostic = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'signing-admission',
        'reason': 'inactive',
        'nativeStatus': 5,
      });
      rig.unified.selectedReadFailure = NativeFailure(
        'invalid_selected_scan_state',
        diagnostic: diagnostic,
      );
      rig.unified.selectionReceipt!.complete();
      await tester.pump();
      await tester.pump();

      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.phase, RequestPhase.idle);
      expect(
        controllerMessageText(rig.app.requests.message!),
        'The request could not be verified. Try scanning again.',
      );
      expect(
        rig.app.requests.responseFailureCode,
        'invalid_selected_scan_state',
      );
      expect(rig.app.requests.supportDiagnostic, same(diagnostic));
      expect(rig.request.terminated, [id]);
      expect(rig.request.cancellations, isEmpty);
      expect(rig.request.starts, isEmpty);
      expect(rig.unified.starts, hasLength(1));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pump();
      expect(find.text("Couldn't verify this request"), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Details for support'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(find.text('Code: invalid_selected_scan_state'), findsOneWidget);
      expect(find.text('Signing phase: signing-admission'), findsOneWidget);
      expect(find.text('Failure reason: inactive'), findsOneWidget);
      expect(find.text('Native status: 5'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final lateStatus in ['absent', 'error']) {
    test(
      'direct ready fences an in-flight selected $lateStatus return',
      () async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        await rig.ready();
        await rig.app.openUnifiedScan();
        final id = rig.unified.session.id;
        rig.unified.emitCandidate();
        await _flush();
        expect(rig.app.requests.phase, RequestPhase.scanning);

        rig.unified
          ..selectedReadGate = Completer<void>()
          ..selectedRevision = 2
          ..selectedStatus = lateStatus
          ..selectedPhase = 'error'
          ..emitSelectedHint();
        await _flush();
        expect(rig.unified.selectedReadsInFlight, 1);

        // Hold review publication while the stale selected read returns.
        rig.hiddenFrameGate = Completer<void>();
        rig.request.emitScanReady(id);
        await _flush();
        expect(rig.app.requests.phase, RequestPhase.verifying);

        rig.unified.selectedReadGate!.complete();
        await _flush(10);

        expect(rig.app.requests.phase, RequestPhase.verifying);
        expect(rig.app.requests.hasOwner, isTrue);
        expect(rig.app.requests.message, isNull);
        expect(rig.request.terminated, isEmpty);

        rig.hiddenFrameGate!.complete();
        await _flush(10);
        expect(rig.app.requests.phase, RequestPhase.reviewing);
        expect(rig.request.approvals, isEmpty);
      },
    );
  }

  test('direct ready fences a thrown in-flight selected read', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    final id = rig.unified.session.id;
    rig.unified.emitCandidate();
    await _flush();

    rig.unified
      ..selectedReadGate = Completer<void>()
      ..selectedReadFailure = StateError('late read')
      ..selectedRevision = 2
      ..emitSelectedHint();
    await _flush();
    expect(rig.unified.selectedReadsInFlight, 1);
    rig.hiddenFrameGate = Completer<void>();
    rig.request.emitScanReady(id);
    await _flush();
    expect(rig.app.requests.phase, RequestPhase.verifying);

    rig.unified.selectedReadGate!.complete();
    await _flush(10);

    expect(rig.app.requests.phase, RequestPhase.verifying);
    expect(rig.app.requests.hasOwner, isTrue);
    expect(rig.app.requests.message, isNull);
    expect(rig.app.requests.responseFailureCode, isNull);
    expect(rig.request.terminated, isEmpty);

    rig.hiddenFrameGate!.complete();
    await _flush(10);
    expect(rig.app.requests.phase, RequestPhase.reviewing);
    expect(rig.request.approvals, isEmpty);
  });

  test('direct ready fences a thrown in-flight selected consume', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    final id = rig.unified.session.id;
    rig.unified.emitCandidate();
    await _flush();

    rig.unified
      ..selectedPhase = 'scanReady'
      ..selectedRevision = 2
      ..selectedConsumeGate = Completer<void>()
      ..selectedConsumeFailure = StateError('late consume')
      ..emitSelectedHint();
    await _flush();
    expect(rig.unified.selectedConsumesInFlight, 1);
    expect(rig.app.requests.phase, RequestPhase.scanning);
    rig.hiddenFrameGate = Completer<void>();
    rig.request.emitScanReady(id);
    await _flush();
    expect(rig.app.requests.phase, RequestPhase.verifying);

    rig.unified.selectedConsumeGate!.complete();
    await _flush(10);

    expect(rig.app.requests.phase, RequestPhase.verifying);
    expect(rig.app.requests.hasOwner, isTrue);
    expect(rig.app.requests.message, isNull);
    expect(rig.app.requests.responseFailureCode, isNull);
    expect(rig.request.terminated, isEmpty);

    rig.hiddenFrameGate!.complete();
    await _flush(10);
    expect(rig.app.requests.phase, RequestPhase.reviewing);
    expect(rig.request.approvals, isEmpty);
  });

  test('newer direct progress fences an in-flight stale snapshot', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    final id = rig.unified.session.id;
    rig.unified.emitCandidate();
    await _flush();
    expect(rig.app.requests.uniqueFragments, 1);

    rig.unified
      ..selectedReadGate = Completer<void>()
      ..selectedRevision = 2
      ..selectedStatus = 'snapshot'
      ..selectedPhase = 'scanning'
      ..selectedUniqueFragments = 1
      ..emitSelectedHint();
    await _flush();
    expect(rig.unified.selectedReadsInFlight, 1);

    rig.request.emitProgress(id, uniqueFragments: 3, expectedFragments: 9);
    await _flush();
    expect(rig.app.requests.uniqueFragments, 3);

    rig.unified.selectedReadGate!.complete();
    await _flush(10);

    expect(rig.app.requests.phase, RequestPhase.scanning);
    expect(rig.app.requests.hasOwner, isTrue);
    expect(rig.app.requests.uniqueFragments, 3);
    expect(rig.app.requests.message, isNull);
    expect(rig.request.terminated, isEmpty);
  });

  test('current selected error while still scanning fails closed', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    final id = rig.unified.session.id;
    rig.unified.emitCandidate();
    await _flush();
    expect(rig.app.requests.phase, RequestPhase.scanning);

    rig.unified
      ..selectedReadGate = Completer<void>()
      ..selectedRevision = 2
      ..selectedPhase = 'error'
      ..selectedCode = 'denied'
      ..emitSelectedHint();
    await _flush();
    expect(rig.unified.selectedReadsInFlight, 1);
    rig.unified.selectedReadGate!.complete();
    await _flush(10);

    expect(rig.app.requests.phase, RequestPhase.idle);
    expect(rig.app.requests.hasOwner, isFalse);
    expect(rig.app.requests.responseFailureCode, 'denied');
    expect(rig.request.terminated, [id]);
  });

  for (final terminal in <({String name, String phase, String code})>[
    (name: 'denied', phase: 'error', code: 'denied'),
    (name: 'expired', phase: 'error', code: 'expired'),
    (name: 'revoked', phase: 'revoked', code: 'cancelled'),
  ]) {
    for (final consumeFailure in <({String name, NativeFailure failure})>[
      (
        name: 'native failure',
        failure: const NativeFailure('selected_consume_failed'),
      ),
      (
        name: 'malformed reply',
        failure: const NativeFailure('invalid_selected_scan_consume'),
      ),
    ]) {
      test(
        'current ${terminal.name} stays primary after consume ${consumeFailure.name}',
        () async {
          final rig = _Rig(selectionKind: 'request');
          rigs.add(rig);
          await rig.ready();
          await rig.app.openUnifiedScan();
          final id = rig.unified.session.id;
          rig.unified.emitCandidate();
          await _flush();

          rig.unified
            ..selectedPhase = terminal.phase
            ..selectedCode = terminal.code
            ..selectedRevision = 2
            ..selectedConsumeFailure = consumeFailure.failure
            ..emitSelectedHint();
          await _flush(10);

          expect(rig.app.requests.phase, RequestPhase.idle);
          expect(rig.app.requests.hasOwner, isFalse);
          expect(rig.app.requests.responseFailureCode, terminal.code);
          expect(rig.request.terminated, [id]);

          rig.unified.emitSelectedHint(3);
          await _flush();
          expect(rig.request.terminated, [id]);
        },
      );
    }
  }

  test('selected consume failure keeps cleanup fault primary', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    await rig.app.openUnifiedScan();
    final id = rig.unified.session.id;
    rig.unified.emitCandidate();
    await _flush();
    rig.request.onTerminate = (_) async => throw StateError('cleanup failed');

    rig.unified
      ..selectedPhase = 'error'
      ..selectedCode = 'denied'
      ..selectedRevision = 2
      ..selectedConsumeFailure = const NativeFailure(
        'invalid_selected_scan_consume',
      )
      ..emitSelectedHint();
    await _flush(10);

    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.unifiedScanFailureNotice, isNull);
    expect(rig.app.unified.terminalFailure, isNull);
    expect(rig.app.requests.message, SharedRequestController.cleanupMessage);
    expect(rig.request.terminated, [id]);
  });

  test(
    'newer progress during post-commit read resumes through existing hint',
    () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      rig.unified.selectionReceipt = Completer<void>();
      await rig.app.openUnifiedScan();
      final id = rig.unified.session.id;
      rig.unified.emitCandidate();
      await _flush();
      expect(rig.app.stage, AppStage.unifiedScan);
      expect(rig.app.requests.phase, RequestPhase.idle);

      rig.unified
        ..selectedReadGate = Completer<void>()
        ..selectedRevision = 2
        ..selectedUniqueFragments = 1;
      rig.unified.selectionReceipt!.complete();
      await _flush();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.phase, RequestPhase.scanning);
      expect(rig.unified.selectedReadsInFlight, 1);

      rig.request.emitProgress(id, uniqueFragments: 3, expectedFragments: 9);
      await _flush();
      expect(rig.app.requests.uniqueFragments, 3);
      rig.unified.selectedReadGate!.complete();
      await _flush(10);

      expect(rig.app.requests.phase, RequestPhase.scanning);
      expect(rig.app.requests.hasOwner, isTrue);
      expect(rig.app.requests.message, isNull);
      expect(rig.app.unifiedScanFailureNotice, isNull);
      expect(rig.app.unified.terminalFailure, isNull);
      expect(rig.request.terminated, isEmpty);

      rig.hiddenFrameGate = Completer<void>();
      rig.unified
        ..selectedPhase = 'scanReady'
        ..selectedRevision = 3
        ..selectedUniqueFragments = 3
        ..emitSelectedHint(3);
      await _flush(10);
      expect(rig.app.requests.phase, RequestPhase.verifying);
      rig.hiddenFrameGate!.complete();
      await _flush(10);

      expect(rig.app.requests.phase, RequestPhase.reviewing);
      expect(rig.request.starts, isEmpty);
      expect(rig.requestCamera.permissions, 0);
      expect(rig.unified.starts, hasLength(1));
      expect(rig.request.terminated, isEmpty);
      expect(rig.request.approvals, isEmpty);
    },
  );

  testWidgets(
    'Scan again accepts Quantum-Safe signing after an unreadable selected scan',
    (tester) async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      final native = CredentialOperationActor();
      final credentials = CredentialRouteController(
        native,
        contextFor: rig.app.credentialContext,
      );
      addTearDown(native.dispose);
      addTearDown(credentials.dispose);
      rig.request.onFinish = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: _PinSigningRunner(native, credentials),
      ).finish;

      await rig.ready();
      await rig.app.openUnifiedScan();
      rig.unified.emitCandidate();
      await tester.pump();
      final first = rig.unified.session.id;
      rig.request.emitProgress(first, uniqueFragments: 3, expectedFragments: 9);
      rig.request.emitError(first, 'invalid_input');
      await tester.pump();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.phase, RequestPhase.idle);
      expect(rig.app.requests.hasOwner, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(
            controller: rig.app,
            cameraBuilder: (handle, _) => _StableCameraProbe(handle: handle),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.unreadableQrRefusal), findsOneWidget);
      await tester.tap(find.text(ScreenCopy.scanAgain));
      await tester.pump();
      final second = rig.request.starts.single;
      expect(second, isNot(first));
      expect(rig.app.stage, AppStage.requestReview);
      rig.request.roundReviewOverride = coinRoundCapture('send')
        ..['operation_id'] = second;
      rig.request.emitScanReady(second);
      await tester.pump();
      await rig.request.emitReview(second);
      await tester.pumpAndSettle();
      expect(rig.app.requests.phase, RequestPhase.reviewing);
      expect(find.text(ScreenCopy.sendFromPostQuantumFunds), findsOneWidget);

      final approval = rig.app.requests.approve();
      await tester.pump();
      expect(credentials.frame?.context.flow, CredentialFlow.signing);
      await credentials.submit(
        SecretPayload.pin(Uint8List.fromList([49, 50, 51, 52, 53, 54])),
      );
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      await approval;
      expect(native.comparisons, 1);
      expect(native.terminal.outcome, CredentialOutcome.completed);
      expect(
        rig.app.requests.phase,
        RequestPhase.responded,
        reason: rig.app.requests.responseFailureCode,
      );
      expect(rig.request.cancelledReviews, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  test('request retry reuses the permission lease exactly once', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    rig.requestCamera.onPermission = () async => throw StateError('camera');
    await rig.app.openRequestReview();
    expect(rig.app.requests.canStart, isTrue);
    final permission = Completer<bool>();
    rig.requestCamera.onPermission = () => permission.future;
    final retry = rig.app.retryRequestScan;
    final starting = retry();
    await retry();
    expect(rig.requestCamera.permissions, 2);
    permission.complete(true);
    await starting;
    expect(rig.request.starts, hasLength(1));
    expect(rig.app.requests.phase, RequestPhase.scanning);
  });

  for (final conflict in ['lock', 'inactive', 'address scan']) {
    test('request retry refuses $conflict after scan settlement', () async {
      final rig = _Rig(selectionKind: 'request');
      rigs.add(rig);
      await rig.ready();
      await rig.app.openRequestReview();
      rig.request.emitError(rig.request.starts.single, 'invalid_input');
      await _flush();
      expect(rig.app.requests.canStart, isTrue);
      final retry = rig.app.retryRequestScan;
      switch (conflict) {
        case 'lock':
          rig.walletSelections.locked();
          expect(rig.app.hasViewingContext, isFalse);
        case 'inactive':
          rig.app.setActive(false);
        case 'address scan':
          await rig.app.addresses.start();
          expect(rig.app.addresses.hasOwner, isTrue);
      }
      await retry();
      expect(rig.requestCamera.permissions, 1);
      expect(rig.request.starts, hasLength(1));
    });
  }

  test('request retry cannot reopen a closing or replaced review', () async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    rig.requestCamera.onPermission = () async => false;
    await rig.app.openRequestReview();
    final retry = rig.app.retryRequestScan;
    final hidden = Completer<void>();
    final closing = rig.app.closeRequestReview(
      afterHidden: () => hidden.future,
    );
    await _flush();
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.canStart, isTrue);
    await retry();
    expect(rig.requestCamera.permissions, 1);
    hidden.complete();
    await closing;
    await rig.app.openRequestReview();
    expect(rig.app.stage, AppStage.requestReview);
    await retry();
    expect(rig.requestCamera.permissions, 2);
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

  for (final systemBack in [false, true]) {
    testWidgets(
      'expired address check stays in one pane and exits via ${systemBack ? 'Back' : 'Close'}',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        _useFold(tester);
        final native = CredentialOperationActor();
        final privacy = PrivacyCoverController(native, clearInput: () {});
        addTearDown(() async {
          privacy.dispose();
          await native.dispose();
        });
        native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
        final rig = _Rig(selectionKind: 'address');
        rigs.add(rig);
        await rig.ready();
        final verification = Completer<Never>();
        rig.address.onVerify = (_, _) => verification.future;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (_, child) => AppPrivacyHost(
              privacy: privacy,
              lockFailure: false,
              child: child!,
            ),
            home: ProductShell(
              controller: rig.app,
              cameraBuilder: (handle, _) => _StableCameraProbe(handle: handle),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.actionScanRequest));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(rig.app.stage, AppStage.unifiedScan);
        Future<void> checkCover(String label) async {
          privacy.setForeground(false);
          rig.app.onLifecycle(AppLifecycleState.inactive);
          await tester.pump();
          expect(find.text(label), findsOneWidget);
          expect(find.text(label).hitTestable(), findsNothing);
          expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
          expect(find.byType(_StableCameraProbe), findsNothing);
          privacy.setForeground(true);
          rig.app.onLifecycle(AppLifecycleState.resumed);
          await tester.pump();
          await tester.pump();
          await tester.pump();
          expect(privacy.covered, isFalse);
        }

        if (systemBack) {
          await checkCover(ScreenCopy.scanHidden);
          await tester.pump(const Duration(milliseconds: 500));
          expect(find.byType(_StableCameraProbe), findsOneWidget);
        }
        rig.unified.emitCandidate();
        await tester.pump();
        await tester.pump();
        expect(rig.app.stage, AppStage.addressCheck);
        expect(find.byType(_StableCameraProbe), findsNothing);
        expect(
          find.ancestor(
            of: find.text(ScreenCopy.checkingAddress),
            matching: find.byType(VaultTaskFrame),
          ),
          findsOneWidget,
        );
        final cancel = vaultControl(VaultSemanticIds.actionCancel);
        expect(cancel.hitTestable(), findsOneWidget);
        for (final target in [find.text(ScreenCopy.checkingAddress), cancel]) {
          expect(tester.getRect(target).right, lessThanOrEqualTo(420));
        }
        verification.completeError(const NativeFailure('vault_expired'));
        await tester.pumpAndSettle();
        expect(rig.app.addresses.verification, isNull);
        expect(rig.app.addresses.hasOwner, isFalse);
        expect(rig.app.stage, AppStage.addressCheck);
        expect(find.byType(VaultTaskFrame), findsOneWidget);
        final close = vaultControl(VaultSemanticIds.actionPageClose);
        final detail = find.text(
          controllerMessageText(rig.app.addresses.message!),
        );
        if (systemBack) {
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(detail);
        await tester.pumpAndSettle();
        for (final target in [
          find.text(ScreenCopy.addressCheckUnavailable),
          detail,
          close,
        ]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        expect(detail.hitTestable(), findsOneWidget);
        expect(close.hitTestable(), findsOneWidget);
        if (systemBack) {
          await checkCover(ScreenCopy.addressHidden);
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(close);
        }
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.section, AppSection.home);
        expect(rig.address.acknowledgements, [rig.unified.session.id]);
        expect(rig.unified.presentationAcknowledgements, hasLength(1));
      },
    );
  }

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
    expect(rig.app.recoveryMessage, isNull);
  });

  testWidgets('Home Close clears only the completed unified scan notice', (
    tester,
  ) async {
    final rig = _Rig(selectionKind: 'request');
    rigs.add(rig);
    await rig.ready();
    rig.app.recoveryMessage = AppMessage.setupExpired;
    await rig.app.openUnifiedScan();
    rig.emitUnifiedError('native');
    await tester.pump();
    await tester.pump();
    expect(rig.app.unifiedScanFailureNotice, isNotNull);
    expect(rig.app.unified.terminalFailure, isNotNull);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
    expect(find.text('Details for support'), findsOneWidget);

    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();

    expect(rig.app.unifiedScanFailureNotice, isNull);
    expect(rig.app.unified.terminalFailure, isNull);
    expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
    expect(find.text('Details for support'), findsNothing);
    expect(rig.app.recoveryMessage, AppMessage.setupExpired);
    expect(
      find.text('Setup time ran out. Start again in a private space.'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final directFailure in [true, false]) {
    test(
      'privacy revoke then ${directFailure ? 'direct failure' : 'raw event'} closes to the same Home notice',
      () async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        await rig.ready();
        await rig.app.openUnifiedScan();
        rig.hiddenFrameGate = Completer<void>();
        rig.unified.adoptReply = Completer<UnifiedScanSelection>();
        rig.unified.emitCandidate();
        await _flush();

        rig.unified.privacyController.add(rig.unified.session.id);
        await _flush();
        expect(rig.hiddenFrames, 1);

        if (directFailure) {
          rig.unified.adoptReply!.completeError(
            const NativeFailure('resource_limit'),
          );
          await _flush();
          expect(
            rig.app.unified.terminalFailure?.supportCode,
            'resource_limit',
          );
          rig.emitUnifiedError('resource_limit');
        } else {
          rig.emitUnifiedError('resource_limit');
          await _flush();
          expect(
            rig.app.unified.terminalFailure?.supportCode,
            'resource_limit',
          );
          rig.unified.adoptReply!.completeError(
            const NativeFailure('resource_limit'),
          );
        }
        await _flush();
        expect(rig.app.unified.terminalFailure?.supportCode, 'resource_limit');

        rig.hiddenFrameGate!.complete();
        await _flush();

        expect(rig.app.stage, AppStage.shell);
        expect(
          rig.app.unifiedScanFailureNotice?.message,
          SharedRequestController.resourceLimitMessage,
        );
        expect(rig.app.unifiedScanFailureNotice?.supportCode, 'resource_limit');
        expect(rig.app.recoveryMessage, isNull);
        expect(rig.app.requests.hasOwner, isFalse);
        expect(rig.request.starts, isEmpty);
        expect(rig.unified.selections, isEmpty);
        expect(rig.unified.cancellations, hasLength(1));
        expect(rig.unified.cancelledHidden, hasLength(1));
        expect(rig.hiddenFrames, 1);
      },
    );
  }

  for (final lifecycleClose in [false, true]) {
    test(
      '${lifecycleClose ? 'lifecycle' : 'Back'} cleanup ignores cancel privacy and late cancelled failures',
      () async {
        final rig = _Rig(selectionKind: 'request');
        rigs.add(rig);
        await rig.ready();
        await rig.app.openUnifiedScan();
        rig.hiddenFrameGate = Completer<void>();
        rig.unified
          ..adoptReply = Completer<UnifiedScanSelection>()
          ..revokeOnCancel = true;
        rig.unified.emitCandidate();
        await _flush();

        Future<void>? closing;
        if (lifecycleClose) {
          rig.app.onLifecycle(AppLifecycleState.inactive);
          rig.app.onLifecycle(AppLifecycleState.paused);
          rig.walletSelections.retire(1);
        } else {
          closing = rig.app.goBack();
        }
        await _flush();
        expect(rig.hiddenFrames, 1);

        rig.unified.adoptReply!.completeError(const NativeFailure('cancelled'));
        rig.emitUnifiedError('cancelled');
        await _flush();
        expect(rig.app.unified.terminalFailure, isNull);

        rig.hiddenFrameGate!.complete();
        await closing;
        await _flush();

        expect(
          rig.app.stage,
          lifecycleClose ? AppStage.loading : AppStage.shell,
        );
        expect(rig.app.unifiedScanFailureNotice, isNull);
        expect(rig.app.unified.terminalFailure, isNull);
        expect(rig.unified.cancellations, [rig.unified.session.id]);
        expect(rig.unified.cancelledHidden, [rig.unified.session.id]);
        expect(rig.hiddenFrames, 1);
      },
    );
  }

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
      expect(rig.app.recoveryMessage, AppMessage.unifiedScanCleanup);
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
      expect(rig.unified.presentationAcknowledgements, [
        (id: id, handle: 'ef' * 32, selection: 'request'),
      ]);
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
      expect(rig.unified.presentationAcknowledgements, [
        (id: id, handle: 'ef' * 32, selection: 'request'),
      ]);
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
      expect(rig.address.retiring, isEmpty);
      expect(rig.unified.presentationAcknowledgements, [
        (id: id, handle: 'b' * 64, selection: 'address'),
      ]);
      expect(rig.unified.cancellations, isEmpty);
      expect(rig.app.stage, AppStage.shell);
      await rig.app.openUnifiedScan();
      expect(rig.unified.starts, hasLength(2));
    },
  );
}
