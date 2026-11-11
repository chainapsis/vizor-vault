import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/privacy_events.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

const _token =
    'abababababababababababababababababababababababababababababababab';
const _other =
    'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';

Map<String, Object?> _event({
  String purpose = 'signing',
  String? id,
  String token = _token,
  bool begin = true,
  bool launched = false,
  String reason = 'completed',
  int remainingMs = 120000,
}) => {
  'version': 1,
  'phase': launched
      ? 'launched'
      : begin
      ? 'begin'
      : 'end',
  'purpose': purpose,
  'id': id,
  'token': token,
  if (begin || launched) 'remainingMs': remainingMs else 'reason': reason,
};

final class _Handoffs implements CredentialHandoffEvents {
  final _events = StreamController<CredentialHandoffEvent>.broadcast(
    sync: true,
  );
  @override
  Stream<CredentialHandoffEvent> get credentialHandoffs => _events.stream;

  bool send(Map<String, Object?> value) {
    final event = CredentialHandoffEvent.parse(value);
    if (event == null) return false;
    _events.add(event);
    return event.accepted;
  }

  Future<void> close() => _events.close();
}

final class _QrPreference implements QrAutoCloseService {
  var value = const QrAutoClosePreference(
    enabled: true,
    revision: 1,
    retryRequired: false,
  );
  Future<QrAutoCloseResult> Function()? onSet;

  @override
  Future<QrAutoClosePreference> read() async => value;

  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async {
    if (onSet case final handler?) return handler();
    value = QrAutoClosePreference(
      enabled: enabled,
      revision: expectedRevision + 1,
      retryRequired: false,
    );
    return QrAutoCloseResult(value, QrAutoCloseOutcome.committed);
  }

  @override
  Future<void> cancel(String id) async {}
}

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

VaultInventory _locked() => VaultInventory.fromNative({
  'version': 1,
  'state': 'locked',
  'profile': 'android-strongbox',
  'recoveryEligible': true,
});

final class _Rig {
  _Rig() {
    request.installChannel();
    app = AppController(
      signer,
      passphraseService: passphrase,
      vaultService: vault,
      accountService: account,
      phraseService: phrase,
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      addressService: address,
      addressCameraService: RequestCamera(),
      credentialHandoffEvents: handoffs,
      walletSelectionEvents: walletSelections,
      qrAutoCloseService: qrPreference,
    );
  }

  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final account = RecordingAccountService();
  final phrase = RecordingPhraseService();
  final passphrase = PassphraseFake();
  final address = RecordingAddressService();
  final request = RecordingSharedSpendService();
  final handoffs = _Handoffs();
  final walletSelections = RecordingWalletSelectionEvents();
  final qrPreference = _QrPreference();
  var retirementEpoch = 0;
  late final AppController app;

  void retireWalletSelection() => walletSelections.retire(++retirementEpoch);

  Future<void> reviewing() async {
    await app.refreshInventory();
    await app.openRequestReview();
    final id = app.requests.operationId!;
    request.emitScanReady(id, remainingMs: 120000);
    await _settle();
    request.emitReview(id, remainingMs: 120000);
    expect(app.requests.phase, RequestPhase.reviewing);
  }

