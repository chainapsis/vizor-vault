import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/features/home/screens/home_status_content.dart';
import 'package:vizor_vault/features/home/widgets/padlock_preload.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/native/secret_route_client.dart';
import 'package:vizor_vault/core/native/secret_route_contract.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/current_account_display_fixture.dart';
import 'setup_flow_controller_test.dart' show ControlledSetupClient;

class _EntryEvents implements WalletEntryPresentationClient {
  final events = StreamController<WalletEntryPresentation>.broadcast(
    sync: true,
  );
  @override
  Stream<WalletEntryPresentation> get walletEntryPresentations => events.stream;

  _Reply emit(
    int epoch, {
    int revision = 1,
    WalletEntrySurface surface = WalletEntrySurface.home,
  }) {
    final frame = WalletEntryPresentation(
      epoch,
      revision: revision,
      surface: surface,
    );
    final reply = _Reply(frame);
    events.add(frame);
    return reply;
  }
}

class _Reply {
  _Reply(this.frame) {
    frame.rendered.then((value) {
      completed = true;
      surface = value;
    });
  }
  final WalletEntryPresentation frame;
  bool completed = false;
  WalletEntrySurface? surface;
}

class _Names implements AccountDisplayNameClient {
  Future<AccountDisplayName?> Function()? onLoad;
  int loads = 0;
  @override
  Future<AccountDisplayName?> load() async {
    loads++;
    return onLoad == null
        ? AccountDisplayName.fromLocalInput('Public entry fixture')
        : onLoad!();
  }

  @override
  Future<void> save(AccountDisplayName value) async {}
  @override
  Future<void> clear() async {}
}

String _nextSelection({int steps = 1}) {
  final current = WalletSelectionController.latest ?? '0000000000000000';
  final value =
      BigInt.parse(
        [for (var i = 7; i >= 0; i--) current.substring(i * 2, i * 2 + 2)]
            .join(),
        radix: 16,
      ) +
      BigInt.from(steps);
  final hex = value.toRadixString(16).padLeft(16, '0');
  return [for (var i = 7; i >= 0; i--) hex.substring(i * 2, i * 2 + 2)].join();
}

class _SummaryReads {
  _SummaryReads(
    this.session, {
    this.failCapture = false,
    this.failSummary = false,
  });
  final String session;
  final bool failCapture, failSummary;
  int captures = 0;
  int summaries = 0;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformCapabilityClient.channel, (
          call,
        ) async {
          if (call.method == 'walletSelectionSession') {
            captures++;
            if (failCapture) throw PlatformException(code: 'vault_inactive');
            return {'version': 1, 'session': session};
          }
          if (call.method == 'selectedWalletSummary') {
            summaries++;
            if (failSummary) throw PlatformException(code: 'vault_inactive');
            return {'version': 2, 'number': 2, 'count': 3};
          }
          return null;
        });
  }
}

class _Rig {
  _Rig({
    RecoveryClient? recovery,
    bool Function()? presentationBlocked,
    bool Function(SecretRouteTicket)? credentialOwnerIsHidden,
  }) {
    request.installChannel();
    app = AppController(
      signer,
      vaultService: vault,
      networkService: RemovalNetworkService(),
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
      walletSelectionEvents: selections,
      walletEntryEvents: entries,
      passphraseService: passphrase,
      recoveryService: recovery ?? RecordingRecoveryService(),
      phraseService: phrase,
      retirementService: retirement,
      credentialPresentationBlocked: presentationBlocked,
      credentialOwnerIsHidden: credentialOwnerIsHidden,
      accountService: account,
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      addressService: address,
      addressCameraService: RequestCamera(),
    );
  }
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final names = _Names();
  final avatars = MemoryAvatarStore();
  final entries = _EntryEvents();
  final selections = RecordingWalletSelectionEvents();
  final passphrase = PassphraseFake();
  final account = RecordingAccountService();
  final phrase = RecordingPhraseService();
  final retirement = RecordingRetirementService();
  final address = RecordingAddressService();
  final request = RecordingSharedSpendService();
  late final AppController app;
  bool _disposed = false;

  void disposeController() {
    if (_disposed) return;
    _disposed = true;
    app.dispose();
  }

  Future<void> dispose() async {
    disposeController();
    signer.dispose();
    await entries.events.close();
    await selections.close();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
  }
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

Future<void> _paint(WidgetTester tester) async {
  await tester.runAsync(_flush);
  await tester.pump();
  await tester.runAsync(_flush);
  await tester.pump();
  await tester.runAsync(_flush);
}

Widget _host(AppController controller) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: ProductShell(controller: controller),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  _Rig rig() {
    final value = _Rig();
    addTearDown(value.dispose);
    return value;
  }

  void bind(_Rig r, String flow, {String purpose = 'authorize'}) {
    r.app.bindCredentialPresentation(
      CredentialRouteFrame.parse({
        'version': 1,
        'id': 1,
        'generation': 1,
        'revision': 1,
        'flow': flow,
        'purpose': purpose,
        'method': 'pin',
        'actions': ['cancel'],
        'feedback': 'none',
        'remainingMs': 0,
        'vault': null,
        'signing': flow == 'signing' ? {'kind': 'request'} : null,
      })!,
    );
  }

  test('background grace restores Home only after native context readback without a new credential', () async {
    final r = rig();
    await r.app.refreshInventory();
    expect(r.app.stage, AppStage.shell);
    final entries = r.vault.authenticatedInspections;
    r.app.onLifecycle(AppLifecycleState.inactive);
    r.app.onLifecycle(AppLifecycleState.paused);
    expect(r.app.hasViewingContext, isFalse);
    final context = Completer<WalletContextKind>();
    r.passphrase.onContext = () => context.future;
    r.app.onLifecycle(AppLifecycleState.resumed);
    await _flush();
    expect(r.app.hasViewingContext, isFalse);
    expect(r.vault.authenticatedInspections, entries);
    context.complete(WalletContextKind.base);
    await _flush();
    expect(r.app.stage, AppStage.shell);
    expect(r.app.hasViewingContext, isTrue);
    expect(r.vault.authenticatedInspections, entries);
  });

  test('native retirement during background grace still requires fresh credential entry', () async {
    final r = rig();
    await r.app.refreshInventory();
    final entries = r.vault.authenticatedInspections;
    r.app.onLifecycle(AppLifecycleState.paused);
    r.selections.retire(1);
    r.app.onLifecycle(AppLifecycleState.resumed);
    await _flush();
    expect(r.vault.authenticatedInspections, entries + 1);
  });

  test(
    'unconfirmed grace readback uses confirmed Lock instead of cached Home',
    () async {
      final r = rig();
      await r.app.refreshInventory();
      final entries = r.vault.authenticatedInspections;
      r.app.onLifecycle(AppLifecycleState.paused);
      r.passphrase.selected = WalletContextKind.unavailable;
      r.vault.onEntry = () async {
        r.passphrase.selected = WalletContextKind.base;
        return VaultEntryOpened(await r.vault.inventory());
      };
      r.app.onLifecycle(AppLifecycleState.resumed);
      await _flush();
      await _flush();
      expect(r.vault.walletLocks, 1);
      expect(r.vault.authenticatedInspections, entries + 1);
      expect(r.app.hasViewingContext, isTrue);
    },
  );

  test(
    'late grace readback cannot restore a native-retired selection',
    () async {
      final r = rig();
      await r.app.refreshInventory();
      r.app.onLifecycle(AppLifecycleState.paused);
      final context = Completer<WalletContextKind>();
      r.passphrase.onContext = () => context.future;
      r.app.onLifecycle(AppLifecycleState.resumed);
      await _flush();
      final newEntry = Completer<VaultEntryResult>();
      r.vault.onEntry = () => newEntry.future;
      r.selections.retire(1);
      context.complete(WalletContextKind.base);
      await _flush();
      expect(r.app.hasViewingContext, isFalse);
      expect(r.vault.walletLocks, 1);
      r.passphrase.onContext = null;
      newEntry.complete(VaultEntryOpened(await r.vault.inventory()));
      await _flush();
      expect(r.app.hasViewingContext, isTrue);
    },
  );

