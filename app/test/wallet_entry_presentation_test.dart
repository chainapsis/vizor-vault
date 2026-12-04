import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/features/home/screens/home_status_content.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/native/secret_route_client.dart';
import 'package:vizor_vault/core/native/secret_route_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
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

class _Rig {
  _Rig() {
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
      recoveryService: RecordingRecoveryService(),
      phraseService: RecordingPhraseService(),
      retirementService: RecordingRetirementService(),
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

  for (final terminalFirst in [true, false]) {
    testWidgets(
      'Settings waiting needs terminal result and secret release, terminalFirst=$terminalFirst',
      (tester) async {
        final r = rig();
        await r.app.refreshInventory();
        r.app.selectSection(AppSection.settings);
        expect(r.app.canManageWalletSecurity, isTrue);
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
          terminal.complete(PasscodeChangeOutcome.cancelled);
          await tester.runAsync(() => change);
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
          terminal.complete(PasscodeChangeOutcome.cancelled);
          await tester.runAsync(() => change);
        }
        await _paint(tester);
        await _paint(tester);
        expect(find.byType(WalletEntryPublicScreen), findsNothing);
        expect(r.app.pendingPublicWalletEntryFrame, isNull);
        expect(r.app.section, AppSection.settings);
        expect(r.app.hasLockedVault, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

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
      final reply = r.entries.emit(5, surface: WalletEntrySurface.entryFailure);
      await tester.pumpWidget(_host(r.app));
      context.completeError(const NativeFailure('vault_unavailable'));
      await tester.runAsync(() => loading);
      await _paint(tester);
      expect(r.vault.authenticatedInspections, 1);
      expect(r.app.hasViewingContext, isFalse);
      expect(r.app.stage, AppStage.shell);
      expect(r.app.homeAccessUnavailable, isTrue);
      expect(find.text(ShellCopy.checkThisWallet), findsOneWidget);
      expect(find.byType(HomeStatusContent), findsOneWidget);
      expect(reply.completed, isTrue);
      expect(reply.surface, WalletEntrySurface.entryFailure);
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
