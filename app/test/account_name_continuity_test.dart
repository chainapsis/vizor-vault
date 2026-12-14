import 'support/wallet_display_lookup_fake.dart';

import 'package:vizor_vault/core/wallet/wallet_display_identity.dart';

import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';

import 'support/current_account_display_fixture.dart';

import 'package:vizor_vault/core/copy/shell_copy.dart';

import 'dart:ui' show SemanticsAction, Tristate;

import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';

import 'support/credential_operation_actor.dart';

import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/settings/native/experimental_setting_client.dart';

import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'account_name_app_controller_test.dart'
    show RecordingAccountDisplayNameStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/passphrase_fakes.dart';
import 'support/visual_capture_helpers.dart';

class _HeldPreference implements ExperimentalSettingClient {
  Completer<ExperimentalPreference>? pending;
  @override
  Future<ExperimentalPreference> read() async =>
      const ExperimentalPreference(enabled: true);
  @override
  Future<ExperimentalPreference> set({required bool enabled}) {
    pending = Completer<ExperimentalPreference>();
    return pending!.future;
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
  final accounts = RecordingAccountService();
  final qr = _HeldPreference();
  late AppController app;
  late VaultController signer;
  Future<void>? operation;
  Completer<Object?>? networkAck;
  Future<Object?> Function()? onDisplayRead;
  String selectionSession = '0100000000000000';
  int walletCount = 1;

  Future<void> mount(
    WidgetTester t, {
    String name = 'Main',
    PrivacyCoverController? privacy,
  }) async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    mockCredentialMethods(messenger, channel, (call) async {
      if (call.method == 'networkState') {
        return {
          'version': 1,
          'network': 1,
          'epoch': signerNetworkState.epoch + 1,
        };
      }
      if (call.method == 'walletSelectionSession') {
        return {'version': 1, 'session': selectionSession};
      }
      if (call.method == 'selectedWalletDisplayIdentity') {
        throw StateError('Display lookup must use its injected fixture');
      }
      if (call.method == 'selectedWalletSummary') {
        return {'version': 2, 'number': 1, 'count': walletCount};
      }
      if (call.method == 'beginQrPresentation' ||
          call.method == 'endQrPresentation') {
        return {
          'version': 1,
          'id': (call.arguments as Map)['id'],
          'status': call.method == 'beginQrPresentation' ? 'active' : 'ended',
        };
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
      credentialOperations: const TerminalCredentialRunner(),
      vaultService: vault,

      passphraseService: passphrase..sessions = vault.sessions,
      accountService: accounts,
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
      displayLookupClient:
          WalletDisplayLookupFake.withNativeSelection(
              reply: const DisplayProjectionFixture.defaultReply(),
            )
            ..onRead = (_) async {
              if (onDisplayRead != null) {
                return WalletDisplayIdentity.fromNative(
                  (await onDisplayRead!()) as Map<String, Object?>?,
                );
              }
              return DisplayProjectionFixture.defaultReply(
                name: passphrase.selected == WalletContextKind.passphrase
                    ? 'Valiant Pioneer'
                    : 'Moonlit Envoy',
              ).identity;
            },
      oneTimeAddressVerificationService: qr,
    );
    addTearDown(() async {
      app.dispose();
      signer.dispose();
    });
    var ready = false;
    unawaited(app.refreshInventory().then((_) => ready = true));
    for (var i = 0; i < 100 && !ready; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(ready, isTrue);
    app.selectSection(AppSection.settings);
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(Brightness.light),
          darkTheme: buildAppTheme(Brightness.dark),
          themeMode: ThemeMode.system,
          home: ListenableBuilder(
            listenable: app,
            builder: (c, _) {
              final shell = ProductShell(controller: app);
              return privacy == null
                  ? shell
                  : AppPrivacyHost(
                      privacy: privacy,
                      lockFailure: app.privacyLockFailure,
                      child: shell,
                    );
            },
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

  String? nameRow(WidgetTester t) {
    final texts = t.widgetList<Text>(
      find.descendant(
        of: vaultControl(VaultSemanticIds.settingsName),
        matching: find.byType(Text),
      ),
    );
    return texts.isEmpty ? null : texts.first.data;
  }

  Future<void> pause(WidgetTester t) async {
    operation = app.setOneTimeAddressVerification(false);
    await t.pump();
    app.onLifecycle(AppLifecycleState.inactive);
    await t.pump(const Duration(milliseconds: 16));
  }

  Future<void> resume(WidgetTester t) async {
    qr.pending!.complete(const ExperimentalPreference(enabled: true));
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
  for (final (hidden, timeout) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    testWidgets(
      'Settings waits for current name after background hidden=$hidden timeout=$timeout',
      (t) async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final native = CredentialOperationActor();
        final privacy = PrivacyCoverController(native, clearInput: () {});
        final semantics = t.ensureSemantics();
        try {
          addTearDown(() async {
            await t.pumpWidget(const SizedBox.shrink());
            privacy.dispose();
            await native.dispose();
          });
          native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
          final r = _Rig();
          await r.mount(t, privacy: privacy, name: hidden ? 'Main' : '');
          if (hidden) await r.finish(t, r.app.openPassphraseWallet());
          expect(r.nameRow(t), hidden ? 'Valiant Pioneer' : 'Moonlit Envoy');
          expect(privacy.covered, isFalse);
          final delayed = Completer<Object?>();
          var reads = 0;
          r.onDisplayRead = () async {
            if (hidden && !r.app.hasPassphraseWallet) {
              return DisplayProjectionFixture(
                shortId: 'ABCD EF01',
                avatar: 2,
                name: 'Moonlit Envoy',
              ).wire;
            }
            reads++;
            return await delayed.future;
          };
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
          ]) {
            t.binding.handleAppLifecycleStateChanged(state);
            r.app.onLifecycle(state);
            privacy.setForeground(false);
            await t.pump(const Duration(milliseconds: 16));
          }
          const fresh = PrivacyCover(2, 1, PrivacyState.open);
          native.covers.add(fresh);
          r.app.onNativePrivacyCover(fresh);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          r.app.onLifecycle(AppLifecycleState.resumed);
          privacy.setForeground(true);
          for (var frame = 0; frame < 6; frame++) {
            await t.pump(const Duration(milliseconds: 16));
          }
          expect(
            privacy.covered,
            isFalse,
            reason: 'Inspect the real Settings card after the opaque-frame ACK released',
          );
          expect(native.readyCalls, contains(fresh));
          Map<String, Object?> snapshot() {
            final card = vaultControl(VaultSemanticIds.settingsName);
            final data = t.getSemantics(card).getSemanticsData();
            return {
              'texts': t
                  .widgetList<Text>(
                    find.descendant(of: card, matching: find.byType(Text)),
                  )
                  .map((w) => w.data)
                  .toList(),
              'enabled': data.flagsCollection.isEnabled,
              'tap': data.hasAction(SemanticsAction.tap),
              'cover': privacy.covered,
              'label': data.label,
            };
          }

          await t.pump(const Duration(seconds: 1));
          final first = snapshot();
          await t.pump(const Duration(milliseconds: 4500));
          final retry = snapshot();
          if (timeout) {
            await t.pump(const Duration(milliseconds: 4600));
            await t.pump();
            expect(r.passphrase.closures, hasLength(1));
            expect(r.app.hasPassphraseWallet, isFalse);
            delayed.complete(
              DisplayProjectionFixture(
                shortId: 'ABCD EF01',
                avatar: 2,
                name: 'Valiant Pioneer',
              ).wire,
            );
          } else {
            delayed.complete(
              DisplayProjectionFixture(
                shortId: 'ABCD EF01',
                avatar: 2,
                name: hidden ? 'Valiant Pioneer' : 'Moonlit Envoy',
              ).wire,
            );
          }
          await t.pumpAndSettle();
          expect(
            r.nameRow(t),
            hidden ? (timeout ? 'Main' : 'Valiant Pioneer') : 'Moonlit Envoy',
          );
          expect(reads, 2);
          expect(privacy.covered, isFalse);
          for (final observed in [first, retry]) {
            expect(observed['cover'], isFalse);
            expect(
              observed['texts'],
              isEmpty,
              reason: 'Loading has no empty, old or fallback title in either account kind',
            );
            expect(observed['enabled'], Tristate.isFalse);
            expect(observed['tap'], isFalse);
            expect(observed['label'], ShellCopy.loading);
          }
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  for (final failed in [false, true]) {
    testWidgets(
      'base persona blocks unnamed Home QR and receive after return failed=$failed',
      (t) async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final r = _Rig();
        final native = CredentialOperationActor();
        final privacy = PrivacyCoverController(native, clearInput: () {});
        native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
        addTearDown(() async {
          await t.pumpWidget(const SizedBox.shrink());
          privacy.dispose();
          await native.dispose();
        });
        await r.mount(t, name: '', privacy: privacy);
        r.accounts.onReveal = () async => AccountDisplay.fromNative(
          currentAccountDisplayFixture(),
          lifetime: const UntimedQrLifetime(),
        );
        r.accounts.onReceiveAddressReveal = () async =>
            AccountDisplay.fromReceiveAddress({
              'ok': true,
              'kind': 'receiveAddress',
              'network': kSignerNetwork,
              'address':
                  '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'a' * 76}',
              'frame': {'size': 21, 'modules': '1' * 441},
            }, lifetime: const UntimedQrLifetime());
        r.app.selectSection(AppSection.home);
        await t.pumpAndSettle();
        expect(find.text('Moonlit Envoy'), findsWidgets);
        final pending = Completer<Object?>();
        var reads = 0;
        r.onDisplayRead = () async {
          reads++;
          if (failed) throw PlatformException(code: 'vault_inactive');
          return await pending.future;
        };
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
          r.app.onLifecycle(state);
          privacy.setForeground(false);
          await t.pump(const Duration(milliseconds: 16));
        }
        const fresh = PrivacyCover(2, 1, PrivacyState.open);
        native.covers.add(fresh);
        r.app.onNativePrivacyCover(fresh);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        r.app.onLifecycle(AppLifecycleState.resumed);
        privacy.setForeground(true);
        for (var frame = 0; frame < 6; frame++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.pump(const Duration(seconds: 1));
        expect(privacy.covered, isFalse);
        expect(native.readyCalls, contains(fresh));
        final homeName = vaultControl(VaultSemanticIds.homeWalletName);
        final names = t
            .widgetList<Text>(
              find.descendant(of: homeName, matching: find.byType(Text)),
            )
            .map((w) => w.data)
            .toList();
        final connect = vaultControl(VaultSemanticIds.homeConnectWallet);
        if (connect.evaluate().isNotEmpty) {
          await t.ensureVisible(connect);
          await t.tap(connect);
          await t.pumpAndSettle();
        }
        final reveal = vaultControl(VaultSemanticIds.accountExportApprove);
        if (reveal.evaluate().isNotEmpty) {
          await t.ensureVisible(reveal);
          await t.tap(reveal);
          await t.pumpAndSettle();
        }
        final qrCalls = r.accounts.reveals.length;
        final metadata = find
            .byKey(const ValueKey('account-share-metadata'))
            .evaluate()
            .isNotEmpty;
        if (r.app.stage == AppStage.accountReveal) {
          await r.finish(t, r.app.closeAccountReveal());
        }
        final address = vaultControl(VaultSemanticIds.homeShowMyAddress);
        if (address.evaluate().isNotEmpty) {
          await t.ensureVisible(address);
          await t.tap(address);
          await t.pumpAndSettle();
        }
        final addressCalls = r.accounts.receiveAddressReveals.length;
        if (r.app.stage == AppStage.accountReveal) {
          await r.finish(t, r.app.closeAccountReveal());
        }
        r.onDisplayRead = null;
        if (!pending.isCompleted) {
          pending.complete(
            DisplayProjectionFixture(
              shortId: 'ABCD EF01',
              avatar: 2,
              name: 'Moonlit Envoy',
            ).wire,
          );
        }
        await r.finish(t, r.app.refreshInventory());
        await t.pumpAndSettle();
        expect(
          names,
          isNot(contains('')),
          reason: 'The visible Home title cannot be empty while a persona is unavailable',
        );
        expect(qrCalls, 0);
        expect(addressCalls, 0);
        expect(metadata, isFalse);
        if (failed) {
          expect(
            reads,
            2,
            reason: 'Only the required persona lookup retries once',
          );
        }
        expect(r.app.homeWalletName, 'Moonlit Envoy');
        expect(find.text('Moonlit Envoy'), findsWidgets);
        expect(r.app.homeAccessUnavailable, isFalse);
      },
    );
  }
  testWidgets(
    'a named base profile stays usable after an optional display failure',
    (t) async {
      final r = _Rig();
      var reads = 0;
      r.onDisplayRead = () async {
        reads++;
        throw PlatformException(code: 'vault_inactive');
      };
      await r.mount(t, name: 'Main');
      await t.pump(const Duration(seconds: 20));
      expect(r.nameRow(t), 'Main');
      final semantics = t.ensureSemantics();
      try {
        final data = t
            .getSemantics(vaultControl(VaultSemanticIds.settingsName))
            .getSemanticsData();
        expect(data.flagsCollection.isEnabled, Tristate.isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(
          reads,
          2,
          reason: 'Optional ID/avatar failure retries once without hiding the saved alias',
        );
      } finally {
        semantics.dispose();
      }
    },
  );
  testWidgets(
    'full vault count stays disabled while optional display retries',
    (t) async {
      final r = _Rig()..walletCount = 5;
      r.vault.capacityReachedValue = true;
      final retry = Completer<Object?>();
      var reads = 0;
      r.onDisplayRead = () async {
        reads++;
        if (reads == 1) throw PlatformException(code: 'vault_inactive');
        return await retry.future;
      };
      await r.mount(t, name: 'Main');
      final semantics = t.ensureSemantics();
      try {
        final row = vaultControl(VaultSemanticIds.settingsAddWallet);
        await t.ensureVisible(row);
        await t.pump(const Duration(seconds: 1));
        expect(reads, 2);
        expect(r.nameRow(t), 'Main');
        expect(r.app.canOpenAccountReveal, isTrue);
        expect(r.app.walletDisplayIdentity, isNull);
        expect(find.text('5 of 5'), findsOneWidget);
        final data = t.getSemantics(row).getSemanticsData();
        expect(data.flagsCollection.isEnabled, Tristate.isFalse);
        expect(data.hasAction(SemanticsAction.tap), isFalse);
        expect(
          find.ancestor(
            of: row,
            matching: find.byWidgetPredicate(
              (w) =>
                  (w is AnimatedOpacity && w.opacity == .4) ||
                  (w is Opacity && w.opacity == .4),
            ),
          ),
          findsOneWidget,
        );
        await t.tap(row);
        await t.pump();
        expect(row, findsOneWidget);
        expect(find.text('5 of 5'), findsOneWidget);
        retry.complete(
          DisplayProjectionFixture(
            shortId: 'ABCD EF01',
            avatar: 2,
            name: 'Moonlit Envoy',
          ).wire,
        );
        await t.pumpAndSettle();
        expect(reads, 2);
        expect(r.nameRow(t), 'Main');
        expect(r.app.walletDisplayIdentity!.shortId, 'ABCD EF01');
        expect(r.app.accountAvatar, AccountAvatar.profile06);
        expect(find.text('5 of 5'), findsOneWidget);
        expect(
          t.getSemantics(row).getSemanticsData().flagsCollection.isEnabled,
          Tristate.isFalse,
        );
      } finally {
        semantics.dispose();
      }
    },
  );
  for (final timeout in [false, true]) {
    testWidgets(
      'optional display lookup recovers without changing saved alias timeout=$timeout',
      (t) async {
        final r = _Rig();
        r.avatars.stored = null;
        final first = Completer<Object?>();
        final retry = Completer<Object?>();
        var reads = 0;
        r.onDisplayRead = () async {
          reads++;
          if (reads == 1) {
            if (!timeout) throw PlatformException(code: 'vault_inactive');
            return await first.future;
          }
          return await retry.future;
        };
        await r.mount(t, name: 'Main');
        expect(r.nameRow(t), 'Main');
        expect(r.app.canOpenAccountReveal, isTrue);
        expect(r.app.walletDisplayIdentity, isNull);
        expect(r.app.accountAvatar, isNull);
        expect(find.text('ABCD EF01'), findsNothing);
        if (timeout) {
          await t.pump(const Duration(seconds: 5));
          await t.pump();
        }
        expect(reads, 2);
        expect(r.nameRow(t), 'Main');
        expect(
          t
              .widget<Semantics>(vaultControl(VaultSemanticIds.settingsName))
              .properties
              .enabled,
          isTrue,
        );
        expect(find.text(ShellCopy.couldnTLoadTapToRetry), findsNothing);
        retry.complete(
          DisplayProjectionFixture(
            shortId: 'ABCD EF01',
            avatar: 2,
            name: 'Moonlit Envoy',
          ).wire,
        );
        await t.pumpAndSettle();
        expect(r.nameRow(t), 'Main');
        expect(find.text('ABCD EF01'), findsOneWidget);
        expect(r.app.accountAvatar, AccountAvatar.profile02);
        expect(r.app.canOpenAccountReveal, isTrue);
        if (!first.isCompleted) {
          first.complete(
            DisplayProjectionFixture(
              shortId: '1111 2222',
              avatar: 3,
              name: 'Late Persona',
            ).wire,
          );
        }
        await t.pumpAndSettle();
        expect(r.app.walletDisplayIdentity!.shortId, 'ABCD EF01');
        expect(r.app.accountAvatar, AccountAvatar.profile02);
      },
    );
  }
  testWidgets(
    'optional display lookup stops after two timeouts with alias still usable',
    (t) async {
      final r = _Rig();
      var reads = 0;
      r.onDisplayRead = () {
        reads++;
        return Completer<Object?>().future;
      };
      await r.mount(t, name: 'Main');
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      await t.pump(const Duration(seconds: 5));
      await t.pump(const Duration(seconds: 20));
      expect(reads, 2);
      expect(r.nameRow(t), 'Main');
      expect(r.app.canOpenAccountReveal, isTrue);
      expect(r.app.walletDisplayIdentity, isNull);
      expect(find.text(ShellCopy.couldnTLoadTapToRetry), findsNothing);
    },
  );
  for (final invalidate in ['activity', 'context', 'epoch']) {
    testWidgets('optional display retry cannot cross $invalidate retirement', (
      t,
    ) async {
      final r = _Rig();
      final first = Completer<Object?>();
      var reads = 0;
      r.onDisplayRead = () {
        reads++;
        return first.future;
      };
      await r.mount(t, name: 'Main');
      expect(reads, 1);
      Future<void>? locking;
      Completer<void>? lockAck;
      if (invalidate == 'activity') {
        r.app.onLifecycle(AppLifecycleState.paused);
      } else if (invalidate == 'context') {
        r.passphrase.selected = WalletContextKind.unavailable;
      } else {
        final epoch = r.app.walletPresentationEpoch;
        lockAck = Completer<void>();
        r.vault.onLock = () => lockAck!.future;
        locking = r.app.lockWallet();
        await t.pump();
        expect(r.app.walletPresentationEpoch, greaterThan(epoch));
      }
      first.completeError(PlatformException(code: 'vault_inactive'));
      await t.pumpAndSettle();
      expect(reads, 1);
      expect(r.app.walletDisplayIdentity, isNull);
      if (locking != null) {
        lockAck!.complete();
        await r.finish(t, locking);
      }
    });
  }
  testWidgets('a failed required base persona exposes a working retry', (
    t,
  ) async {
    final r = _Rig();
    var reads = 0;
    r.onDisplayRead = () async {
      reads++;
      throw PlatformException(code: 'vault_inactive');
    };
    await r.mount(t, name: '');
    expect(reads, 2);
    expect(find.text(ShellCopy.couldnTLoadTapToRetry), findsOneWidget);
    r.onDisplayRead = null;
    await t.tap(vaultControl(VaultSemanticIds.settingsName));
    await t.pumpAndSettle();
    expect(r.nameRow(t), 'Moonlit Envoy');
    expect(r.app.canOpenAccountReveal, isTrue);
  });
  WalletSelectionController.observe('0100000000000000');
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
      testWidgets('Name cancellation capture ${view.name}', (t) async {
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
          final scenario = 'settings-name-cancellation-$phase';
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
            'state': 'name-cancellation-$phase',
            'viewport': view.name,
            'file': '$scenario-${view.name}.png',
            ...evidence,
          });
        }

        expect(r.nameRow(t), 'Main');
        await snapshot('before');
        await r.pause(t);
        expect(r.nameRow(t), 'Main');
        await snapshot('paused');
        await r.resume(t);
        expect(r.nameRow(t), 'Main');
        expect(r.app.accountNameAvailable, isTrue);
        expect(r.app.signingAccountLabel, 'Main');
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
    'cancelled preference change retains the acknowledged Main name',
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
      expect(r.app.accountNameAvailable, isTrue);
      expect(
        r.app.accountDisplayName,
        AccountDisplayName.fromLocalInput('Main'),
      );
      expect(r.app.signingAccountLabel, 'Main');
      expect(r.app.accountAvatar, AccountAvatar.profile06);
      expect(r.nameRow(t), 'Main');
    },
  );
  testWidgets(
    'cancelled preference change retains the default Account 0 state',
    (t) async {
      final r = _Rig();
      await r.mount(t, name: '');
      await r.pause(t);
      await r.resume(t);
      expect(r.nameRow(t), r.app.homeWalletName);
      expect(r.app.accountNames.value.isDefault, isTrue);
      expect(r.app.signingAccountLabel, 'Moonlit Envoy');
      expect(r.app.settingsAccountNamePresentation, isNull);
      expect(r.app.accountNameAvailable, isTrue);
      expect(r.names.loads, 1);
    },
  );
  testWidgets('actual background and detach discard the Settings name', (
    t,
  ) async {
    final r = _Rig();
    await r.mount(t);
    await r.pause(t);
    await r.resume(t);
    expect(r.nameRow(t), 'Main');
    r.app.onLifecycle(AppLifecycleState.paused);
    await t.pump();
    expect(r.app.settingsAccountNamePresentation, isNull);
    // Approved grace behaviour retains public Settings while invalidating stale reads.
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Main'), findsNothing);
    r.app.onLifecycle(AppLifecycleState.detached);
    await t.pump();
    expect(r.app.settingsAccountNamePresentation, isNull);
  });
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
      // A stale name must stay discarded even though approved grace navigation keeps Settings.
      expect(find.byType(SettingsScreen), findsOneWidget);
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
  testWidgets('optional display retry cannot cross the captured selection', (
    t,
  ) async {
    final r = _Rig();
    final first = Completer<Object?>();
    var reads = 0;
    r.onDisplayRead = () async {
      reads++;
      if (reads == 1) return await first.future;
      return DisplayProjectionFixture(
        shortId: '1111 2222',
        avatar: 3,
        name: 'Another Slot',
      ).wire;
    };
    await r.mount(t, name: 'Main');
    r.selectionSession = '0200000000000000';
    WalletSelectionController.observe(r.selectionSession);
    first.completeError(PlatformException(code: 'vault_inactive'));
    await t.pumpAndSettle();
    expect(reads, 1);
    expect(r.app.walletDisplayIdentity, isNull);
  });
}
