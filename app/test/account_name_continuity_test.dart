import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/privacy_events.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_name_app_controller_test.dart'
    show RecordingAccountDisplayNameStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/uiux_round1_capture.dart';

class _Appearance implements AppAppearanceStore {
  @override
  Future<AppAppearance> read() async => AppAppearance.system;
  @override
  Future<void> write(AppAppearance value) async {}
}

class _Qr implements QrAutoCloseService {
  Completer<QrAutoCloseResult>? pending;
  @override
  Future<QrAutoClosePreference> read() async => const QrAutoClosePreference(
    enabled: true,
    revision: 1,
    retryRequired: false,
  );
  @override
  Future<void> cancel(String id) async {}
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) {
    pending = Completer<QrAutoCloseResult>();
    return pending!.future;
  }
}

class _Handoffs implements CredentialHandoffEvents {
  final events = StreamController<CredentialHandoffEvent>.broadcast(sync: true);
  @override
  Stream<CredentialHandoffEvent> get credentialHandoffs => events.stream;
  bool send(String id, {required bool begin, bool launched = false}) {
    final e = CredentialHandoffEvent.parse({
      'version': 1,
      'phase': launched
          ? 'launched'
          : begin
          ? 'begin'
          : 'end',
      'purpose': 'qrPreference',
      'id': id,
      'token': 'ab' * 32,
      if (begin) 'remainingMs': 120000 else 'reason': 'completed',
    })!;
    events.add(e);
    return e.accepted;
  }
}

