import 'support/setup_test_steps.dart';
import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';

import 'support/account_avatar_fakes.dart';

import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/retirement_fakes.dart';

import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';

class _Names implements AccountDisplayNameClient {
  bool fail = false;
  @override
  Future<AccountDisplayName?> load() async {
    if (fail) throw StateError('public fixture');
    return AccountDisplayName.defaultAccount0;
  }

  @override
  Future<void> save(AccountDisplayName value) async {}
  @override
  Future<void> clear() async {}
}

class _ExposureApp extends AppController {
  _ExposureApp(
    super.signer, {
    required super.vaultService,
    required super.passphraseService,
  });
  AppMessage? seenOnOpen;
  @override
  void openRecoveryGuide({RecoveryTopic topic = RecoveryTopic.deviceFault}) {
    seenOnOpen = recoveryMessage;
    super.openRecoveryGuide(topic: topic);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  Future<void> host(
    WidgetTester t,
    AppController app, {
    bool directFirstRun = false,
  }) async {
    t.view.physicalSize = const Size(393, 852);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: directFirstRun
            ? HomeScreen(
                controller: app,
                firstRun: true,
                onDismissIntroduction: () {},
              )
            : ProductShell(controller: app),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('first-run introduction waits while Home is unavailable', (
    t,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    rig.passphrase.selected = WalletContextKind.unavailable;
    await rig.app.refreshInventory();
    await host(t, rig.app, directFirstRun: true);
    expect(
      find.text('Welcome to the Vizor Vault'.replaceFirst(' to ', '\nto ')),
      findsNothing,
    );
    rig.passphrase.selected = WalletContextKind.base;
    await rig.app.refreshInventory();
    await t.pumpAndSettle();
    expect(vaultControl(VaultSemanticIds.actionScanRequest), findsOneWidget);
  });
  testWidgets('busy Home defers the introduction without consuming it', (
    t,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await host(t, rig.app, directFirstRun: true);
    final inventory = await rig.vault.inventory();
    final pending = Completer<VaultInventory>();
    rig.vault.onInventory = () => pending.future;
    final refresh = rig.app.refreshInventory();
    await t.pump();
    expect(
      find.text('Welcome to the Vizor Vault'.replaceFirst(' to ', '\nto ')),
      findsNothing,
    );
    pending.complete(inventory);
    await refresh;
    await t.pumpAndSettle();
    expect(vaultControl(VaultSemanticIds.actionScanRequest), findsOneWidget);
  });
  testWidgets(
    'background on first Home retains the first-wallet introduction for reopened Home',
    (t) async {
      final rig = RetirementRig()..empty();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.begin();
      rig.app.continueSetupIntroduction();
      await host(t, rig.app);
      expect(rig.app.stage, AppStage.checklist);
      await checkPhoneThroughPreparation(t);
      expect(rig.app.stage, AppStage.protection);
      rig.recovery.onLaunch = () async {
        rig.vault.state = VaultState.locked;
        rig.vault.profile = 'android-strongbox';
        return RecoveryOutcome.completed;
      };
      await launchRecoveryThroughLock(rig.app, RecoveryMode.create);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(rig.app.homeIntroductionPending, isTrue);
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionScanRequest), findsOneWidget);
    },
  );
  testWidgets(
    'a failed name read after phrase return does not reach the reported unavailable-header state',
    (t) async {
      final signer = VaultController(CustodyObservationNative());
      final names = _Names();
      final phrase = RecordingPhraseService();
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
        accountDisplayNameStore: names,
        networkService: RemovalNetworkService(),
        phraseService: phrase,
        accountAvatarStore: MemoryAvatarStore()
          ..stored = AccountAvatar.profile06,
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      await host(t, app);
      expect(app.homeAvatarReady, isTrue);
      phrase.onLaunch = () async {
        app.onLifecycle(AppLifecycleState.inactive);
        app.onLifecycle(AppLifecycleState.hidden);
        app.onLifecycle(AppLifecycleState.paused);
        names.fail = true;
        app.onLifecycle(AppLifecycleState.resumed);
        return PhraseOutcome.closed;
      };
      app.selectSection(AppSection.settings);
      app.openPhraseView();
      app.acknowledgePhrase(true);
      await app.launchPhraseView();
      app.selectSection(AppSection.home);
      await t.pumpAndSettle();
      expect(names.fail, isTrue);
      expect(phrase.launches, hasLength(1));
      expect(app.homeAccessUnavailable, isFalse);
      expect(app.homeAvatarReady, isTrue);
      expect(find.byType(AccountAvatarImage), findsOneWidget);
    },
  );
  testWidgets(
    'exposure action opens the guide before acknowledging its cause',
    (t) async {
      final signer = VaultController(CustodyObservationNative());
      final app = _ExposureApp(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.recoveryMessage = AppMessage.phraseScreenshotExposure;
      await host(t, app);
      await t.tap(find.text(ScreenCopy.recoveryWordsMayBeExposed));
      await t.pumpAndSettle();
      expect(app.stage, AppStage.recoveryGuide);
      expect(app.seenOnOpen, AppMessage.phraseScreenshotExposure);
      expect(app.recoveryMessage, isNull);
    },
  );
  testWidgets(
    'a sheet pushed before its first builder is retired on leaving Home',
    (t) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      rig.app.selectSection(AppSection.settings);
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(rig.app.pendingHomeAttention, isNotNull);
    },
  );
  test(
    'the same pending recovery cause is not a new event on inventory refresh',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      rig.app.acknowledgeHomeAttention(rig.app.pendingHomeAttention!);
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      expect(rig.app.pendingHomeAttention, isNull);
      rig.app.recoveryMessage = null;
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      expect(rig.app.pendingHomeAttention, isNotNull);
    },
  );
}
