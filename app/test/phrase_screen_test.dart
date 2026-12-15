import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/reveal_consent.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/recovery/screens/phrase_screen.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/vault_semantic_finders.dart';
import 'support/word_display_actor.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });

  for (final (leave, lock, cancelFails, transient) in [
    (false, false, false, false),
    (true, false, false, false),
    (false, true, false, false),
    (true, false, true, false),
    (false, false, false, true),
  ]) {
    testWidgets(
      'phrase authorization waits for cover release before borrowing; leave=$leave lock=$lock cancelFails=$cancelFails transient=$transient',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final rig = RetirementRig();
        final credentials = CredentialOperationActor();
        final privacy = PrivacyCoverController(credentials, clearInput: () {});
        final words = WordDisplayActor();
        const first = PrivacyCover(1, 1, PrivacyState.open);
        const next = PrivacyCover(2, 1, PrivacyState.open);
        credentials.covers.add(first);
        await privacy.acknowledgeFrame(first);
        final authorization = Completer<PhraseOutcome>();
        rig.phrase.onLaunch = () => authorization.future;
        if (cancelFails) {
          rig.phrase.onCancel = () async =>
              throw const NativeFailure('vault_storage');
        }
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        rig.app.openPhraseView();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          privacy.dispose();
          await credentials.dispose();
          await words.dispose();
          await rig.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: AppPrivacyScope(
              privacy: privacy,
              child: ListenableBuilder(
                listenable: rig.app,
                builder: (_, _) => PhraseScreen(
                  controller: rig.app,
                  accountName: rig.app.accountDisplayName,
                  preparing: const SizedBox.shrink(),
                  wordClient: words,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(rig.phrase.launches, hasLength(1));
        credentials.covers.add(next);
        authorization.complete(PhraseOutcome.readAuthorized);
        await tester.pump();
        expect(privacy.covered, isTrue);
        final readsWhileCovered = words.requests.length;
        if (transient) {
          rig.app.onLifecycle(AppLifecycleState.inactive);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          privacy.setForeground(false);
          await tester.pump();
          expect(rig.phrase.cancellations, isEmpty);
          expect(words.requests, isEmpty);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          rig.app.onLifecycle(AppLifecycleState.resumed);
          privacy.setForeground(true);
        }
        if (leave || lock) {
          if (leave) {
            await tester.pumpWidget(const SizedBox.shrink());
          } else {
            credentials.covers.add(
              const PrivacyCover(3, 1, PrivacyState.unavailable),
            );
          }
          for (var i = 0; i < 4; i++) {
            await tester.pump();
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
          expect(rig.phrase.cancellations, isNotEmpty);
          expect(rig.phrase.cancellations.toSet(), rig.phrase.launches.toSet());
          if (cancelFails) {
            expect(
              rig.app.storageProblem.kind,
              VaultProblemKind.cleanupUncertain,
            );
          }
        }
        if (!lock) await privacy.acknowledgeFrame(next);
        await tester.pumpAndSettle();
        expect(readsWhileCovered, 0);
        expect(words.reads, hasLength(leave || lock ? 0 : 1));
        if (!leave && !lock) {
          words.end(WordDisplayEnd.closed);
          await tester.pumpAndSettle();
        }
      },
    );
  }

  for (final (inactive, unknownLifecycle, unmount) in [
    (false, false, false),
    (true, false, false),
    (false, true, false),
    (false, false, true),
  ]) {
    testWidgets(
      unmount
          ? 'removing the phrase route retires the published display before the native terminal'
          : 'phrase initial authentication waits for uncovered foreground; inactive=$inactive unknownLifecycle=$unknownLifecycle',
      (tester) async {
        if (unknownLifecycle) {
          expect(tester.binding.lifecycleState, isNull);
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        final rig = RetirementRig();
        final credentials = CredentialOperationActor();
        final privacy = PrivacyCoverController(credentials, clearInput: () {});
        final words = WordDisplayActor();
        const cover = PrivacyCover(1, 1, PrivacyState.open);
        credentials.covers.add(cover);
        rig.phrase.onLaunch = () async {
          if (privacy.covered) throw const NativeFailure('vault_inactive');
          return PhraseOutcome.readAuthorized;
        };
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        rig.app.openPhraseView();
        if (inactive) {
          rig.app.onLifecycle(AppLifecycleState.inactive);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          privacy.dispose();
          await credentials.dispose();
          await words.dispose();
          await rig.dispose();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.android,
            ),
            home: AppPrivacyScope(
              privacy: privacy,
              child: ListenableBuilder(
                listenable: rig.app,
                builder: (_, _) => PhraseScreen(
                  controller: rig.app,
                  accountName: rig.app.accountDisplayName,
                  preparing: const SizedBox.shrink(),
                  wordClient: words,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final launchesWhileCovered = rig.phrase.launches.length;
        if (inactive) {
          rig.app.onLifecycle(AppLifecycleState.resumed);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
        }
        await privacy.acknowledgeFrame(cover);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
        await tester.pumpAndSettle();
        expect(launchesWhileCovered, 0);
        expect(rig.phrase.launches, hasLength(1));
        expect(words.reads, hasLength(1));
        final display = words.delivered!;
        expect(display.disposed, isFalse);
        expect(display.word(0), 'fixture');
        if (unmount) {
          await tester.pumpWidget(const SizedBox.shrink());
          expect(words.terminal.isCompleted, isFalse);
          expect(display.disposed, isTrue);
          expect(display.word(0), isEmpty);
        }
        words.end(WordDisplayEnd.closed);
        await tester.pumpAndSettle();
        expect(display.disposed, isTrue);
        expect(display.word(0), isEmpty);
      },
    );
  }

  testWidgets(
    'transient phrase interruption stays on the route and showing again starts fresh authentication',
    (tester) async {
      const viewport = (
        name: 'ios-375-light-1',
        size: Size(375, 812),
        textScale: 1.0,
        brightness: Brightness.light,
      );
      configureCaptureViewport(tester, viewport, safeArea: true);
      final boundary = GlobalKey();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final rig = RetirementRig();
      final words = WordDisplayActor();
      final freshAuthentication = Completer<PhraseOutcome>();
      rig.phrase.onLaunch = () async => rig.phrase.launches.length == 1
          ? PhraseOutcome.readAuthorized
          : await freshAuthentication.future;
      addTearDown(() async {
        await words.dispose();
        await rig.dispose();
      });
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      rig.app.openPhraseView();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
          home: RepaintBoundary(
            key: boundary,
            child: ListenableBuilder(
              listenable: rig.app,
              builder: (_, _) => PhraseScreen(
                controller: rig.app,
                accountName: rig.app.accountDisplayName,
                preparing: const SizedBox.shrink(),
                wordClient: words,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(rig.phrase.launches, hasLength(1));
      final firstId = rig.phrase.launches.single;
      final oldWords = words.delivered!;
      rig.app.onLifecycle(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(oldWords.disposed, isTrue);
      words.end(WordDisplayEnd.interrupted);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      for (var i = 0; i < 4; i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.phraseView);
      expect(rig.phrase.launches, [firstId]);
      expect(words.reads, hasLength(1));
      if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isNotEmpty) {
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'phrase-transient-stopped',
          viewport: viewport,
          primaryControls: const [],
          evidence: const {
            'scope': 'Synthetic interrupted phrase flow after disposal; no phrase or authentication input',
          },
        );
      }
      expect(vaultControl(VaultSemanticIds.phraseApprove), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.phraseClose), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.phraseApprove));
      await tester.pumpAndSettle();
      expect(rig.phrase.launches, hasLength(2));
      expect(rig.phrase.launches.last, isNot(firstId));
      expect(words.reads, hasLength(1));
      freshAuthentication.complete(PhraseOutcome.cancelled);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (platform, brightness, scale) in [
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android])
      for (final brightness in Brightness.values) (platform, brightness, 1.0),
    (TargetPlatform.iOS, Brightness.light, 2.0),
  ]) {
    testWidgets(
      'phrase row retains Settings ${platform.name} ${brightness.name} at text scale $scale',
      (tester) async {
        final view = (
          name: '${platform.name}-375-${brightness.name}-$scale',
          size: const Size(375, 812),
          textScale: scale,
          brightness: brightness,
        );
        configureCaptureViewport(tester, view, safeArea: true);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        final outcome = Completer<PhraseOutcome>();
        rig.phrase.onLaunch = () => outcome.future;
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        final boundary = GlobalKey();
        Widget subject() => MaterialApp(
          theme: buildAppTheme(brightness, platform: platform),
          home: RepaintBoundary(
            key: boundary,
            child: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpWidget(subject());
        await tester.pumpAndSettle();
        final entry = vaultControl(VaultSemanticIds.phraseEntry);
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        final entryPosition = tester.getTopLeft(entry);
        if (scale == 1) {
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'phrase-origin-settings',
            viewport: view,
            primaryControls: const [],
            evidence: const {
              'scope': 'Public synthetic Settings, no word display or native authentication',
            },
          );
        }
        await tester.tap(entry);
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.phraseView);
        expect(rig.phrase.launches, hasLength(1));
        expect(find.byType(RevealConsent), findsNothing);
        expect(find.byType(SlideToApprove), findsNothing);
        expect(find.byType(EditableText), findsNothing);
        expect(vaultControl(VaultSemanticIds.screenPhrase), findsOneWidget);
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(tester.getTopLeft(entry), entryPosition);
        if (scale == 1) {
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'phrase-pending-settings',
            viewport: view,
            primaryControls: const [],
            evidence: const {
              'scope': 'Public synthetic pending authorization, no word display or native authentication',
            },
          );
        }
        await tester.pumpWidget(subject());
        await tester.pump(const Duration(seconds: 1));
        expect(rig.phrase.launches, hasLength(1));
        outcome.complete(PhraseOutcome.cancelled);
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.section, AppSection.settings);
        expect(rig.app.phraseMessage, isNull);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('phrase handoff Close cancels only its existing native owner', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    final outcome = Completer<PhraseOutcome>();
    rig.phrase.onLaunch = () => outcome.future;
    rig.phrase.onCancel = () async {
      if (!outcome.isCompleted) outcome.complete(PhraseOutcome.cancelled);
    };
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    rig.app.openPhraseView();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    final owner = rig.phrase.launches.single;
    await tester.tap(vaultControl(VaultSemanticIds.phraseClose));
    await tester.pumpAndSettle();
    expect(rig.phrase.cancellations, [owner]);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.section, AppSection.settings);
    expect(rig.app.busy, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'phrase failure keeps fixed support details collapsed until requested',
    (tester) async {
      final phrase = RecordingPhraseService();
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        phraseService: phrase,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        accountService: RecordingAccountService(),
        addressService: RecordingAddressService(),
        sharedSpendService: RecordingSharedSpendService(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.openPhraseView();
      phrase.onLaunch = () => Future.error(
        NativeFailure(
          'provider-private-code',
          diagnostic: NativeSupportDiagnostic.fromNative({
            'version': 1,
            'phase': 'protected-attributes',
            'reason': 'IOS-A03',
          }),
        ),
      );
      app.acknowledgePhrase(true);
      await app.launchPhraseView();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: app,
            builder: (_, _) => PhraseScreen(
              controller: app,
              accountName: app.accountDisplayName,
              preparing: SettingsScreen(controller: app),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Nothing was signed.'), findsNothing);

      expect(
        find.text(
          'Secret passphrase viewing did not complete. Try again while this app is active.',
        ),
        findsOneWidget,
      );
      expect(find.text('Details'), findsNothing);
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.textContaining('provider-private-code'), findsNothing);

      expect(find.textContaining('phrase_unavailable'), findsNothing);
      expect(find.textContaining('protected-attributes'), findsNothing);
      expect(find.textContaining('IOS-A03'), findsNothing);

      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.reviewSupportDetails),
      );
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(find.text('Code: phrase_unavailable'), findsOneWidget);
      expect(
        find.text('Phrase diagnostic: protected-attributes / IOS-A03'),
        findsOneWidget,
      );
      expect(find.textContaining('provider-private-code'), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(app.phraseAcknowledged, isFalse);
      await tester.tap(vaultControl(VaultSemanticIds.phraseClose));
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.shell);
      expect(phrase.launches, hasLength(1));
    },
  );
}