  test(
    'account waiting completes its reveal child while the QR owner stays live',
    () async {
      final r = rig();
      await r.app.refreshInventory();
      r.app.openAccountReveal();
      r.app.acknowledgeAccount(true);
      final result = Completer<AccountDisplay>();
      r.account.onReveal = () => result.future;
      final reveal = r.app.revealAccount();
      bind(r, 'account');
      final waiting = r.entries.emit(201, surface: WalletEntrySurface.waiting);
      expect(r.app.canRetireCredentialWaiting, isFalse);
      result.complete(
        AccountDisplay.fromNative(
          currentAccountDisplayFixture(),
          lifetime: const UntimedQrLifetime(),
        ),
      );
      await reveal;
      expect(r.app.accountDisplay, isNotNull);
      expect(r.account.cancellations, isEmpty);
      expect(r.app.canRetireCredentialWaiting, isTrue);
      r.app.acknowledgeCredentialSuccessor(waiting.frame);
      expect(r.app.pendingPublicWalletEntryFrame, isNull);
    },
  );

  for (final returnHome in [true, false]) {
    test(
      'account close before successor ACK follows drained destination, returnHome=$returnHome',
      () async {
        final r = rig();
        await r.app.refreshInventory();
        r.app.openAccountReveal();
        r.app.acknowledgeAccount(true);
        final result = Completer<AccountDisplay>();
        r.account.onReveal = () => result.future;
        final reveal = r.app.revealAccount();
        bind(r, 'account');
        final waiting = r.entries.emit(
          205,
          surface: WalletEntrySurface.waiting,
        );
        result.complete(
          AccountDisplay.fromNative(
            currentAccountDisplayFixture(),
            lifetime: const UntimedQrLifetime(),
          ),
        );
        await reveal;
        expect(r.app.canRetireCredentialWaiting, isTrue);
        final drained = Completer<void>();
        r.account.onCancel = () => drained.future;
        final closing = r.app.closeAccountReveal(returnHome: returnHome);
        expect(r.app.accountDisplay, isNull);
        expect(r.app.canRetireCredentialWaiting, isFalse);
        r.app.acknowledgeCredentialSuccessor(waiting.frame);
        expect(r.app.pendingPublicWalletEntryFrame, same(waiting.frame));
        drained.complete();
        await closing;
        expect(r.account.cancellations, hasLength(1));
        expect(
          r.app.stage,
          returnHome ? AppStage.shell : AppStage.accountReveal,
        );
        expect(r.app.canRetireCredentialWaiting, isTrue);
        r.app.acknowledgeCredentialSuccessor(waiting.frame);
        expect(r.app.pendingPublicWalletEntryFrame, isNull);
      },
    );
  }