  Future<void> dispose() async {
    await app.requests.close();
    await app.addresses.close();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
    await handoffs.close();
    await walletSelections.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('credential events reject unbounded or expanded native payloads', () {
    final valid = _event(id: _other);
    expect(CredentialHandoffEvent.parse(valid), isNotNull);
    for (final patch in <Map<String, Object?>>[
      {'version': 1.0},
      {'purpose': 'account'},
      {'id': null},
      {'id': 'other'},
      {'token': 'AB' * 32},
      {
        'lifetime': {'kind': 'timed', 'remainingMs': 0},
      },
      {
        'lifetime': {'kind': 'timed', 'remainingMs': 120001},
      },
      {
        'lifetime': {'kind': 'timed', 'remainingMs': 1.0},
      },
      {'extra': 'provider context'},
    ]) {
      expect(CredentialHandoffEvent.parse({...valid, ...patch}), isNull);
    }
    expect(CredentialHandoffEvent.parse(_event(purpose: 'entry')), isNotNull);
    expect(
      CredentialHandoffEvent.parse(_event(purpose: 'entry', id: _other)),
      isNull,
    );
    expect(
      CredentialHandoffEvent.parse(
        _event(id: _other, begin: false, reason: 'revoked'),
      ),
      isNotNull,
    );
    expect(
      CredentialHandoffEvent.parse(
        _event(id: _other, begin: false, reason: 'other'),
      ),
      isNull,
    );
  });

  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  test(
    'only the exact native signing ticket bridges a credential Activity',
    () async {
      await rig.reviewing();
      final id = rig.app.requests.operationId!;
      expect(rig.handoffs.send(_event(id: id)), isFalse);
      final reply = Completer<SharedSpendResponse>();
      rig.request.onFinish = (_, _) => reply.future;
      final signing = rig.app.requests.approve();
      await _settle();
      expect(rig.handoffs.send(_event(id: _other)), isFalse);
      expect(rig.handoffs.send(_event(id: id)), isTrue);
      expect(rig.handoffs.send(_event(id: id, launched: true)), isTrue);
      expect(rig.handoffs.send(_event(id: id)), isFalse);
      final frozen = rig.app.requests.review!;

      rig.app.onLifecycle(AppLifecycleState.inactive);
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      await _settle();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.covered, isTrue);
      expect(rig.app.requests.review, same(frozen));
      expect(rig.app.requests.response, isNull);
      expect(rig.request.cancellations, isEmpty);
      expect(
        rig.handoffs.send(_event(id: id, token: _other, begin: false)),
        isFalse,
      );

      final response = await rig.request.response(id, frozen.binding);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      expect(rig.handoffs.send(_event(id: id, begin: false)), isTrue);
      expect(rig.handoffs.send(_event(id: id)), isFalse);
      expect(rig.handoffs.send(_event(id: id, token: _other)), isFalse);
      reply.complete(response);
      await signing;
      expect(rig.app.requests.phase, RequestPhase.responded);
      expect(rig.app.requests.hasCredentialHandoff, isFalse);
      expect(rig.request.approvals, [id]);
    },
  );

  test(
    'QR preference authentication preserves the verified wallet through resume',
    () async {
      await rig.app.refreshInventory();
      await rig.app.qrAutoClose.load();
      rig.app.selectSection(AppSection.settings);
      final reply = Completer<QrAutoCloseResult>();
      rig.qrPreference.onSet = () => reply.future;
      var completed = false;
      final changing = rig.app
          .setQrAutoClose(false)
          .whenComplete(() => completed = true);
      await _settle();
      final id = rig.app.qrAutoClose.operationId!;
      final inspections = rig.vault.inspections;

      expect(
        rig.handoffs.send(_event(purpose: 'qrPreference', id: id)),
        isTrue,
      );
      expect(
        rig.handoffs.send(
          _event(purpose: 'qrPreference', id: id, launched: true),
        ),
        isTrue,
      );
      rig.app.onLifecycle(AppLifecycleState.inactive);
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      expect(
        rig.handoffs.send(
          _event(purpose: 'qrPreference', id: id, begin: false),
        ),
        isTrue,
      );
      reply.complete(
        const QrAutoCloseResult(
          QrAutoClosePreference(
            enabled: false,
            revision: 2,
            retryRequired: false,
          ),
          QrAutoCloseOutcome.committed,
        ),
      );
      await _settle();

      expect(completed, isFalse);
      expect(rig.app.hasLockedVault, isTrue);
      expect(rig.app.hasViewingContext, isTrue);
      expect(rig.vault.inspections, inspections);

      rig.app.onLifecycle(AppLifecycleState.resumed);
      await changing;
      expect(rig.app.qrAutoClose.enabled, isFalse);
      expect(rig.app.hasLockedVault, isTrue);
      expect(rig.app.hasViewingContext, isTrue);
      expect(rig.vault.inspections, inspections);
    },
  );

