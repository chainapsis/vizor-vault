import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/phrase_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/address_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppController app;
  late SealController signer;
  late RecordingPhraseService phrase;
  late MemoryVaultService vault;
  var disposed = false;
  setUp(() {
    disposed = false;
    signer = SealController(CustodyObservationNative());
    phrase = RecordingPhraseService();
    vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    app = AppController(
      signer,
      phraseService: phrase,
      vaultService: vault,
      accountService: RecordingAccountService(),
      addressService: RecordingAddressService(),
      reviewScanService: RecordingReviewScanService(),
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

  test(
    'only locked storage and fresh deliberate acknowledgement can launch',
    () async {
      vault.state = VaultState.empty;
      vault.profile = null;
      await app.refreshInventory();
      app.stage = AppStage.shell;
      app.openPhraseView();
      expect(app.stage, AppStage.shell);
      vault.state = VaultState.locked;
      vault.profile = 'android-strongbox';
      await open();
      expect(app.stage, AppStage.phraseView);
      await app.launchPhraseView();
      expect(phrase.launches, isEmpty);
      app.acknowledgePhrase(true);
      await app.launchPhraseView();
      expect(phrase.launches.single, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(app.phraseMessage, 'Recovery words hidden.');
      expect(app.phraseAcknowledged, isFalse);
      expect(app.stage, AppStage.phraseView);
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
    app.openRequestReview();
    expect(app.stage, AppStage.phraseView);
    expect(vault.inspections, inspections);
    result.complete(PhraseOutcome.closed);
    await viewing;
    expect(vault.inspections, inspections);
    expect(vault.authenticatedInspections, 1);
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

  test(
    'fresh entry after cancelled phrase viewing preserves its public outcome',
    () async {
      await open();
      app.acknowledgePhrase(true);
      final inspection = Completer<VaultInventory>();
      vault.onInspect = () => inspection.future;
      phrase.onLaunch = () async {
        app.onLifecycle(AppLifecycleState.paused);
        app.onLifecycle(AppLifecycleState.resumed);
        return PhraseOutcome.cancelled;
      };
      final viewing = app.launchPhraseView();
      await Future<void>.delayed(Duration.zero);
      expect(vault.authenticatedInspections, 2);
      expect(app.stage, AppStage.phraseView);
      expect(app.phraseBusy, isTrue);
      expect(app.hasLockedVault, isFalse);
      inspection.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
        }),
      );
      await viewing;
      expect(app.stage, AppStage.phraseView);
      expect(app.phraseMessage, 'Phrase viewing cancelled.');
      expect(app.phraseBusy, isFalse);
      expect(app.phraseAcknowledged, isFalse);
      expect(app.hasLockedVault, isTrue);
    },
  );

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
      expect(app.phraseMessage, isNull);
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
    expect(app.phraseMessage, isNull);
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
      expect(app.phraseMessage, isNull);
    },
  );
}