  testWidgets(
    'closing an account before its successor paints releases waiting onto Home',
    (tester) async {
      final r = rig();
      await r.app.refreshInventory();
      r.app.openAccountReveal();
      r.app.acknowledgeAccount(true);
      final result = Completer<AccountDisplay>();
      r.account.onReveal = () => result.future;
      final reveal = r.app.revealAccount();
      bind(r, 'account');
      final waiting = r.entries.emit(206, surface: WalletEntrySurface.waiting);
      result.complete(
        AccountDisplay.fromNative(
          currentAccountDisplayFixture(),
          lifetime: const UntimedQrLifetime(),
        ),
      );
      await reveal;
      final drained = Completer<void>();
      r.account.onCancel = () => drained.future;
      final closing = r.app.closeAccountReveal();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMessageHandler(
        secretRouteChannelName,
        (_) async => const StandardMethodCodec().encodeSuccessEnvelope(
          Uint8List.fromList([1, 0]),
        ),
      );
      final client = PlatformSecretRouteClient();
      final credentials = CredentialRouteController(client);
      addTearDown(() {
        credentials.dispose();
        client.dispose();
        messenger.setMockMessageHandler(secretRouteChannelName, null);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (_, child) => CredentialRoutePresenter(
            credentials: credentials,
            app: r.app,
            child: child!,
          ),
          home: ProductShell(controller: r.app, acknowledgeEntryFrames: false),
        ),
      );
      await _paint(tester);
      expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
      expect(r.app.pendingPublicWalletEntryFrame, same(waiting.frame));
      drained.complete();
      await tester.runAsync(() => closing);
      await _paint(tester);
      await _paint(tester);
      expect(r.app.stage, AppStage.shell);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(WalletEntryPublicScreen), findsNothing);
      expect(r.app.pendingPublicWalletEntryFrame, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('signing waiting follows the completed authorization result, not scan readiness', () async {
    final r = rig();
    await r.app.refreshInventory();
    await r.app.openRequestReview();
    final id = r.app.requests.operationId!;
    r.request.emitScanReady(id);
    await _flush();
    await r.request.emitReview(id);
    final result = Completer<SharedSpendResponse>();
    r.request.onFinish = (_, _) => result.future;
    final approval = r.app.requests.approve();
    bind(r, 'signing');
    final waiting = r.entries.emit(202, surface: WalletEntrySurface.waiting);
    expect(r.app.canRetireCredentialWaiting, isFalse);
    result.complete(
      await r.request.response(id, r.request.approvalBindings.single),
    );
    await approval;
    expect(r.app.requests.hasOwner, isTrue);
    expect(r.app.canRetireCredentialWaiting, isTrue);
    r.app.acknowledgeCredentialSuccessor(waiting.frame);
    expect(r.app.pendingPublicWalletEntryFrame, isNull);
  });

  for (final status in [RetirementStatus.removed, RetirementStatus.cancelled]) {
    test(
      'removal waiting preserves exact $status successor through wallet retirement',
      () async {
        final r = rig();
        await r.app.refreshInventory();
        r.app.openRetirement();
        final result = Completer<RetirementStatus>();
        r.retirement.onLaunch = (_) => result.future;
        final removing = r.app.launchRetirement();
        bind(r, 'removal', purpose: 'delete');
        final waiting = r.entries.emit(
          203,
          surface: WalletEntrySurface.waiting,
        );
        expect(r.app.canRetireCredentialWaiting, isFalse);
        result.complete(status);
        await removing;
        expect(
          r.app.stage,
          status == RetirementStatus.removed
              ? AppStage.walletRemoved
              : AppStage.retirement,
        );
        expect(r.app.pendingPublicWalletEntryFrame, same(waiting.frame));
        expect(r.app.canRetireCredentialWaiting, isTrue);
      },
    );
  }

  testWidgets(
    'setup public successor is a child result and ACK waits for actual visibility',
    (tester) async {
      final native = ControlledSetupClient();
      var blocked = true;
      final r = _Rig(recovery: native, presentationBlocked: () => blocked);
      addTearDown(r.dispose);
      r.vault.state = VaultState.empty;
      r.vault.profile = null;
      await r.app.refreshInventory();
      await r.app.begin();
      r.app.continueSetupIntroduction();
      await r.app.inspectProtection();
      expect(r.app.canAttemptRecovery, isTrue);
      final running = r.app.launchRecovery(RecoveryMode.create);
      await tester.runAsync(_flush);
      final choice = r.app.setupFlow.publicFrame!;
      await r.app.setupFlow.acknowledgeFrame(choice);
      native.continueReply = Completer<SetupFlowSnapshot>();
      final choosing = r.app.setupFlow.continueFlow();
      bind(r, 'setupCreate', purpose: 'set');
      r.entries.emit(204, surface: WalletEntrySurface.waiting);
      expect(r.app.canRetireCredentialWaiting, isFalse);
      final intro = native.receipt(SetupFlowPhase.backupIntroduction);
      native.continueReply!.complete(intro);
      await tester.runAsync(() => choosing);
      expect(r.app.setupFlow.active, isTrue);
      expect(r.app.recoveryBusy, isTrue);
      expect(r.app.canRetireCredentialWaiting, isTrue);
      final ack = r.app.acknowledgeSetupFrame(intro);
      await _paint(tester);
      expect(native.acks, [choice]);
      blocked = false;
      r.app.credentialPresentationChanged();
      await _paint(tester);
      await ack;
      expect(native.acks, [choice, intro]);
      await r.app.setupFlow.cancel();
      await tester.runAsync(() => running);
    },
  );

  for (final (waitingBeforeInspect, refusal, dartOnly) in const [
    (true, 'none', false),
    (false, 'none', false),
    (true, 'inactive', false),
    (true, 'stale', false),
    (true, 'foreign', false),
    (true, 'cleanup', false),
    (true, 'foreignAfterReceive', false),
    (true, 'cleanupAfterReceive', false),
    (false, 'inactive', false),
    (false, 'stale', false),
    (false, 'foreign', false),
    (false, 'cleanup', false),
    (false, 'foreignAfterReceive', false),
    (false, 'cleanupAfterReceive', false),
    (true, 'none', true),
    (false, 'none', true),
  ]) {
    testWidgets(
      'revoked unlock waiting preserves only hidden owner, early=$waitingBeforeInspect refusal=$refusal dartOnly=$dartOnly',
      (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        PadlockPreload.debugReset();
        addTearDown(PadlockPreload.debugReset);
        late CredentialRouteController credentials;
        final r = _Rig(
          credentialOwnerIsHidden: (owner) => credentials.isHiddenOwner(owner),
        );
        addTearDown(r.dispose);
        const codec = StandardMethodCodec();
        final engine = TestDefaultBinaryMessenger(
          tester.binding.defaultBinaryMessenger,
        );
        final actions = <String>[];
        VoidCallback? nativeRetire;
        var retirementRequests = 0;
        engine.setMockMessageHandler(secretRouteChannelName, (packet) async {
          final call = codec.decodeMethodCall(packet!);
          actions.add(call.method);
          if (dartOnly && call.method == 'retireCredential') {
            expect(call.arguments, {
              'version': 1,
              'id': 1,
              'generation': 1,
              'revision': 3,
            });
            retirementRequests++;
            scheduleMicrotask(nativeRetire!);
          }
          return codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0]));
        });
        final client = PlatformSecretRouteClient(messenger: engine);
        credentials = CredentialRouteController(client);
        void forwardCredential() {
          final frame = credentials.frame;
          if (frame != null) r.app.bindCredentialPresentation(frame);
          r.app.credentialPresentationChanged();
        }

        credentials.addListener(forwardCredential);
        addTearDown(() {
          credentials.removeListener(forwardCredential);
          credentials.dispose();
          client.dispose();
          engine.setMockMessageHandler(secretRouteChannelName, null);
        });
        final nativeReleased = Completer<void>();
        Future<Object?> event(String method, Map<String, Object?> value) {
          final reply = Completer<Object?>();
          unawaited(
            engine.handlePlatformMessage(
              secretRouteChannelName,
              codec.encodeMethodCall(MethodCall(method, value)),
              (bytes) {
                final result = codec.decodeEnvelope(bytes!);
                if (method == 'releaseCredential' &&
                    (result as Map)['rendered'] == true) {
                  nativeReleased.complete();
                }
                reply.complete(result);
              },
            ),
          );
          return reply.future;
        }

        Map<String, Object?> frame(int id, int revision, String method) => {
          'version': 1,
          'id': id,
          'generation': 1,
          'revision': revision,
          'flow': 'unlock',
          'purpose': 'unlock',
          'method': method,
          'actions': [method == 'pin' ? 'switchToPassword' : 'switchToPin'],
          'feedback': 'none',
          'remainingMs': 0,
          'vault': null,
          'signing': null,
        };
        Map<String, Object?> identity(int id, int revision) => {
          'version': 1,
          'id': id,
          'generation': 1,
          'revision': revision,
        };

        final initialEntry = Completer<VaultEntryResult>();
        r.vault.onEntry = () => initialEntry.future;
        unawaited(r.app.refreshInventory());
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => CredentialRoutePresenter(
              credentials: credentials,
              app: r.app,
              child: child!,
            ),
            home: ProductShell(
              controller: r.app,
              acknowledgeEntryFrames: false,
            ),
          ),
        );
        await _paint(tester);
        final pin = event('presentCredential', frame(1, 1, 'pin'));
        await _paint(tester);
        expect((await pin as Map)['rendered'], isTrue);
        expect(
          (await event('activateCredential', identity(1, 1))
              as Map)['accepted'],
          isTrue,
        );
        await _paint(tester);
        await tester.tap(find.text('Use a password'));
        await _paint(tester);
        final switching = event('concealCredential', {
          ...identity(1, 2),
          'reason': 'replaced',
        });
        await _paint(tester);
        expect((await switching as Map)['rendered'], isTrue);
        final password = event('presentCredential', frame(1, 3, 'password'));
        await _paint(tester);
        expect((await password as Map)['rendered'], isTrue);
        expect(
          (await event('activateCredential', identity(1, 3))
              as Map)['accepted'],
          isTrue,
        );
        await _paint(tester);
        await tester.tap(find.byType(VaultSecretTextField));
        tester.testTextInput.enterText('Public1!example');
        await _paint(tester);
        expect(
          tester
              .widget<VaultSecretTextField>(find.byType(VaultSecretTextField))
              .controller
              .length,
          15,
        );
        await tester.tap(find.bySemanticsLabel('Show password'));
        await _paint(tester);
        expect(find.bySemanticsLabel('Hide password'), findsOneWidget);
        if (refusal == 'cleanup') {
          credentials.registerInputRetirement(
            credentials.ticket!,
            () => throw StateError('public test cleanup failure'),
          );
        }
        final locked = Completer<void>();
        r.vault.onLock = () => locked.future;
        final freshEntry = Completer<VaultEntryResult>();
        Future<Object?>? freshPresented;
        r.vault.onEntry = () async {
          await nativeReleased.future;
          freshPresented = event('presentCredential', frame(2, 1, 'password'));
          return freshEntry.future;
        };
        void retireNative() {
          r.selections.retire(1);
          initialEntry.completeError(const NativeFailure('vault_inactive'));
        }

        nativeRetire = retireNative;
        credentials.setForeground(false);
        r.app.onLifecycle(
          dartOnly ? AppLifecycleState.inactive : AppLifecycleState.paused,
        );
        if (!dartOnly) retireNative();
        await _paint(tester);
        if (dartOnly) expect(retirementRequests, 1);
        expect(find.byType(VaultSecretTextField), findsNothing);
        credentials.setForeground(true);
        r.app.onLifecycle(AppLifecycleState.resumed);
        await _paint(tester);
        final hidden = event('concealCredential', {
          ...identity(1, 4),
          'reason': 'background',
        });
        await _paint(tester);
        expect((await hidden as Map)['rendered'], refusal != 'cleanup');
        if (!waitingBeforeInspect) {
          locked.complete();
          await _paint(tester);
        }
        Future<void> replaceOwner() async {
          final foreign = event('presentCredential', {
            ...frame(2, 1, 'password'),
            'flow': 'account',
            'purpose': 'authorize',
            'actions': ['cancel'],
          });
          await _paint(tester);
          expect((await foreign as Map)['rendered'], isTrue);
          final foreignHidden = event('concealCredential', {
            ...identity(2, 2),
            'reason': 'completed',
          });
          await _paint(tester);
          expect((await foreignHidden as Map)['rendered'], isTrue);
        }