  testWidgets('a storage fault replaces Settings with its diagnosis', (
    tester,
  ) async {
    rig.vault.state = VaultState.inconsistent;
    rig.vault.profile = null;
    await rig.app.refreshInventory();
    expect(rig.app.stage, AppStage.storageBlocked);
    rig.app.selectSection(AppSection.settings);
    expect(rig.app.section, AppSection.settings);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pump();

    expect(find.byType(StorageScreen), findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(
      vaultControl(VaultSemanticIds.settingsEntry),
      findsNothing,
      reason: 'The blocked-storage Settings row had no reachable destination.',
    );
    expect(find.text('Wallet records do not match'), findsOneWidget);
  });

  test(
    'native-only credential evidence must belong to the current operation',
    () async {
      await rig.app.refreshInventory();
      for (final purpose in [
        'creation',
        'legacySigning',
        'phraseReveal',
        'passphraseOpen',
        'retirement',
      ]) {
        expect(rig.handoffs.send(_event(purpose: purpose)), isFalse);
        expect(
          rig.handoffs.send(_event(purpose: purpose, launched: true)),
          isFalse,
        );
      }
    },
  );

  test(
    'an account disclosure in flight never exempts actual background',
    () async {
      await rig.app.refreshInventory();
      final reply = Completer<AccountDisplay>();
      rig.account.onReveal = () => reply.future;
      rig.app.openAccountReveal();
      rig.app.accountAcknowledged = true;
      final reveal = rig.app.revealAccount();
      await _settle();
      expect(rig.app.accountBusy, isTrue);
      rig.app.onLifecycle(AppLifecycleState.hidden);
      await _settle();
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.account.cancellations, isNotEmpty);
      reply.completeError(const NativeFailure('vault_cancelled'));
      await reveal;
      expect(rig.app.accountDisplay, isNull);
    },
  );

  test('a local QR credential deadline retires cached context without waiting for native END', () async {
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await rig.app.qrAutoClose.load();
    final reply = Completer<QrAutoCloseResult>();
    rig.qrPreference.onSet = () => reply.future;
    final changing = rig.app.setQrAutoClose(false);
    final id = rig.app.qrAutoClose.operationId!;
    expect(
      rig.handoffs.send(
        _event(purpose: 'qrPreference', id: id, remainingMs: 30),
      ),
      isTrue,
    );
    expect(
      rig.handoffs.send(
        _event(
          purpose: 'qrPreference',
          id: id,
          launched: true,
          remainingMs: 30,
        ),
      ),
      isTrue,
    );
    await Future<void>.delayed(const Duration(milliseconds: 45));
    expect(rig.app.hasViewingContext, isFalse);
    expect(
      rig.handoffs.send(
        _event(purpose: 'qrPreference', id: id, launched: true),
      ),
      isFalse,
    );
    reply.complete(
      QrAutoCloseResult(rig.qrPreference.value, QrAutoCloseOutcome.cancelled),
    );
    await changing;
  });