class _Rig {
  final boundary = GlobalKey();
  final names = RecordingAccountDisplayNameStore();
  final avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: RecoveryProfile.androidStrongBox.wireId,
  );
  final passphrase = PassphraseFake();
  final qr = _Qr();
  final handoffs = _Handoffs();
  late AppController app;
  late VaultController signer;
  late AppAppearanceController appearance;
  Future<void>? operation;
  String? credentialId;
  Completer<Object?>? networkAck;

  Future<void> mount(WidgetTester t, {String name = 'Main'}) async {
    const channel = MethodChannel('com.chainapsis.seal/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'networkState') {
        return {
          'version': 1,
          'network': 1,
          'epoch': signerNetworkState.epoch + 1,
        };
      }
      if (call.method == 'walletSelectionSession') {
        return {'version': 1, 'session': '0100000000000000'};
      }
      if (call.method == 'networkSwitch') {
        networkAck = Completer<Object?>();
        return networkAck!.future;
      }
      if (call.method == 'appVersion') {
        return {
          'version': 1,
          'name': 'host-only',
          'build': 'name-continuity',
          'supportedNetworkUpgrade': 'public upgrade',
        };
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await verifyNativeSignerNetwork();
    names.stored = name.isEmpty
        ? null
        : AccountDisplayName.fromLocalInput(name);
    signer = VaultController(CustodyObservationNative());
    app = AppController(
      signer,
      vaultService: vault,
      passphraseService: passphrase,
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
      qrAutoCloseService: qr,
      credentialHandoffEvents: handoffs,
    );
    appearance = AppAppearanceController(_Appearance());
    addTearDown(() async {
      app.dispose();
      signer.dispose();
      appearance.dispose();
      await handoffs.events.close();
    });
    var ready = false;
    unawaited(app.refreshInventory().then((_) => ready = true));
    for (var i = 0; i < 100 && !ready; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(ready, isTrue);
    await appearance.load();
    app.selectSection(AppSection.settings);
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: AppAppearanceScope(
          controller: appearance,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(Brightness.light),
            darkTheme: buildAppTheme(Brightness.dark),
            themeMode: appearance.themeMode,
            home: ListenableBuilder(
              listenable: app,
              builder: (c, _) => ProductShell(controller: app),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> finish(WidgetTester t, Future<void> operation) async {
    var done = false;
    Object? failure;
    unawaited(
      operation.then(
        (_) => done = true,
        onError: (Object e) {
          failure = e;
          done = true;
        },
      ),
    );
    for (var i = 0; i < 100 && !done; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(done, isTrue);
    if (failure != null) throw failure!;
    await t.pump();
  }

  String? nameRow(WidgetTester t) => t
      .widgetList<VaultListRow>(find.byType(VaultListRow))
      .singleWhere((r) => r.label == 'Name')
      .value;

  Future<void> pause(WidgetTester t) async {
    operation = app.setQrAutoClose(false);
    await t.pump();
    credentialId = app.qrAutoClose.operationId!;
    expect(handoffs.send(credentialId!, begin: true), isTrue);
    expect(handoffs.send(credentialId!, begin: true, launched: true), isTrue);
    app.onLifecycle(AppLifecycleState.inactive);
    app.onLifecycle(AppLifecycleState.hidden);
    app.onLifecycle(AppLifecycleState.paused);
    await t.pump(const Duration(milliseconds: 16));
  }

  Future<void> resume(WidgetTester t) async {
    expect(handoffs.send(credentialId!, begin: false), isTrue);
    qr.pending!.complete(
      const QrAutoCloseResult(
        QrAutoClosePreference(
          enabled: false,
          revision: 2,
          retryRequired: false,
        ),
        QrAutoCloseOutcome.committed,
      ),
    );
    await t.pump();
    app.onLifecycle(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    await operation;
  }
}

void _validateCaptureDestination(String directory, String source) {
  if (!directory.startsWith('/') ||
      !RegExp(r'^[0-9a-f]{40}$').hasMatch(source)) {
    throw StateError(
      'Explicit absolute capture directory and exact source revision are required',
    );
  }
  final head = Process.runSync('git', ['rev-parse', 'HEAD']);
  final clean = Process.runSync('git', ['diff', '--quiet', 'HEAD', '--']);
  if (head.exitCode != 0 ||
      head.stdout.toString().trim() != source ||
      clean.exitCode != 0) {
    throw StateError('Capture source must match the clean current checkout');
  }
  final target = Directory(directory);
  if (target.existsSync() && target.listSync().isNotEmpty) {
    throw StateError(
      'Capture output must be empty to preserve previous evidence',
    );
  }
}

void main() {
  WalletSelectionSession.observe('0100000000000000');
  const capture = bool.fromEnvironment('NAME_DISPLAY_CAPTURE');
  const source = String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION');
  final captures = <Map<String, Object?>>[];
  var destinationReady = false;
  if (capture) {
    setUpAll(() async {
      _validateCaptureDestination(
        const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY'),
        source,
      );
      await loadCaptureFonts();
      destinationReady = true;
    });
    tearDownAll(() {
      if (!destinationReady) return;
      final directory = Directory(
        const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY'),
      )..createSync(recursive: true);
      File('${directory.path}/manifest.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'schema': 'vizor-vault.name-display-capture.v1',
          'source': source,
          'native_runtime': false,
          'records': captures,
        }),
      );
    });
    for (final view in <CaptureViewport>[
      (
        name: '375x812-light',
        size: const Size(375, 812),
        textScale: 1,
        brightness: Brightness.light,
      ),
      (
        name: '375x812-dark',
        size: const Size(375, 812),
        textScale: 1,
        brightness: Brightness.dark,
      ),
      (
        name: '320x568-200-light',
        size: const Size(320, 568),
        textScale: 2,
        brightness: Brightness.light,
      ),
      (
        name: '320x568-200-dark',
        size: const Size(320, 568),
        textScale: 2,
        brightness: Brightness.dark,
      ),
    ]) {
      testWidgets('Name credential changed capture ${view.name}', (t) async {
        configureCaptureViewport(t, view, safeArea: true, devicePixelRatio: 3);
        final r = _Rig();
        await r.mount(t);
        final loads = r.names.loads,
            inspections = r.vault.inspections,
            avatarReads = r.avatars.loads;
        Future<void> snapshot(String phase) async {
          expect(destinationReady, isTrue);
          final evidence = {
            'visible_name': r.nameRow(t),
            'name_available': r.app.accountNameAvailable,
            'signing_label': r.app.signingAccountLabel,
            'name_loads': r.names.loads,
            'inventory_reads': r.vault.inspections,
            'avatar_reads': r.avatars.loads,
            'nativeRuntime': false,
          };
          final scenario = 'settings-name-credential-$phase';
          await captureDesignSurface(
            t,
            boundaryKey: r.boundary,
            scenario: scenario,
            viewport: view,
            primaryControls: const ['Name'],
            devicePixelRatio: 3,
            evidence: evidence,
          );
          captures.add({
            'flow': 'Settings',
            'screen_id': 'settings',
            'state': 'name-credential-$phase',
            'viewport': view.name,
            'file': '$scenario-${view.name}.png',
            ...evidence,
          });
        }

        expect(r.nameRow(t), 'Main');
        await snapshot('before');
        await r.pause(t);
        expect(r.app.settingsAccountNamePresentation, isNull);
        await snapshot('paused');
        await r.resume(t);
        expect(r.nameRow(t), 'Main');
        expect(r.app.accountNameAvailable, isFalse);
        expect(r.app.signingAccountLabel, 'Account 0');
        expect(r.names.loads, loads);
        expect(r.vault.inspections, inspections);
        expect(r.avatars.loads, avatarReads);
        await snapshot('resumed');
        await t.pumpWidget(const SizedBox.shrink());
      });
    }
    return;
  }

  testWidgets(
    'credential return retains acknowledged Main only in the visible Name row',
    (t) async {
      final r = _Rig();
      await r.mount(t);
      expect(r.nameRow(t), 'Main');
      expect(r.app.accountNameAvailable, isTrue);
      final loads = r.names.loads,
          inspections = r.vault.inspections,
          avatarReads = r.avatars.loads;
      await r.pause(t);
      await r.resume(t);
      expect(r.names.loads, loads);
      expect(r.vault.inspections, inspections);
      expect(r.avatars.loads, avatarReads);
      expect(r.app.accountNameAvailable, isFalse);
      expect(r.app.accountDisplayName, AccountDisplayName.defaultAccount0);
      expect(r.app.signingAccountLabel, 'Account 0');
      expect(r.app.accountAvatar, AccountAvatar.profile06);
      expect(r.nameRow(t), 'Main');
    },
  );
  testWidgets(
    'credential return retains acknowledged default Account 0 without admission',
    (t) async {
      final r = _Rig();
      await r.mount(t, name: '');
      await r.pause(t);
      await r.resume(t);
      expect(r.nameRow(t), 'Account 0');
      expect(
        r.app.settingsAccountNamePresentation,
        AccountDisplayName.defaultAccount0,
      );
      expect(r.app.accountNameAvailable, isFalse);
      expect(r.names.loads, 1);
    },
  );
  testWidgets(
    'actual background and detach discard the retained Settings name',
    (t) async {
      final r = _Rig();
      await r.mount(t);
      await r.pause(t);
      await r.resume(t);
      expect(
        r.app.settingsAccountNamePresentation,
        AccountDisplayName.fromLocalInput('Main'),
      );
      r.app.onLifecycle(AppLifecycleState.paused);
      await t.pump();
      expect(r.app.settingsAccountNamePresentation, isNull);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.text('Main'), findsNothing);
      r.app.onLifecycle(AppLifecycleState.detached);
      await t.pump();
      expect(r.app.settingsAccountNamePresentation, isNull);
    },
  );
  for (final context in [
    WalletContextKind.passphrase,
    WalletContextKind.unavailable,
  ]) {
    testWidgets('context ${context.name} cannot inherit retained base name', (
      t,
    ) async {
      final r = _Rig();
      await r.mount(t);
      await r.pause(t);
      await r.resume(t);
      r.passphrase.selected = context;
      await r.finish(t, r.app.refreshInventory());
      expect(r.app.settingsAccountNamePresentation, isNull);
      expect(r.nameRow(t), isNot('Main'));
      r.passphrase.selected = WalletContextKind.base;
      r.names.onLoad = () =>
          Future.error(StateError('Synthetic name read failure'));
      await r.finish(t, r.app.refreshInventory());
      expect(r.app.settingsAccountNamePresentation, isNull);
      expect(r.nameRow(t), isNot('Main'));
    });
  }
  testWidgets('name storage failure discards display snapshot', (t) async {
    final r = _Rig();
    await r.mount(t);
    await r.pause(t);
    await r.resume(t);
    r.names.onLoad = () =>
        Future.error(StateError('Synthetic name read failure'));
    await r.finish(t, r.app.refreshAccountName());
    expect(r.app.settingsAccountNamePresentation, isNull);
    expect(r.nameRow(t), 'Couldn’t load. Tap to retry.');
    expect(r.app.accountNameAvailable, isFalse);
  });
  testWidgets('inventory fault discards display snapshot', (t) async {
    final r = _Rig();
    await r.mount(t);
    await r.pause(t);
    await r.resume(t);
    r.vault.onInventory = () =>
        Future.error(StateError('Synthetic inventory failure'));
    await r.finish(t, r.app.refreshInventory());
    expect(r.app.settingsAccountNamePresentation, isNull);
    expect(r.app.accountNameAvailable, isFalse);
    expect(r.app.stage, AppStage.storageBlocked);
    await t.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is VaultListRow &&
            widget.label == 'Name' &&
            widget.value == 'Main',
      ),
      findsNothing,
    );
    expect(find.byType(SettingsScreen), findsNothing);
    expect(find.byType(StorageScreen), findsOneWidget);
    expect(r.app.accountNameAvailable, isFalse);
  });
  testWidgets('uncertain name mutation retires the retained display', (
    t,
  ) async {
    final r = _Rig();
    await r.mount(t);
    await r.pause(t);
    await r.resume(t);
    r.names.onSave = (_) =>
        Future.error(StateError('Synthetic uncertain write'));
    final write = r.app.accountNames.saveLocalInput('Other');
    final rejected = expectLater(write, throwsStateError);
    await t.pumpAndSettle();
    await rejected;
    expect(r.app.settingsAccountNamePresentation, isNull);
    expect(r.app.accountNameAvailable, isFalse);
    expect(r.nameRow(t), isNot('Main'));
  });
  testWidgets(
    'a delayed read after invalidation cannot republish a Settings snapshot',
    (t) async {
      final r = _Rig();
      await r.mount(t);
      await r.pause(t);
      await r.resume(t);
      final delayed = Completer<AccountDisplayName?>();
      r.names.onLoad = () => delayed.future;
      final read = r.app.refreshAccountName();
      await t.pump();
      r.app.onLifecycle(AppLifecycleState.paused);
      delayed.complete(AccountDisplayName.fromLocalInput('Stale'));
      await r.finish(t, read);
      expect(r.app.settingsAccountNamePresentation, isNull);
      expect(r.app.accountNameAvailable, isFalse);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.text('Stale'), findsNothing);
      expect(find.text('Main'), findsNothing);
    },
  );
  testWidgets(
    'empty inventory cannot inherit the previous wallet display snapshot',
    (t) async {
      final r = _Rig();
      await r.mount(t);
      await r.pause(t);
      await r.resume(t);
      r.vault.state = VaultState.empty;
      r.vault.profile = null;
      await r.finish(t, r.app.refreshInventory());
      expect(r.app.settingsAccountNamePresentation, isNull);
      expect(r.app.accountNameAvailable, isFalse);
      expect(r.app.accountNameAvailable, isFalse);
      expect(r.app.stage, AppStage.storageBlocked);
      await t.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is VaultListRow &&
              widget.label == 'Name' &&
              widget.value == 'Main',
        ),
        findsNothing,
      );
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.byType(StorageScreen), findsOneWidget);
    },
  );
  testWidgets('network change retires cached paint before acknowledgement', (
    t,
  ) async {
    final r = _Rig();
    await r.mount(t);
    await r.pause(t);
    await r.resume(t);
    final operation = r.app.switchNetwork(true);
    await t.pump();
    expect(r.networkAck, isNotNull);
    expect(r.app.networkBusy, isTrue);
    expect(r.app.settingsAccountNamePresentation, isNull);
    r.networkAck!.complete({
      'version': 1,
      'network': 2,
      'epoch': signerNetworkState.epoch + 1,
    });
    await r.finish(t, operation);
    expect(r.app.settingsAccountNamePresentation, isNull);
    expect(r.names.loads, 2);
  });
}