        if (refusal == 'inactive') {
          credentials.setForeground(false);
          r.app.onLifecycle(AppLifecycleState.inactive);
        } else if (refusal == 'stale') {
          r.entries.emit(501, surface: WalletEntrySurface.welcome);
        } else if (refusal == 'foreign') {
          await replaceOwner();
        }
        final waiting = r.entries.emit(
          500,
          surface: WalletEntrySurface.waiting,
        );
        if (refusal == 'foreignAfterReceive') {
          await replaceOwner();
        } else if (refusal == 'cleanupAfterReceive') {
          client.markRendererCleanupUncertain();
        }
        await _paint(tester);
        if (refusal != 'none') {
          expect(waiting.completed, isTrue);
          expect(waiting.surface, isNull);
          expect(nativeReleased.isCompleted, isFalse);
          expect(freshPresented, isNull);
          expect(r.app.hasViewingContext, isFalse);
          expect(find.byType(HomeScreen), findsNothing);
          if (!locked.isCompleted) locked.complete();
          await tester.pumpWidget(const SizedBox());
          return;
        }
        expect(waiting.surface, WalletEntrySurface.waiting);
        expect(r.app.canRetireCredentialWaiting, isFalse);
        if (waitingBeforeInspect) {
          locked.complete();
          await _paint(tester);
        }
        expect(r.vault.authenticatedInspections, 2);
        expect(r.app.pendingPublicWalletEntryFrame, same(waiting.frame));
        expect(nativeReleased.isCompleted, isFalse);
        expect(freshPresented, isNull);
        final prematureHome = r.entries.emit(502);
        await _paint(tester);
        expect(prematureHome.completed, isFalse);
        expect(r.app.walletEntryPresentationSurface, isNull);
        final released = event('releaseCredential', identity(1, 4));
        await _paint(tester);
        expect((await released as Map)['rendered'], isTrue);
        await _paint(tester);
        expect((await freshPresented as Map)['rendered'], isTrue);
        expect(credentials.inputEnabled, isFalse);
        expect(
          (await event('activateCredential', identity(2, 1))
              as Map)['accepted'],
          isTrue,
        );
        await _paint(tester);
        expect(credentials.inputEnabled, isTrue);
        expect(
          tester
              .widget<VaultSecretTextField>(find.byType(VaultSecretTextField))
              .controller
              .isEmpty,
          isTrue,
        );
        expect(actions.where((x) => x == 'credentialAction'), hasLength(1));
        expect(actions, isNot(contains('submitCredential')));
        if (dartOnly) expect(retirementRequests, 1);
        expect(r.app.hasViewingContext, isFalse);
        expect(find.byType(HomeScreen), findsNothing);
        expect(prematureHome.completed, isFalse);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final (holdLock, waitingFirst, cleanupFault) in const [
    (true, true, false),
    (true, false, false),
    (false, true, false),
    (false, false, false),
    (true, true, true),
    (true, false, true),
  ]) {
    testWidgets(
      'aborted addition waiting handoff respects cleanup and entry, holdLock=$holdLock waitingFirst=$waitingFirst cleanupFault=$cleanupFault',
      (tester) async {
        PadlockPreload.debugReset();
        addTearDown(PadlockPreload.debugReset);
        final native = ControlledSetupClient();
        late CredentialRouteController credentials;
        late _Rig r;
        r = _Rig(
          recovery: native,
          presentationBlocked: () =>
              credentials.phase != CredentialRoutePhase.absent ||
              (r.app.publicWalletEntrySurface != null &&
                  !r.app.canRetireCredentialWaiting),
        );
        addTearDown(r.dispose);
        const codec = StandardMethodCodec();
        final engine = TestDefaultBinaryMessenger(
          tester.binding.defaultBinaryMessenger,
        );
        final actions = <String>[];
        engine.setMockMessageHandler(secretRouteChannelName, (packet) async {
          final call = codec.decodeMethodCall(packet!);
          actions.add(call.method);
          return codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0]));
        });
        final client = PlatformSecretRouteClient(messenger: engine);
        credentials = CredentialRouteController(client);
        void forwardCredential() {
          final frame = credentials.frame;
          if (frame != null) r.app.bindCredentialPresentation(frame);
          r.app.credentialPresentationChanged();
        }

        credentials.addListener(forwardCredential);
        addTearDown(() {
          credentials.removeListener(forwardCredential);
          credentials.dispose();
          client.dispose();
          engine.setMockMessageHandler(secretRouteChannelName, null);
        });
        final nativeReleased = Completer<void>();
        Future<Object?> event(String method, Map<String, Object?> value) {
          final reply = Completer<Object?>();
          unawaited(
            engine.handlePlatformMessage(
              secretRouteChannelName,
              codec.encodeMethodCall(MethodCall(method, value)),
              (bytes) {
                final result = codec.decodeEnvelope(bytes!);
                if (method == 'releaseCredential' &&
                    value['id'] == 1 &&
                    (result as Map)['rendered'] == true) {
                  nativeReleased.complete();
                }
                reply.complete(result);
              },
            ),
          );
          return reply.future;
        }

        await r.app.refreshInventory();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => CredentialRoutePresenter(
              credentials: credentials,
              app: r.app,
              child: child!,
            ),
            home: ProductShell(
              controller: r.app,
              acknowledgeEntryFrames: false,
            ),
          ),
        );
        await r.app.addWallet();
        await r.app.begin();
        await _paint(tester);
        r.app.continueSetupIntroduction();
        await r.app.inspectProtection();
        expect(r.app.walletEntryState, WalletEntryState.adding);
        expect(r.app.canAttemptRecovery, isTrue);
        final running = r.app.launchRecovery(RecoveryMode.restore);
        await _paint(tester);
        final choice = r.app.setupFlow.publicFrame!;
        await r.app.setupFlow.acknowledgeFrame(choice);
        r.app.setupFlow.selectMethod(SetupCredentialMethod.password);
        native.continueReply = Completer<SetupFlowSnapshot>();
        final choosing = r.app.setupFlow.continueFlow();
        await _paint(tester);
        const identity = {
          'version': 1,
          'id': 1,
          'generation': 1,
          'revision': 1,
        };
        final presented = event('presentCredential', {
          ...identity,
          'flow': 'setupRestore',
          'purpose': 'set',
          'method': 'password',
          'actions': ['back'],
          'feedback': 'none',
          'remainingMs': 0,
          'vault': null,
          'signing': null,
        });
        await _paint(tester);
        await _paint(tester);
        expect((await presented as Map)['rendered'], isTrue);
        expect(
          (await event('activateCredential', identity) as Map)['accepted'],
          isTrue,
        );
        await _paint(tester);
        final back = find.descendant(
          of: find.byType(CredentialRouteForm),
          matching: find.bySemanticsIdentifier('vault.action.back'),
        );
        await tester.tap(back);
        await _paint(tester);
        expect(actions.where((x) => x == 'credentialAction'), hasLength(1));
        expect(actions, isNot(contains('submitCredential')));
        final hidden = event('concealCredential', {
          ...identity,
          'revision': 2,
          'reason': 'completed',
        });
        await _paint(tester);
        await _paint(tester);
        expect((await hidden as Map)['rendered'], isTrue);

        final locked = Completer<void>();
        if (!holdLock) locked.complete();
        r.vault.onLock = () => locked.future;
        final freshEntry = Completer<VaultEntryResult>();
        Future<Object?>? freshPresented;
        r.vault.onEntry = () async {
          await nativeReleased.future;
          freshPresented = event('presentCredential', {
            ...identity,
            'id': 2,
            'flow': 'unlock',
            'purpose': 'unlock',
            'method': 'password',
            'actions': ['switchToPin'],
            'feedback': 'none',
            'remainingMs': 0,
            'vault': null,
            'signing': null,
          });
          return freshEntry.future;
        };
        _Reply? waiting;
        if (waitingFirst) {
          waiting = r.entries.emit(500, surface: WalletEntrySurface.waiting);
        }
        native.continueReply!.complete(
          cleanupFault
              ? SetupFlowSnapshot(
                  id: native.owner!.id,
                  generation: native.owner!.generation,
                  revision: 3,
                  phase: SetupFlowPhase.failed,
                  code: 'vault_storage',
                )
              : native.receipt(SetupFlowPhase.cancelled),
        );
        await tester.runAsync(() => choosing);
        await tester.runAsync(_flush);
        await tester.runAsync(_flush);
        waiting ??= r.entries.emit(500, surface: WalletEntrySurface.waiting);
        await tester.runAsync(_flush);
        expect(r.vault.walletLocks, 1);
        if (cleanupFault) {
          expect(r.app.pendingPublicWalletEntryFrame, isNull);
          expect(waiting.completed, isTrue);
          expect(waiting.surface, isNull);
          locked.completeError(const NativeFailure('vault_storage'));
          await tester.runAsync(() => running);
          expect(r.app.stage, AppStage.storageBlocked);
          expect(r.app.hasViewingContext, isFalse);
          expect(r.vault.authenticatedInspections, 1);
          expect(freshPresented, isNull);
          expect(nativeReleased.isCompleted, isFalse);
          final guidance = r.entries.emit(
            501,
            surface: WalletEntrySurface.lockFailure,
          );
          await _paint(tester);
          await _paint(tester);
          expect(guidance.surface, WalletEntrySurface.lockFailure);
          expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
          expect(find.byType(HomeScreen), findsNothing);
          expect(credentials.inputEnabled, isFalse);
          expect(actions, isNot(contains('submitCredential')));
          await tester.pumpWidget(const SizedBox.shrink());
          expect(tester.takeException(), isNull);
          return;
        }
        expect(r.app.pendingPublicWalletEntryFrame, same(waiting.frame));
        expect(
          waiting.completed,
          isFalse,
          reason: 'Lock must not NACK the unpainted opaque handoff',
        );
        expect(nativeReleased.isCompleted, isFalse);
        expect(r.app.canRetireCredentialWaiting, isFalse);
        await _paint(tester);
        await _paint(tester);
        expect(waiting.surface, WalletEntrySurface.waiting);
        expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);
        expect(r.app.hasViewingContext, isFalse);
        if (holdLock) locked.complete();
        await _paint(tester);
        expect(r.vault.authenticatedInspections, 2);
        expect(
          r.app.pendingPublicWalletEntryFrame,
          same(waiting.frame),
          reason: 'inspect must retain waiting until actual credential release',
        );
        expect(freshPresented, isNull);
        final released = event('releaseCredential', {
          ...identity,
          'revision': 2,
        });
        await _paint(tester);
        await _paint(tester);
        expect((await released as Map)['rendered'], isTrue);
        await _paint(tester);
        await _paint(tester);
        expect((await freshPresented! as Map)['rendered'], isTrue);
        expect(
          (await event('activateCredential', {...identity, 'id': 2})
              as Map)['accepted'],
          isTrue,
        );
        await _paint(tester);
        expect(credentials.inputEnabled, isTrue);
        expect(credentials.ticket!.id, 2);
        expect(find.byType(CredentialRouteForm), findsOneWidget);
        expect(find.byType(WalletEntryPublicScreen), findsNothing);
        expect(find.byType(HomeScreen), findsNothing);
        expect(r.app.hasViewingContext, isFalse);
        expect(actions, isNot(contains('submitCredential')));
        freshEntry.complete(const VaultEntryCancelled());
        await tester.runAsync(() => running);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final failure in ['capture', 'summary']) {
    test('PIN change refresh failure stays completed: $failure', () async {
      final r = rig();
      await r.app.refreshInventory();
      r.app.selectSection(AppSection.settings);
      final reads = _SummaryReads(
        _nextSelection(),
        failCapture: failure == 'capture',
        failSummary: failure == 'summary',
      )..install();
      final terminal = Completer<PasscodeChangeOutcome>();
      r.vault.onChangePasscode = (_) => terminal.future;
      final change = r.app.changeVaultCredential();
      bind(r, 'change', purpose: 'current');
      final waiting = r.entries.emit(200, surface: WalletEntrySurface.waiting);
      terminal.complete(PasscodeChangeOutcome.changed);
      await change;
      expect(reads.captures, 0);
      expect(r.app.canRetireCredentialWaiting, isTrue);
      r.app.acknowledgeCredentialSuccessor(waiting.frame);
      await _flush();
      await _flush();
      expect(reads.captures, 1);
      expect(r.app.pendingPublicWalletEntryFrame, isNull);
      expect(r.app.walletSecurityMessage, AppMessage.vaultCredentialChanged);
      expect(r.app.stage, AppStage.shell);
      expect(r.app.busy, isFalse);
      r.app.acknowledgeCredentialSuccessor(waiting.frame);
      await _flush();
      expect(reads.captures, 1);
    });
  }

  for (final leaveSection in [false, true]) {
    test(
      'PIN change missing ACK refreshes on next entry: leaveSection=$leaveSection',
      () async {
        final r = rig();
        await r.app.refreshInventory();
        r.app.selectSection(AppSection.settings);
        final reads = _SummaryReads(_nextSelection())..install();
        final terminal = Completer<PasscodeChangeOutcome>();
        r.vault.onChangePasscode = (_) => terminal.future;
        final change = r.app.changeVaultCredential();
        bind(r, 'change', purpose: 'current');
        final waiting = r.entries.emit(
          200,
          surface: WalletEntrySurface.waiting,
        );
        terminal.complete(PasscodeChangeOutcome.changed);
        await change;
        expect(reads.captures, 0);
        expect(r.app.canRetireCredentialWaiting, isTrue);
        if (leaveSection) {
          r.app.selectSection(AppSection.home);
          expect(r.app.canRetireCredentialWaiting, isFalse);
          r.app.acknowledgeCredentialSuccessor(waiting.frame);
        }
        expect(reads.captures, 0);
        expect(r.app.pendingPublicWalletEntryFrame, same(waiting.frame));
        await r.app.lockWallet();
        await _flush();
        await _flush();
        expect(r.vault.walletLocks, 1);
        expect(r.app.hasViewingContext, isTrue);
        expect(r.app.pendingPublicWalletEntryFrame, isNull);
        expect(reads.captures, 1);
        expect(reads.summaries, 1);
        expect(r.app.selectedWalletNumber, 2);
        expect(r.app.savedWalletCount, 3);
      },
    );
  }

  test('PIN change successor rejects a foreign selection before ACK', () async {
    final r = rig();
    await r.app.refreshInventory();
    r.app.selectSection(AppSection.settings);
    WalletSelectionController.observe(_nextSelection());
    final reads = _SummaryReads(_nextSelection())..install();
    final terminal = Completer<PasscodeChangeOutcome>();
    r.vault.onChangePasscode = (_) => terminal.future;
    final change = r.app.changeVaultCredential();
    bind(r, 'change', purpose: 'current');
    final waiting = r.entries.emit(200, surface: WalletEntrySurface.waiting);
    terminal.complete(PasscodeChangeOutcome.changed);
    await change;
    expect(r.app.canRetireCredentialWaiting, isTrue);
    WalletSelectionController.observe(_nextSelection(steps: 2));
    expect(r.app.canRetireCredentialWaiting, isFalse);
    r.app.acknowledgeCredentialSuccessor(waiting.frame);
    await _flush();
    expect(r.app.pendingPublicWalletEntryFrame, same(waiting.frame));
    expect(reads.captures, 0);
  });

  test('PIN change late result cannot revive a retired wallet', () async {
    final r = rig();
    await r.app.refreshInventory();
    r.app.selectSection(AppSection.settings);
    final reads = _SummaryReads(_nextSelection())..install();
    final terminal = Completer<PasscodeChangeOutcome>();
    r.vault.onChangePasscode = (_) => terminal.future;
    final change = r.app.changeVaultCredential();
    bind(r, 'change', purpose: 'current');
    final waiting = r.entries.emit(200, surface: WalletEntrySurface.waiting);
    final epoch = r.app.walletPresentationEpoch;
    r.selections.retire(1);
    terminal.complete(PasscodeChangeOutcome.changed);
    await change;
    expect(r.app.walletPresentationEpoch, greaterThan(epoch));
    expect(r.app.hasViewingContext, isFalse);
    expect(r.app.walletSecurityMessage, isNull);
    expect(r.app.canRetireCredentialWaiting, isFalse);
    r.app.acknowledgeCredentialSuccessor(waiting.frame);
    expect(r.app.pendingPublicWalletEntryFrame, isNull);
    expect(reads.captures, 0);
  });

  for (final sample in [
    (
      name: 'cancelled control',
      outcome: PasscodeChangeOutcome.cancelled,
      advance: false,
    ),
    (
      name: 'unchanged selection control',
      outcome: PasscodeChangeOutcome.changed,
      advance: false,
    ),
    (
      name: 'committed selection advances',
      outcome: PasscodeChangeOutcome.changed,
      advance: true,
    ),
  ].indexed) {
    test('PIN change waiting: ${sample.$2.name}', () async {
      final r = rig();
      await r.app.refreshInventory();
      r.app.selectSection(AppSection.settings);
      expect(r.app.canManageWalletSecurity, isTrue);
      final before = _nextSelection();
      WalletSelectionController.observe(before);
      final after = sample.$2.advance ? _nextSelection() : before;
      final capture = Completer<Object?>();
      var captureCalls = 0;
      var summaryCalls = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
        call,
      ) async {
        if (call.method == 'walletSelectionSession') {
          captureCalls++;
          return capture.future;
        }
        if (call.method == 'selectedWalletSummary') {
          summaryCalls++;
          return {'version': 2, 'number': 1, 'count': 1};
        }
        return null;
      });
      final terminal = Completer<PasscodeChangeOutcome>();
      r.vault.onChangePasscode = (_) => terminal.future;
      final change = r.app.changeVaultCredential();
      bind(r, 'change', purpose: 'current');
      final waiting = r.entries.emit(200, surface: WalletEntrySurface.waiting);
      expect(r.app.canRetireCredentialWaiting, isFalse);
      terminal.complete(sample.$2.outcome);
      await change;
      // The terminal callback arrived and all shell/busy gates pass.
      expect(r.app.stage, AppStage.shell);
      expect(r.app.hasLockedVault, isTrue);
      expect(r.app.hasViewingContext, isTrue);
      expect(r.app.busy, isFalse);
      expect(r.app.inventoryBusy, isFalse);
      expect(r.app.canRetireCredentialWaiting, isTrue);
      expect(WalletSelectionController.latest, before);
      expect(captureCalls, 0);
      capture.complete({'version': 1, 'session': after});
      await _flush();
      await _flush();
      expect(captureCalls, 0);
      expect(r.app.stage, AppStage.shell);
      expect(r.app.busy, isFalse);
      expect(r.app.hasViewingContext, isTrue);
      expect(r.app.canRetireCredentialWaiting, isTrue);
      for (var frame = 0; frame < 5; frame++) {
        await _flush();
        expect(r.app.canRetireCredentialWaiting, isTrue);
      }
      r.app.acknowledgeCredentialSuccessor(waiting.frame);
      await _flush();
      await _flush();
      expect(
        captureCalls,
        sample.$2.outcome == PasscodeChangeOutcome.changed ? 1 : 0,
      );
      expect(summaryCalls, captureCalls);
      expect(WalletSelectionController.latest, after);
      expect(r.app.pendingPublicWalletEntryFrame, isNull);
    });
  }

  for (final sample in [
    (terminalFirst: true, selectionAdvances: false),
    (terminalFirst: false, selectionAdvances: false),
    (terminalFirst: true, selectionAdvances: true),
    (terminalFirst: false, selectionAdvances: true),
  ].indexed) {
    final terminalFirst = sample.$2.terminalFirst;
    final selectionAdvances = sample.$2.selectionAdvances;
    testWidgets(
      'PIN change presenter: terminalFirst=$terminalFirst selectionAdvances=$selectionAdvances',
      (tester) async {
        final r = rig();
        await r.app.refreshInventory();
        r.app.selectSection(AppSection.settings);
        expect(r.app.canManageWalletSecurity, isTrue);
        final before = _nextSelection();
        WalletSelectionController.observe(before);
        final after = _nextSelection();
        final capture = Completer<Object?>();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(PlatformCapabilityClient.channel, (
              call,
            ) async {
              if (call.method == 'walletSelectionSession') {
                return capture.future;
              }
              if (call.method == 'selectedWalletSummary') {
                return {'version': 2, 'number': 1, 'count': 1};
              }
              return null;
            });
        const codec = StandardMethodCodec();
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMessageHandler(
          secretRouteChannelName,
          (_) async => codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0])),
        );
        final client = PlatformSecretRouteClient();
        final credentials = CredentialRouteController(client);
        void forwardCredential() {
          final frame = credentials.frame;
          if (frame != null) r.app.bindCredentialPresentation(frame);
          r.app.credentialPresentationChanged();
        }

        credentials.addListener(forwardCredential);
        addTearDown(() {
          credentials.removeListener(forwardCredential);
          credentials.dispose();
          client.dispose();
          messenger.setMockMessageHandler(secretRouteChannelName, null);
        });
        Future<Object?> event(String method, Map<String, Object?> value) {
          final result = Completer<Object?>();
          unawaited(
            messenger.handlePlatformMessage(
              secretRouteChannelName,
              codec.encodeMethodCall(MethodCall(method, value)),
              (reply) => result.complete(codec.decodeEnvelope(reply!)),
            ),
          );
          return result.future;
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => CredentialRoutePresenter(
              credentials: credentials,
              app: r.app,
              child: child!,
            ),
            home: ProductShell(
              controller: r.app,
              acknowledgeEntryFrames: false,
            ),
          ),
        );
        final terminal = Completer<PasscodeChangeOutcome>();
        r.vault.onChangePasscode = (_) => terminal.future;
        final change = r.app.changeVaultCredential();
        const identity = {
          'version': 1,
          'id': 1,
          'generation': 1,
          'revision': 1,
        };
        final presented = event('presentCredential', {
          ...identity,
          'flow': 'change',
          'purpose': 'current',
          'method': 'pin',
          'actions': ['back'],
          'feedback': 'none',
          'remainingMs': 0,
          'vault': null,
          'signing': null,
        });
        await _paint(tester);
        await _paint(tester);
        expect((await presented as Map)['rendered'], isTrue);
        final hidden = event('concealCredential', {
          ...identity,
          'revision': 2,
          'reason': 'completed',
        });
        await _paint(tester);
        await _paint(tester);
        expect((await hidden as Map)['rendered'], isTrue);
        final waiting = r.entries.emit(
          200,
          surface: WalletEntrySurface.waiting,
        );
        await _paint(tester);
        await _paint(tester);
        expect(waiting.surface, WalletEntrySurface.waiting);
        expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
        if (terminalFirst) {
          terminal.complete(
            selectionAdvances
                ? PasscodeChangeOutcome.changed
                : PasscodeChangeOutcome.cancelled,
          );
          await tester.runAsync(() => change);
          capture.complete({'version': 1, 'session': after});
          await _paint(tester);
          expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
        }
        final released = event('releaseCredential', {
          ...identity,
          'revision': 2,
        });
        await _paint(tester);
        await _paint(tester);
        expect((await released as Map)['rendered'], isTrue);
        if (!terminalFirst) {
          expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
          terminal.complete(
            selectionAdvances
                ? PasscodeChangeOutcome.changed
                : PasscodeChangeOutcome.cancelled,
          );
          await tester.runAsync(() => change);
          capture.complete({'version': 1, 'session': after});
        }
        await _paint(tester);
        await _paint(tester);
        expect(credentials.phase, CredentialRoutePhase.absent);
        expect(r.app.busy, isFalse);
        expect(r.app.inventoryBusy, isFalse);
        expect(r.app.hasViewingContext, isTrue);
        expect(find.byType(WalletEntryPublicScreen), findsNothing);
        expect(r.app.pendingPublicWalletEntryFrame, isNull);
        expect(r.app.section, AppSection.settings);
        expect(r.app.hasLockedVault, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final contextFails in [false, true]) {
    testWidgets(
      'waiting stays painted until secret release with final entry ready, contextFails=$contextFails',
      (tester) async {
        final r = rig();
        final context = Completer<WalletContextKind>();
        r.passphrase.onContext = () => context.future;
        final loading = r.app.refreshInventory();
        await tester.runAsync(_flush);
        const codec = StandardMethodCodec();
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMessageHandler(
          secretRouteChannelName,
          (_) async => codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0])),
        );
        final client = PlatformSecretRouteClient();
        final credentials = CredentialRouteController(client);
        addTearDown(() {
          credentials.dispose();
          client.dispose();
          messenger.setMockMessageHandler(secretRouteChannelName, null);
        });
        Future<Object?> event(String method, Map<String, Object?> value) {
          final result = Completer<Object?>();
          unawaited(
            messenger.handlePlatformMessage(
              secretRouteChannelName,
              codec.encodeMethodCall(MethodCall(method, value)),
              (reply) => result.complete(codec.decodeEnvelope(reply!)),
            ),
          );
          return result.future;
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => CredentialRoutePresenter(
              credentials: credentials,
              app: r.app,
              child: child!,
            ),
            home: ProductShell(
              controller: r.app,
              acknowledgeEntryFrames: false,
            ),
          ),
        );
        const identity = {
          'version': 1,
          'id': 1,
          'generation': 1,
          'revision': 1,
        };
        final presented = event('presentCredential', {
          ...identity,
          'flow': 'unlock',
          'purpose': 'unlock',
          'method': 'pin',
          'actions': ['switchToPassword'],
          'feedback': 'none',
          'remainingMs': 0,
          'vault': null,
          'signing': null,
        });
        await _paint(tester);
        await _paint(tester);
        expect((await presented as Map)['rendered'], isTrue);
        final hidden = event('concealCredential', {
          ...identity,
          'revision': 2,
          'reason': 'completed',
        });
        await _paint(tester);
        await _paint(tester);
        expect((await hidden as Map)['rendered'], isTrue);
        final waiting = r.entries.emit(
          300,
          surface: WalletEntrySurface.waiting,
        );
        await _paint(tester);
        await _paint(tester);
        expect(waiting.surface, WalletEntrySurface.waiting);
        final finalFrame = r.entries.emit(300, revision: 2);
        if (contextFails) {
          context.completeError(const NativeFailure('vault_unavailable'));
        } else {
          context.complete(WalletContextKind.base);
        }
        await tester.runAsync(() => loading);
        await _paint(tester);
        await _paint(tester);
        expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
        expect(finalFrame.completed, isFalse);
        final released = event('releaseCredential', {
          ...identity,
          'revision': 2,
        });
        await _paint(tester);
        await _paint(tester);
        expect((await released as Map)['rendered'], isTrue);
        await _paint(tester);
        expect(find.byType(WalletEntryPublicScreen), findsNothing);
        expect(
          finalFrame.surface,
          contextFails
              ? WalletEntrySurface.entryFailure
              : WalletEntrySurface.home,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final eventFirst in [true, false]) {
    testWidgets(
      'Welcome ACK needs the EMPTY inspect result and actual paint, eventFirst=$eventFirst',
      (tester) async {
        final r = rig();
        r.vault.state = VaultState.empty;
        r.vault.profile = null;
        final native = Completer<VaultEntryResult>();
        r.vault.onEntry = () => native.future;
        final inspecting = r.app.inspectStorage();
        await tester.runAsync(_flush);
        expect(r.vault.authenticatedInspections, 1);
        _Reply? reply;
        if (eventFirst) {
          reply = r.entries.emit(400, surface: WalletEntrySurface.welcome);
        }
        await tester.pumpWidget(_host(r.app));
        await _paint(tester);
        expect(r.app.walletEntryPresentationSurface, isNull);
        expect(reply?.completed, isNot(true));
        native.complete(VaultEntryObserved(await r.vault.inventory()));
        await tester.runAsync(() => inspecting);
        reply ??= r.entries.emit(400, surface: WalletEntrySurface.welcome);
        expect(
          r.app.walletEntryPresentationSurface,
          WalletEntrySurface.welcome,
        );
        expect(reply.completed, isFalse);
        expect(r.app.hasLockedVault, isFalse);
        expect(r.app.hasViewingContext, isFalse);
        await _paint(tester);
        expect(find.byType(WelcomeScreen), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);
        expect(reply.surface, WalletEntrySurface.welcome);
        expect(reply.completed, isTrue);
        expect(r.app.setupFlow.active, isFalse);
      },
    );
  }

  test('an EMPTY inventory hint cannot admit a Welcome frame proof', () async {
    final r = rig();
    r.vault.state = VaultState.empty;
    r.vault.profile = null;
    await r.app.refreshInventory();
    expect(r.app.stage, AppStage.welcome);
    expect(r.vault.authenticatedInspections, 0);
    final reply = r.entries.emit(401, surface: WalletEntrySurface.welcome);
    await _flush();
    expect(reply.completed, isTrue);
    expect(reply.surface, isNull);
    expect(r.app.walletEntryPresentationSurface, isNull);
  });

  testWidgets(
    'empty background return performs a fresh inspect before Welcome ACK',
    (tester) async {
      final r = rig();
      r.vault.state = VaultState.empty;
      r.vault.profile = null;
      await r.app.refreshInventory();
      expect(r.vault.authenticatedInspections, 0);
      final native = Completer<VaultEntryResult>();
      r.vault.onEntry = () => native.future;
      r.app.onLifecycle(AppLifecycleState.paused);
      r.app.onLifecycle(AppLifecycleState.resumed);
      await tester.pumpWidget(_host(r.app));
      await _paint(tester);
      expect(r.vault.walletLocks, 1);
      expect(r.vault.authenticatedInspections, 1);
      final reply = r.entries.emit(404, surface: WalletEntrySurface.welcome);
      expect(reply.completed, isFalse);
      native.complete(VaultEntryObserved(await r.vault.inventory()));
      await _paint(tester);
      await _paint(tester);
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(reply.surface, WalletEntrySurface.welcome);
      expect(reply.completed, isTrue);
      expect(r.app.hasViewingContext, isFalse);
      await tester.runAsync(r.app.refreshInventory);
      expect(r.vault.authenticatedInspections, 1);
    },
  );

  for (final state in [VaultState.locked, VaultState.corrupt]) {
    test('a $state inspection cannot acknowledge Welcome', () async {
      final r = rig();
      r.vault.state = state;
      r.vault.profile = state == VaultState.locked ? 'android-strongbox' : null;
      await r.app.inspectStorage();
      final reply = r.entries.emit(402, surface: WalletEntrySurface.welcome);
      r.app.acknowledgeWalletEntryFrame(
        reply.frame,
        WalletEntrySurface.welcome,
      );
      await _flush();
      expect(reply.completed, isFalse);
      expect(
        r.app.walletEntryPresentationSurface,
        isNot(WalletEntrySurface.welcome),
      );
    });
  }

  test(
    'leaving Welcome before its paint cannot reuse the EMPTY proof',
    () async {
      final r = rig();
      r.vault.state = VaultState.empty;
      r.vault.profile = null;
      await r.app.inspectStorage();
      final reply = r.entries.emit(403, surface: WalletEntrySurface.welcome);
      expect(r.app.walletEntryPresentationSurface, WalletEntrySurface.welcome);
      await r.app.begin();
      expect(r.app.stage, AppStage.checklist);
      r.app.acknowledgeWalletEntryFrame(
        reply.frame,
        WalletEntrySurface.welcome,
      );
      await _flush();
      expect(reply.completed, isFalse);
      expect(r.app.walletEntryPresentationSurface, isNull);
    },
  );

  testWidgets(
    'event before inspect result ACKs only a rendered confirmed Home',
    (tester) async {
      final r = rig();
      final native = Completer<VaultEntryResult>();
      r.vault.onEntry = () => native.future;
      final loading = r.app.refreshInventory();
      await tester.runAsync(_flush);
      expect(r.vault.authenticatedInspections, 1);
      expect(r.app.initialPresentationReady, isFalse);
      final reply = r.entries.emit(1);
      await tester.pumpWidget(_host(r.app));
      await _paint(tester);
      expect(reply.completed, isFalse);
      expect(r.app.walletEntryPresentationSurface, isNull);
      expect(r.app.initialPresentationReady, isTrue);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.text('Opening your wallet…'), findsNothing);
      native.complete(VaultEntryOpened(await r.vault.inventory()));
      await tester.runAsync(() => loading);
      expect(r.app.walletEntryState, WalletEntryState.opened);
      expect(r.app.hasViewingContext, isTrue);
      expect(reply.completed, isFalse);
      await _paint(tester);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(reply.completed, isTrue);
      expect(reply.surface, WalletEntrySurface.home);
      expect(r.app.initialPresentationReady, isTrue);
    },
  );

  testWidgets('event after inspect result still waits for the Home frame', (
    tester,
  ) async {
    final r = rig();
    await r.app.refreshInventory();
    expect(r.vault.authenticatedInspections, 1);
    final reply = r.entries.emit(2);
    await tester.runAsync(_flush);
    expect(reply.completed, isFalse);
    expect(r.app.walletEntryPresentationSurface, WalletEntrySurface.home);
    await tester.pumpWidget(_host(r.app));
    await _paint(tester);
    expect(reply.completed, isTrue);
    expect(reply.surface, WalletEntrySurface.home);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets(
    'inventoryReady cannot ACK before context and name observation settle',
    (tester) async {
      final r = rig();
      final context = Completer<WalletContextKind>();
      final name = Completer<AccountDisplayName?>();
      r.passphrase.onContext = () => context.future;
      r.names.onLoad = () => name.future;
      final loading = r.app.refreshInventory();
      await tester.runAsync(_flush);
      final reply = r.entries.emit(3);
      await tester.pumpWidget(_host(r.app));
      await _paint(tester);
      expect(r.app.stage, AppStage.shell);
      expect(r.app.hasViewingContext, isFalse);
      expect(reply.completed, isFalse);
      expect(r.app.walletEntryPresentationSurface, isNull);
      expect(r.app.initialPresentationReady, isTrue);
      context.complete(WalletContextKind.base);
      await _paint(tester);
      expect(r.names.loads, 1);
      expect(r.app.hasViewingContext, isTrue);
      expect(reply.completed, isFalse);
      expect(r.app.walletEntryPresentationSurface, isNull);
      name.complete(AccountDisplayName.fromLocalInput('Public confirmed name'));
      await tester.runAsync(() => loading);
      expect(reply.completed, isFalse);
      await _paint(tester);
      expect(reply.surface, WalletEntrySurface.home);
      expect(reply.completed, isTrue);
    },
  );

  for (final outcome in ['failed', 'cancelled', 'observed']) {
    testWidgets('$outcome native entry only ACKs the failure frame', (
      tester,
    ) async {
      final r = rig();
      final native = Completer<VaultEntryResult>();
      r.vault.onEntry = () => native.future;
      final loading = r.app.refreshInventory();
      await tester.runAsync(_flush);
      final reply = r.entries.emit(4, surface: WalletEntrySurface.entryFailure);
      await tester.pumpWidget(_host(r.app));
      expect(reply.completed, isFalse);
      if (outcome == 'cancelled') {
        native.complete(const VaultEntryCancelled());
      } else if (outcome == 'observed') {
        native.complete(VaultEntryObserved(await r.vault.inventory()));
      } else {
        native.completeError(const NativeFailure('vault_denied'));
      }
      await tester.runAsync(() => loading);
      expect(r.app.walletEntryState, WalletEntryState.closed);
      expect(reply.completed, isFalse);
      await _paint(tester);
      expect(r.app.stage, AppStage.storageBlocked);
      expect(find.byType(HomeScreen), findsNothing);
      expect(reply.completed, isTrue);
      expect(reply.surface, WalletEntrySurface.entryFailure);
    });
  }

  testWidgets(
    'post-open unavailable Dart viewing context renders entryFailure',
    (tester) async {
      final r = rig();
      final context = Completer<WalletContextKind>();
      r.passphrase.onContext = () => context.future;
      final loading = r.app.refreshInventory();
      await tester.runAsync(_flush);
      final waiting = r.entries.emit(5, surface: WalletEntrySurface.waiting);
      final reply = r.entries.emit(5, revision: 2);
      await tester.pumpWidget(_host(r.app));
      context.completeError(const NativeFailure('vault_unavailable'));
      await tester.runAsync(() => loading);
      await _paint(tester);
      expect(r.vault.authenticatedInspections, 1);
      expect(r.app.hasViewingContext, isFalse);
      expect(r.app.stage, AppStage.shell);
      expect(r.app.homeAccessUnavailable, isTrue);
      expect(r.app.publicWalletEntrySurface, isNull);
      expect(find.text(ShellCopy.checkThisWallet), findsOneWidget);
      expect(find.byType(HomeStatusContent), findsOneWidget);
      expect(reply.completed, isTrue);
      expect(reply.surface, WalletEntrySurface.entryFailure);
      expect(waiting.surface, isNull);
    },
  );

  testWidgets(
    'inactive frame NACKs and resumed final revision needs fresh paint',
    (tester) async {
      final r = rig();
      final native = Completer<VaultEntryResult>();
      r.vault.onEntry = () => native.future;
      final loading = r.app.refreshInventory();
      await tester.runAsync(_flush);
      await tester.pumpWidget(_host(r.app));
      r.app.onLifecycle(AppLifecycleState.inactive);
      final reply = r.entries.emit(6);
      native.complete(VaultEntryOpened(await r.vault.inventory()));
      await _paint(tester);
      expect(reply.completed, isTrue);
      expect(reply.surface, isNull);
      expect(r.app.walletEntryPresentationSurface, isNull);
      r.app.onLifecycle(AppLifecycleState.resumed);
      await tester.runAsync(() => loading);
      final resumed = r.entries.emit(6, revision: 2);
      expect(resumed.completed, isFalse);
      await _paint(tester);
      expect(resumed.completed, isTrue);
      expect(resumed.surface, WalletEntrySurface.home);
    },
  );

  test(
    'background and dispose reject pending frames without adopting Home',
    () async {
      final r = rig();
      await r.app.refreshInventory();
      final background = r.entries.emit(7);
      r.app.onLifecycle(AppLifecycleState.paused);
      await _flush();
      expect(background.completed, isTrue);
      expect(background.surface, isNull);
      final late = r.entries.emit(8);
      await _flush();
      expect(late.completed, isTrue);
      expect(late.surface, isNull);
      final other = rig();
      await other.app.refreshInventory();
      final disposed = other.entries.emit(9);
      other.disposeController();
      await _flush();
      expect(disposed.completed, isTrue);
      expect(disposed.surface, isNull);
    },
  );

  test(
    'Lock NACKs the former entry frame before a new credential attempt',
    () async {
      final r = rig();
      await r.app.refreshInventory();
      final old = r.entries.emit(10);
      final native = Completer<VaultEntryResult>();
      r.vault.onEntry = () => native.future;
      final locking = r.app.lockWallet();
      await _flush();
      expect(old.completed, isTrue);
      expect(old.surface, isNull);
      expect(r.app.walletEntryPresentationSurface, isNull);
      native.complete(const VaultEntryCancelled());
      await locking;
      expect(r.vault.walletLocks, 1);
      expect(r.vault.authenticatedInspections, 2);
    },
  );

  testWidgets('new entry NACKs the old frame and stale or duplicate epochs', (
    tester,
  ) async {
    final r = rig();
    final unsolicited = r.entries.emit(1);
    await tester.runAsync(_flush);
    expect(unsolicited.completed, isTrue);
    expect(unsolicited.surface, isNull);
    await r.app.refreshInventory();
    final first = r.entries.emit(2);
    await r.app.inspectStorage();
    await tester.runAsync(_flush);
    expect(first.completed, isTrue);
    expect(first.surface, isNull);
    final current = r.entries.emit(3);
    final stale = r.entries.emit(2);
    final duplicate = r.entries.emit(3);
    await tester.runAsync(_flush);
    expect(stale.completed, isTrue);
    expect(stale.surface, isNull);
    expect(duplicate.completed, isTrue);
    expect(duplicate.surface, isNull);
    r.app.acknowledgeWalletEntryFrame(first.frame, WalletEntrySurface.home);
    r.app.acknowledgeWalletEntryFrame(
      current.frame,
      WalletEntrySurface.entryFailure,
    );
    await tester.runAsync(_flush);
    expect(current.completed, isFalse);
    await tester.pumpWidget(_host(r.app));
    await _paint(tester);
    expect(current.surface, WalletEntrySurface.home);
    current.frame.acknowledgeFrame(surface: WalletEntrySurface.entryFailure);
    expect(await current.frame.rendered, WalletEntrySurface.home);
    expect(r.vault.authenticatedInspections, 2);
  });

  testWidgets(
    'replacing the controller before its final frame cannot ACK old Home',
    (tester) async {
      final old = rig();
      await old.app.refreshInventory();
      final oldReply = old.entries.emit(10);
      await tester.pumpWidget(_host(old.app));
      // The old build has queued its final-frame ACK, but the extra rendered
      // frame has not happened. Replace the owner before that frame runs.
      expect(oldReply.completed, isFalse);
      final next = rig();
      await next.app.refreshInventory();
      final nextReply = next.entries.emit(11);
      await tester.pumpWidget(_host(next.app));
      await _paint(tester);
      expect(oldReply.completed, isFalse);
      expect(nextReply.surface, WalletEntrySurface.home);
      old.disposeController();
      await tester.runAsync(_flush);
      expect(oldReply.completed, isTrue);
      expect(oldReply.surface, isNull);
    },
  );
}
