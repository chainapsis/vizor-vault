import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';

import 'support/credential_operation_actor.dart';

String sessionAfter(String? value) {
  final previous = value ?? '0000000000000000';
  final bigEndian = List.generate(
    8,
    (i) => previous.substring((7 - i) * 2, (8 - i) * 2),
  ).join();
  final next = (BigInt.parse(bigEndian, radix: 16) + BigInt.one)
      .toRadixString(16)
      .padLeft(16, '0');
  return List.generate(
    8,
    (i) => next.substring((7 - i) * 2, (8 - i) * 2),
  ).join();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('terminal adoption publishes the exact session and rejects selection replacement', () async {
    final r = RetirementRig();
    addTearDown(r.dispose);
    await r.app.refreshInventory();
    final initial = sessionAfter(WalletSelectionController.latest);
    final committed = sessionAfter(initial),
        foreign = sessionAfter(committed),
        staleSession = sessionAfter(foreign);
    WalletSelectionController.observe(initial);
    final current = r.app.credentialContext(CredentialFlow.unlock);
    expect(
      current.accept!(
        CredentialResult(CredentialOutcome.completed, committed, false, null),
      ),
      isTrue,
    );
    expect(WalletSelectionController.latest, committed);
    final stale = r.app.credentialContext(CredentialFlow.unlock);
    WalletSelectionController.observe(foreign);
    expect(
      stale.accept!(
        CredentialResult(
          CredentialOutcome.completed,
          staleSession,
          false,
          null,
        ),
      ),
      isFalse,
    );
    expect(WalletSelectionController.latest, foreign);
    WalletSelectionController.observe(null);
  });

  test(
    'a caller without its private owner cannot adopt a completed result',
    () async {
      final r = RetirementRig();
      addTearDown(r.dispose);
      await r.app.refreshInventory();
      final selection = WalletSelectionController.latest;
      final context = r.app.credentialContext(CredentialFlow.account);
      expect(
        context.accept!(
          const CredentialResult(
            CredentialOutcome.completed,
            null,
            false,
            null,
          ),
        ),
        isFalse,
      );
      expect(WalletSelectionController.latest, selection);
      WalletSelectionController.observe(null);
    },
  );
  test('background grace restores Home only after native context readback without a new credential', () async {
    final r = RetirementRig();
    addTearDown(r.dispose);
    await r.app.refreshInventory();
    expect(r.app.stage, AppStage.shell);
    final entries = r.vault.authenticatedInspections;
    r.app.onLifecycle(AppLifecycleState.inactive);
    r.app.onLifecycle(AppLifecycleState.paused);
    expect(r.app.hasViewingContext, isFalse);
    final context = Completer<WalletContextKind>();
    r.passphrase.onContext = () => context.future;
    r.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(r.app.hasViewingContext, isFalse);
    expect(r.vault.authenticatedInspections, entries);
    context.complete(WalletContextKind.base);
    await settle();
    expect(r.app.stage, AppStage.shell);
    expect(r.app.hasViewingContext, isTrue);
    expect(r.vault.authenticatedInspections, entries);
  });

  test('native retirement during background grace still requires fresh credential entry', () async {
    final r = RetirementRig();
    addTearDown(r.dispose);
    await r.app.refreshInventory();
    final entries = r.vault.authenticatedInspections;
    r.app.onLifecycle(AppLifecycleState.paused);
    r.walletSelections.retire(1);
    r.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(r.vault.authenticatedInspections, entries + 1);
  });

  test(
    'unconfirmed grace readback uses confirmed Lock instead of cached Home',
    () async {
      final r = RetirementRig();
      addTearDown(r.dispose);
      await r.app.refreshInventory();
      final entries = r.vault.authenticatedInspections;
      r.app.onLifecycle(AppLifecycleState.paused);
      r.passphrase.selected = WalletContextKind.unavailable;
      r.vault.onEntry = () async {
        r.passphrase.selected = WalletContextKind.base;
        return VaultEntryOpened(await r.vault.inventory());
      };
      r.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      await settle();
      expect(r.vault.walletLocks, 1);
      expect(r.vault.authenticatedInspections, entries + 1);
      expect(r.app.hasViewingContext, isTrue);
    },
  );

  test(
    'late grace readback cannot restore a native-retired selection',
    () async {
      final r = RetirementRig();
      addTearDown(r.dispose);
      await r.app.refreshInventory();
      r.app.onLifecycle(AppLifecycleState.paused);
      final context = Completer<WalletContextKind>();
      r.passphrase.onContext = () => context.future;
      r.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      final newEntry = Completer<VaultEntryResult>();
      r.vault.onEntry = () => newEntry.future;
      r.walletSelections.retire(1);
      context.complete(WalletContextKind.base);
      await settle();
      expect(r.app.hasViewingContext, isFalse);
      expect(r.vault.walletLocks, 1);
      r.passphrase.onContext = null;
      newEntry.complete(VaultEntryOpened(await r.vault.inventory()));
      await settle();
      expect(r.app.hasViewingContext, isTrue);
    },
  );
  test('PIN terminal and later summary session reach Settings success without a frame ACK', () async {
    final r = RetirementRig();
    addTearDown(r.dispose);
    await r.app.refreshInventory();
    r.app.selectSection(AppSection.settings);
    final initial = sessionAfter(WalletSelectionController.latest),
        committed = sessionAfter(initial);
    WalletSelectionController.observe(initial);
    final native = CredentialOperationActor();
    final credentials = CredentialRouteController(
      native,
      contextFor: r.app.credentialContext,
    );
    addTearDown(() async {
      credentials.dispose();
      await native.dispose();
    });
    final capture = Completer<Object?>();
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'walletSelectionSession') return capture.future;
      if (call.method == 'selectedWalletSummary') {
        return {'version': 2, 'number': 1, 'count': 1};
      }
      return null;
    });
    native.terminal = CredentialResult(
      CredentialOutcome.completed,
      committed,
      false,
      null,
    );
    r.vault.onChangePasscode = (_) async {
      final operation = 'b' * 64;
      await credentials.run(
        operation,
        CredentialFlow.change,
        () async => native.need(operation, purpose: CredentialPurpose.current),
      );
      return PasscodeChangeOutcome.changed;
    };
    final changing = r.app.changeVaultCredential();
    await settle();
    expect(credentials.frame, isNotNull);
    await credentials.submit(
      SecretPayload.pin(Uint8List.fromList(List.filled(6, 49))),
    );
    await changing;
    // The public result settles before the presentation continuation retires
    // its cleared credential frame; no native display ACK is involved.
    await settle();
    expect(credentials.frame, isNull);
    expect(r.app.busy, isFalse);
    expect(r.app.stage, AppStage.shell);
    expect(r.app.section, AppSection.settings);
    expect(r.app.walletSecurityMessage, AppMessage.vaultCredentialChanged);
    expect(WalletSelectionController.latest, committed);
    capture.complete({'version': 1, 'session': committed});
    await settle();
    expect(credentials.frame, isNull);
    expect(r.app.busy, isFalse);
    expect(native.readyCalls, isEmpty);
    expect(native.revokes, 0);
  });
}