  test('a reserved signing ticket does not exempt actual background', () async {
    await rig.reviewing();
    final id = rig.app.requests.operationId!;
    final reply = Completer<SharedSpendResponse>();
    rig.request.onFinish = (_, _) => reply.future;
    final signing = rig.app.requests.approve();
    await _settle();
    expect(rig.handoffs.send(_event(id: id)), isTrue);
    expect(rig.app.requests.hasLaunchedCredentialHandoff, isFalse);
    rig.app.onLifecycle(AppLifecycleState.hidden);
    await _settle();
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.handoffs.send(_event(id: id, launched: true)), isFalse);
    reply.completeError(const NativeFailure('vault_cancelled'));
    await signing;
    expect(rig.app.requests.response, isNull);
  });

  for (final evidence in ['busy', 'reserved', 'launched']) {
    test(
      'passphrase $evidence preserves only a real bounded credential launch',
      () async {
        await rig.app.refreshInventory();
        final reply = Completer<PassphraseOutcome>();
        rig.passphrase.onLaunch = () => reply.future;
        final opening = rig.app.openPassphraseWallet();
        await _settle();
        expect(rig.app.passphraseBusy, isTrue);
        if (evidence != 'busy') {
          expect(rig.handoffs.send(_event(purpose: 'passphraseOpen')), isTrue);
        }
        if (evidence == 'launched') {
          expect(
            rig.handoffs.send(
              _event(purpose: 'passphraseOpen', launched: true),
            ),
            isTrue,
          );
        }
        rig.app.onLifecycle(AppLifecycleState.hidden);
        rig.app.onLifecycle(AppLifecycleState.paused);
        if (evidence == 'launched') {
          expect(
            rig.handoffs.send(_event(purpose: 'passphraseOpen', begin: false)),
            isTrue,
          );
        }
        rig.passphrase.selected = evidence == 'launched'
            ? WalletContextKind.passphrase
            : WalletContextKind.base;
        reply.complete(PassphraseOutcome.opened);
        await _settle();
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await opening;
        expect(rig.app.hasPassphraseWallet, evidence == 'launched');
        expect(
          CredentialHandoffEvent.parse(_event(purpose: 'accountExport')),
          isNull,
        );
      },
    );
  }

  test(
    'revoke after an expected passphrase pause retires late success',
    () async {
      await rig.app.refreshInventory();
      final reply = Completer<PassphraseOutcome>();
      rig.passphrase.onLaunch = () => reply.future;
      final opening = rig.app.openPassphraseWallet();
      await _settle();
      expect(rig.handoffs.send(_event(purpose: 'passphraseOpen')), isTrue);
      expect(
        rig.handoffs.send(_event(purpose: 'passphraseOpen', launched: true)),
        isTrue,
      );
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      expect(
        rig.handoffs.send(
          _event(purpose: 'passphraseOpen', begin: false, reason: 'revoked'),
        ),
        isTrue,
      );
      rig.passphrase.selected = WalletContextKind.base;
      reply.complete(PassphraseOutcome.opened);
      await _settle();
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await opening;
      expect(rig.app.hasPassphraseWallet, isFalse);
      expect(
        rig.handoffs.send(_event(purpose: 'passphraseOpen', launched: true)),
        isFalse,
      );
    },
  );

  test('authorizing alone does not survive actual background', () async {
    await rig.reviewing();
    final reply = Completer<SharedSpendResponse>();
    rig.request.onFinish = (_, _) => reply.future;
    final signing = rig.app.requests.approve();
    await _settle();
    rig.app.onLifecycle(AppLifecycleState.hidden);
    await _settle();
    reply.completeError(const NativeFailure('vault_cancelled'));
    await signing;
    expect(rig.app.requests.hasOwner, isFalse);
    expect(rig.app.requests.response, isNull);
    expect(rig.app.requests.review, isNull);
  });

  test('completed native authentication can precede Flutter resume', () async {
    await rig.reviewing();
    final id = rig.app.requests.operationId!;
    final reply = Completer<SharedSpendResponse>();
    rig.request.onFinish = (_, _) => reply.future;
    final signing = rig.app.requests.approve();
    await _settle();
    expect(rig.handoffs.send(_event(id: id)), isTrue);
    expect(rig.handoffs.send(_event(id: id, launched: true)), isTrue);
    final binding = rig.app.requests.review!.binding;
    rig.app.onLifecycle(AppLifecycleState.hidden);
    rig.app.onLifecycle(AppLifecycleState.paused);
    expect(rig.handoffs.send(_event(id: id, begin: false)), isTrue);
    expect(rig.app.requests.hasCredentialHandoff, isFalse);
    expect(rig.handoffs.send(_event(id: id, begin: false)), isFalse);
    expect(rig.handoffs.send(_event(id: id, token: _other)), isFalse);
    reply.complete(await rig.request.response(id, binding));
    await _settle();
    expect(rig.app.requests.response, isNull);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await signing;
    expect(rig.app.requests.phase, RequestPhase.responded);
  });

  test(
    'completed signing handoff keeps its deadline until resumed delivery',
    () async {
      await rig.reviewing();
      final id = rig.app.requests.operationId!;
      final reply = Completer<SharedSpendResponse>();
      rig.request.onFinish = (_, _) => reply.future;
      final signing = rig.app.requests.approve();
      await _settle();
      expect(rig.handoffs.send(_event(id: id, remainingMs: 1)), isTrue);
      expect(
        rig.handoffs.send(_event(id: id, launched: true, remainingMs: 1)),
        isTrue,
      );
      final binding = rig.app.requests.review!.binding;
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      expect(rig.handoffs.send(_event(id: id, begin: false)), isTrue);
      reply.complete(await rig.request.response(id, binding));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await signing;
      await _settle();
      expect(rig.app.requests.hasOwner, isFalse);
      expect(rig.app.requests.response, isNull);
      expect(rig.app.requests.hasUnconfirmedResponse, isTrue);
      expect(rig.request.cancellations, [id]);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await _settle();
      expect(rig.app.requests.response, isNull);
    },
  );

  for (final detached in [false, true]) {
    test(
      'a credential ticket cannot survive ${detached ? 'detach' : 'user Home revocation'}',
      () async {
        await rig.reviewing();
        final id = rig.app.requests.operationId!;
        final reply = Completer<SharedSpendResponse>();
        rig.request.onFinish = (_, _) => reply.future;
        final signing = rig.app.requests.approve();
        await _settle();
        expect(rig.handoffs.send(_event(id: id)), isTrue);
        expect(rig.handoffs.send(_event(id: id, launched: true)), isTrue);
        if (detached) {
          rig.app.onLifecycle(AppLifecycleState.detached);
        } else {
          rig.app.onLifecycle(AppLifecycleState.hidden);
          expect(
            rig.handoffs.send(_event(id: id, begin: false, reason: 'revoked')),
            isTrue,
          );
        }
        await _settle();
        reply.completeError(const NativeFailure('vault_cancelled'));
        await signing;
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await _settle();
        expect(rig.app.requests.response, isNull);
        expect(rig.app.requests.review, isNull);
        expect(rig.app.requests.hasCredentialHandoff, isFalse);
        expect(rig.handoffs.send(_event(id: id, begin: false)), isFalse);
        expect(rig.request.cancellations, isEmpty);
        expect(rig.request.terminated, [id]);
      },
    );
  }

  test(
    'credential ticket expiry retires the exact request without extending it',
    () async {
      await rig.reviewing();
      final id = rig.app.requests.operationId!;
      final reply = Completer<SharedSpendResponse>();
      rig.request.onFinish = (_, _) => reply.future;
      final signing = rig.app.requests.approve();
      await _settle();
      expect(rig.handoffs.send(_event(id: id, remainingMs: 1)), isTrue);
      expect(
        rig.handoffs.send(_event(id: id, launched: true, remainingMs: 1)),
        isTrue,
      );
      final cancelled = Completer<void>();
      rig.request.onCancel = (cancelledId) async {
        expect(cancelledId, id);
        cancelled.complete();
      };
      // Observe expiry-triggered cancellation itself, not a 5ms scheduling
      // assumption under concurrent capture and platform build load.
      await cancelled.future.timeout(const Duration(seconds: 2));
      reply.completeError(const NativeFailure('vault_expired'));
      await signing;
      expect(rig.request.cancellations, [id]);
      await rig.app.requests.close();
      expect(rig.app.requests.hasOwner, isFalse);
      expect(rig.app.requests.hasCredentialHandoff, isFalse);
      expect(rig.app.requests.response, isNull);
      expect(rig.handoffs.send(_event(id: id)), isFalse);
    },
  );

  test(
    'cold entry bridges only its current native credential ticket',
    () async {
      final reply = Completer<VaultInventory>();
      rig.vault.onInventory = () async => _locked();
      rig.vault.onInspect = () => reply.future;
      expect(rig.handoffs.send(_event(purpose: 'entry')), isFalse);
      final entry = rig.app.refreshInventory();
      await _settle();
      expect(rig.vault.authenticatedInspections, 1);
      expect(rig.handoffs.send(_event(purpose: 'entry')), isTrue);
      expect(
        rig.handoffs.send(_event(purpose: 'entry', launched: true)),
        isTrue,
      );
      rig.app.onLifecycle(AppLifecycleState.inactive);
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      reply.complete(_locked());
      await _settle();
      expect(rig.app.stage, AppStage.loading);
      expect(rig.app.hasLockedVault, isFalse);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      expect(rig.handoffs.send(_event(purpose: 'entry', begin: false)), isTrue);
      expect(rig.handoffs.send(_event(purpose: 'entry')), isFalse);
      expect(
        rig.handoffs.send(_event(purpose: 'entry', token: _other)),
        isFalse,
      );
      await entry;
      expect(rig.app.stage, AppStage.shell);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );

  test('actual departure invalidates a pending ticket and foreground re-enters once', () async {
    final reply = Completer<VaultInventory>();
    rig.vault.onInventory = () async => _locked();
    rig.vault.onInspect = () => reply.future;
    final entry = rig.app.refreshInventory();
    await _settle();
    expect(rig.handoffs.send(_event(purpose: 'entry')), isTrue);
    expect(rig.handoffs.send(_event(purpose: 'entry', launched: true)), isTrue);
    rig.app.onLifecycle(AppLifecycleState.hidden);
    rig.retireWalletSelection();
    expect(
      rig.handoffs.send(
        _event(purpose: 'entry', begin: false, reason: 'revoked'),
      ),
      isFalse,
    );
    reply.completeError(const NativeFailure('vault_cancelled'));
    await _settle();
    expect(rig.vault.authenticatedInspections, 1);
    expect(rig.app.hasLockedVault, isFalse);

    rig.vault.onInspect = () async => _locked();
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await entry;
    await _settle();
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.hasLockedVault, isTrue);
    expect(rig.vault.walletLocks, 1);
    expect(rig.vault.authenticatedInspections, 2);
    expect(rig.handoffs.send(_event(purpose: 'entry', begin: false)), isFalse);
  });

  test('completed cold handoff retains the original resume deadline', () async {
    final reply = Completer<VaultInventory>();
    rig.vault.onInventory = () async => _locked();
    rig.vault.onInspect = () => reply.future;
    final entry = rig.app.refreshInventory();
    await _settle();
    expect(rig.handoffs.send(_event(purpose: 'entry', remainingMs: 1)), isTrue);
    expect(
      rig.handoffs.send(
        _event(purpose: 'entry', launched: true, remainingMs: 1),
      ),
      isTrue,
    );
    rig.app.onLifecycle(AppLifecycleState.hidden);
    rig.app.onLifecycle(AppLifecycleState.paused);
    expect(rig.handoffs.send(_event(purpose: 'entry', begin: false)), isTrue);
    reply.complete(_locked());
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(rig.app.inventoryBusy, isFalse);
    expect(rig.app.hasLockedVault, isFalse);
    expect(rig.handoffs.send(_event(purpose: 'entry')), isFalse);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await entry;
    await _settle();
    expect(rig.vault.authenticatedInspections, 1);
    expect(rig.app.stage, AppStage.storageBlocked);
  });

  test(
    'an expired cold transition retires a lost reply without blocking retry',
    () async {
      final firstReply = Completer<VaultInventory>();
      final secondReply = Completer<VaultInventory>();
      rig.vault.onInventory = () async => _locked();
      rig.vault.onInspect = () => firstReply.future;
      final firstEntry = rig.app.refreshInventory();
      await _settle();
      expect(
        rig.handoffs.send(_event(purpose: 'entry', remainingMs: 1)),
        isTrue,
      );
      expect(
        rig.handoffs.send(
          _event(purpose: 'entry', launched: true, remainingMs: 1),
        ),
        isTrue,
      );
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      expect(rig.handoffs.send(_event(purpose: 'entry', begin: false)), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await _settle();
      expect(rig.vault.authenticatedInspections, 1);
      rig.vault.onInspect = () => secondReply.future;
      final retry = rig.app.inspectStorage();
      await _settle();
      expect(rig.vault.authenticatedInspections, 2);
      expect(
        rig.handoffs.send(_event(purpose: 'entry', token: _other)),
        isTrue,
      );
      firstReply.completeError(const NativeFailure('vault_cancelled'));
      await firstEntry;
      expect(rig.app.inventoryBusy, isTrue);
      expect(rig.app.hasLockedVault, isFalse);
      secondReply.complete(_locked());
      await retry;
      expect(rig.app.stage, AppStage.shell);
      expect(rig.vault.authenticatedInspections, 2);
    },
  );

  test(
    'the native channel acknowledges only a synchronously accepted ticket',
    () async {
      const channel = MethodChannel('com.chainapsis.seal/native');
      const codec = StandardMethodCodec();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final events = PlatformPrivacyEvents.instance;
      final subscription = events.credentialHandoffs.listen((event) {
        if (event.token == _token) event.accept();
      });
      addTearDown(subscription.cancel);
      Future<Object?> send(Object? arguments) async {
        final response = Completer<Object?>();
        await messenger.handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall('credentialHandoff', arguments)),
          (bytes) => response.complete(codec.decodeEnvelope(bytes!)),
        );
        return response.future;
      }

      expect(await send(_event(id: _other)), {'version': 1, 'accepted': true});
      expect(await send(_event(id: _other, token: _other)), {
        'version': 1,
        'accepted': false,
      });
      expect(
        await send({
          ..._event(id: _other),
          'lifetime': {'kind': 'timed', 'remainingMs': 120001},
        }),
        {'version': 1, 'accepted': false},
      );
    },
  );
}
