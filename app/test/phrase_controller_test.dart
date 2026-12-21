import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/address_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/account_avatar_fakes.dart';
import 'account_name_app_controller_test.dart'
    show RecordingAccountDisplayNameStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppController app;
  late VaultController signer;
  late RecordingPhraseService phrase;
  late MemoryVaultService vault;
  var disposed = false;
  setUp(() {
    disposed = false;
    signer = VaultController(CustodyObservationNative());
    phrase = RecordingPhraseService();
    vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    app = AppController(
      signer,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      phraseService: phrase,
      vaultService: vault,

      accountService: RecordingAccountService(),
      addressService: RecordingAddressService(),
      sharedSpendService: RecordingSharedSpendService(),
    );
  });
  tearDown(() {
    if (!disposed) app.dispose();
    signer.dispose();
  });
  Future<void> open() async {
    await app.refreshInventory();
    app.openPhraseView();
  }

  for (final (code, message) in [
    ('vault_unavailable', AppMessage.phraseIncompleteActive),
    ('vault_context_changed', AppMessage.phraseIncompleteActive),
    (
      'vault_biometric_policy_changed_face_id',
      AppMessage.biometricPolicyChangedFaceId,
    ),
  ]) {
    test('phrase refusal preserves guidance: $code', () async {
      await open();
      phrase.onLaunch = () => Future.error(NativeFailure(code));
      app.acknowledgePhrase(true);
      await app.launchPhraseView();
      expect(app.phraseMessage, message);
    });
  }

  test('deliberate native keypad cancellation returns to Settings without a problem', () async {
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    app.openPhraseView();
    phrase.onLaunch = () async => PhraseOutcome.cancelled;
    app.acknowledgePhrase(true);
    await app.launchPhraseView();
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.phraseMessage, isNull);
    expect(app.storageProblem.primaryPhraseCode, isNull);
    expect(app.busy, isFalse);
  });

  test('a hidden native phrase return reloads name and avatar after restoring Settings', () async {
    app.dispose();
    final names = RecordingAccountDisplayNameStore();
    final avatars = MemoryAvatarStore();
    app = AppController(
      signer,
      vaultService: vault,

      passphraseService: PassphraseFake(sessions: vault.sessions),
      phraseService: phrase,
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
    );
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    app.openPhraseView();
    final returned = Completer<PhraseOutcome>();
    phrase.onLaunch = () => returned.future;
    app.acknowledgePhrase(true);
    final viewing = app.launchPhraseView();
    await Future<void>.delayed(Duration.zero);
    final initialNameLoads = names.loads;
    final initialAvatarLoads = avatars.loads;
    app.onLifecycle(AppLifecycleState.hidden);
    app.onLifecycle(AppLifecycleState.resumed);
    returned.complete(PhraseOutcome.closed);
    await viewing;
    expect(app.stage, AppStage.shell);
    expect(names.loads, greaterThan(initialNameLoads));
    expect(avatars.loads, greaterThan(initialAvatarLoads));
  });

  NativeSupportDiagnostic diagnostic(String phase, String reason) =>
      NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': phase,
        'reason': reason,
      });

  test(
    'only locked storage and fresh deliberate acknowledgement can launch',
    () async {
      vault.state = VaultState.empty;
      vault.profile = null;
      await app.refreshInventory();
      await app.begin();
      await app.inspectProtection();
      app.openPhraseView();
      expect(app.stage, AppStage.protection);
      vault.state = VaultState.locked;
      vault.profile = 'android-strongbox';
      await open();
      expect(app.stage, AppStage.phraseView);
      await app.launchPhraseView();
      expect(phrase.launches, isEmpty);
      app.acknowledgePhrase(true);
      await app.launchPhraseView();
      expect(phrase.launches.single, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(app.phraseMessage, isNull);
      expect(app.phraseAcknowledged, isFalse);
      expect(app.stage, AppStage.shell);
      await app.launchPhraseView();
      expect(phrase.launches, hasLength(1));
    },
  );

  test('a native view blocks other custody and inventory until acknowledged closure', () async {
    await open();
    app.acknowledgePhrase(true);
    final result = Completer<PhraseOutcome>();
    phrase.onLaunch = () => result.future;
    final viewing = app.launchPhraseView();
    await Future<void>.delayed(Duration.zero);
    final inspections = vault.inspections;
    await app.refreshInventory();
    app.openAccountReveal();
    await app.openRequestReview();
    expect(app.stage, AppStage.phraseView);
    expect(vault.inspections, inspections);
    result.complete(PhraseOutcome.closed);
    await viewing;
    expect(vault.inspections, greaterThan(inspections));
    expect(app.busy, isFalse);
  });

  test('inactive authentication completion waits for active inventory without reusing consent', () async {
    await open();
    app.acknowledgePhrase(true);
    final result = Completer<PhraseOutcome>();
    phrase.onLaunch = () => result.future;
    final viewing = app.launchPhraseView();
    await Future<void>.delayed(Duration.zero);
    app.setActive(false);
    result.complete(PhraseOutcome.cancelled);
    await Future<void>.delayed(Duration.zero);
    expect(app.phraseBusy, isTrue);
    app.setActive(true);
    await viewing;
    expect(app.phraseBusy, isFalse);
    expect(app.phraseAcknowledged, isFalse);
  });

  test('ambiguous native output requires exact cancellation and unknown cleanup blocks storage', () async {
    await open();
    app.acknowledgePhrase(true);
    phrase.onLaunch = () =>
        Future.error(const NativeFailure('invalid_phrase_result'));
    phrase.onCancel = () => Future.error(const NativeFailure('vault_storage'));
    await app.launchPhraseView();
    expect(phrase.cancellations, phrase.launches);
    expect(app.stage, AppStage.storageBlocked);
    await app.refreshInventory();
    expect(app.stage, AppStage.storageBlocked);
    app.openPhraseView();
    expect(app.stage, AppStage.storageBlocked);
  });

  test(
    'primary cancellation diagnostic survives a downstream inventory failure',
    () async {
      await open();
      app.acknowledgePhrase(true);
      phrase.onLaunch = () => Future.error(
        NativeFailure(
          'vault_cancelled',
          diagnostic: diagnostic('protected-postcheck', 'viewing-internal'),
        ),
      );
      vault.onInventory = () => Future.error(
        NativeFailure(
          'vault_inventory_unavailable',
          diagnostic: diagnostic('inventory', 'viewing-absent'),
        ),
      );

      await app.launchPhraseView();

      expect(
        AppCopy.optional(app.phraseMessage),
        'Secret passphrase viewing did not complete. Try again while this app is active.',
      );
      expect(phrase.cancellations, isEmpty);
      expect(app.stage, AppStage.storageBlocked);
      final problem = app.storageProblem;
      expect(problem.title, 'Storage could not be checked');
      expect(problem.primaryPhraseCode, 'vault_cancelled');
      expect(problem.primaryPhraseDiagnostic?.phase, 'protected-postcheck');
      expect(problem.primaryPhraseDiagnostic?.reason, 'viewing-internal');
      expect(problem.inspectionCode, VaultInspectionCode.channelUnavailable);
      expect(problem.inventoryDiagnostic?.phase, 'inventory');
      expect(problem.inventoryDiagnostic?.reason, 'viewing-absent');
    },
  );

  test('verified inventory clears primary context before a later unrelated failure', () async {
    await open();
    app.acknowledgePhrase(true);
    phrase.onLaunch = () => Future.error(
      NativeFailure(
        'provider-private-code',
        diagnostic: diagnostic('phrase-presentation', 'native'),
      ),
    );
    vault.onInventory = () => Future.error(
      NativeFailure(
        'vault_inventory_unavailable',
        diagnostic: diagnostic('inventory', 'viewing-pending'),
      ),
    );
    await app.launchPhraseView();
    expect(app.storageProblem.primaryPhraseCode, 'phrase_unavailable');

    vault.onInventory = null;
    await app.refreshInventory();
    expect(app.storageProblem.primaryPhraseCode, isNull);
    expect(app.storageProblem.primaryPhraseDiagnostic, isNull);

    vault.onInventory = () => Future.error(
      NativeFailure(
        'vault_inventory_unavailable',
        diagnostic: diagnostic('inventory', 'viewing-absent'),
      ),
    );
    await app.refreshInventory();
    expect(app.storageProblem.primaryPhraseCode, isNull);
    expect(app.storageProblem.inventoryDiagnostic?.reason, 'viewing-absent');
  });

  test(
    'healthy automatic inventory keeps phrase failure until route close',
    () async {
      await open();
      app.acknowledgePhrase(true);
      phrase.onLaunch = () => Future.error(
        NativeFailure(
          'provider-private-code',
          diagnostic: diagnostic('protected-attributes', 'IOS-A03'),
        ),
      );

      await app.launchPhraseView();

      expect(app.stage, AppStage.phraseView);
      expect(app.storageProblem.primaryPhraseCode, 'phrase_unavailable');
      expect(
        app.storageProblem.primaryPhraseDiagnostic?.phase,
        'protected-attributes',
      );
      expect(app.storageProblem.primaryPhraseDiagnostic?.reason, 'IOS-A03');

      await app.closePhraseView();
      expect(app.stage, AppStage.shell);
      expect(app.storageProblem.primaryPhraseCode, isNull);
      expect(app.storageProblem.primaryPhraseDiagnostic, isNull);
    },
  );

  test(
    'same-route retry clears retained support failure while pending',
    () async {
      await open();
      app.acknowledgePhrase(true);
      phrase.onLaunch = () => Future.error(
        NativeFailure(
          'vault_cancelled',
          diagnostic: diagnostic('phrase-presentation', 'view-detached'),
        ),
      );
      vault.onInventory = () =>
          Future.error(const NativeFailure('vault_inventory_unavailable'));
      await app.launchPhraseView();
      expect(app.storageProblem.primaryPhraseCode, 'vault_cancelled');

      vault.onInventory = null;
      await app.refreshInventory();
      app.openPhraseView();
      final replacement = Completer<PhraseOutcome>();
      phrase.onLaunch = () => replacement.future;
      app.acknowledgePhrase(true);
      final pending = app.launchPhraseView();
      await Future<void>.delayed(Duration.zero);
      expect(app.storageProblem.primaryPhraseCode, isNull);
      expect(app.storageProblem.primaryPhraseDiagnostic, isNull);
      replacement.complete(PhraseOutcome.closed);
      await pending;
    },
  );

  test(
    'same-route retry retains its support failure until the next launch',
    () async {
      await open();
      app.acknowledgePhrase(true);
      phrase.onLaunch = () => Future.error(
        NativeFailure(
          'vault_cancelled',
          diagnostic: diagnostic('phrase-presentation', 'view-detached'),
        ),
      );
      vault.onInventory = () => Future.error(const NativeFailure('vault_busy'));
      await app.launchPhraseView();
      expect(app.stage, AppStage.phraseView);
      expect(app.storageProblem.primaryPhraseCode, 'vault_cancelled');
      expect(
        app.storageProblem.primaryPhraseDiagnostic?.reason,
        'view-detached',
      );
      vault.onInventory = null;
      final replacement = Completer<PhraseOutcome>();
      phrase.onLaunch = () => replacement.future;
      app.acknowledgePhrase(true);
      expect(app.storageProblem.primaryPhraseCode, 'vault_cancelled');
      final pending = app.launchPhraseView();
      await Future<void>.delayed(Duration.zero);
      expect(app.storageProblem.primaryPhraseCode, isNull);
      expect(app.storageProblem.primaryPhraseDiagnostic, isNull);
      replacement.complete(PhraseOutcome.closed);
      await pending;
    },
  );

  test(
    'closing waits for exact native cleanup and discards a late launch reply',
    () async {
      await open();
      app.acknowledgePhrase(true);
      final result = Completer<PhraseOutcome>();
      final cleanup = Completer<void>();
      phrase.onLaunch = () => result.future;
      phrase.onCancel = () => cleanup.future;
      final viewing = app.launchPhraseView();
      await Future<void>.delayed(Duration.zero);
      final close = app.closePhraseView();
      expect(app.stage, AppStage.phraseView);
      expect(app.phraseBusy, isTrue);
      cleanup.complete();
      await close;
      expect(app.stage, AppStage.shell);
      app.openPhraseView();
      app.acknowledgePhrase(true);
      result.complete(PhraseOutcome.closed);
      await viewing;
      expect(app.stage, AppStage.phraseView);
      expect(AppCopy.optional(app.phraseMessage), isNull);
      expect(app.phraseAcknowledged, isTrue);
    },
  );

  test('late ambiguous cleanup failure cannot poison a replacement after another exact close succeeded', () async {
    await open();
    app.acknowledgePhrase(true);
    final oldCleanup = Completer<void>();
    var cancellations = 0;
    phrase.onLaunch = () =>
        Future.error(const NativeFailure('invalid_phrase_result'));
    phrase.onCancel = () {
      cancellations++;
      return cancellations == 1 ? oldCleanup.future : Future<void>.value();
    };
    final viewing = app.launchPhraseView();
    await Future<void>.delayed(Duration.zero);
    await app.closePhraseView();
    app.openPhraseView();
    app.acknowledgePhrase(true);
    oldCleanup.completeError(const NativeFailure('vault_storage'));
    await viewing;
    expect(app.stage, AppStage.phraseView);
    expect(AppCopy.optional(app.phraseMessage), isNull);
    expect(app.phraseAcknowledged, isTrue);
  });

  test(
    'disposal cancels only its id and suppresses late state publication',
    () async {
      await open();
      app.acknowledgePhrase(true);
      final result = Completer<PhraseOutcome>();
      phrase.onLaunch = () => result.future;
      final viewing = app.launchPhraseView();
      await Future<void>.delayed(Duration.zero);
      app.dispose();
      disposed = true;
      result.complete(PhraseOutcome.closed);
      await viewing;
      expect(phrase.cancellations, phrase.launches);
      expect(AppCopy.optional(app.phraseMessage), isNull);
    },
  );
}
