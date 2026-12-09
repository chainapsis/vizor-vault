import 'dart:async';

import 'support/setup_test_steps.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';

import 'account_name_app_controller_test.dart'
    show RecordingAccountDisplayNameStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  testWidgets('completed setup cannot retain Welcome behind Home reveal', (
    tester,
  ) async {
    final signer = VaultController(CustodyObservationNative());
    final vault = MemoryVaultService();
    final recovery = RecordingRecoveryService();
    final app = AppController(
      signer,
      vaultService: vault,
      passphraseService: PassphraseFake(),
      recoveryService: recovery,
      accountDisplayNameStore: RecordingAccountDisplayNameStore(),
      accountAvatarStore: MemoryAvatarStore(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    expect(find.byType(WelcomeScreen), findsOneWidget);
    // Restore/setup can launch a native modal before the next Flutter frame.
    await app.begin();
    app.continueSetupIntroduction();
    await app.inspectProtection();
    recovery.onLaunch = () async {
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      return RecoveryOutcome.completed;
    };
    await launchRecoveryThroughLock(app, RecoveryMode.create);
    expect(app.stage, AppStage.shell);
    await tester.pump();
    expect(find.byType(WelcomeScreen, skipOffstage: false), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text('Name your vault'), findsNothing);
    expect(vaultControl(VaultSemanticIds.screenAccountExport), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(WelcomeScreen, skipOffstage: false), findsNothing);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} Settings keeps paint and scroll across the phrase route',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final signer = VaultController(CustodyObservationNative());
        final outcome = Completer<PhraseOutcome>();
        final phrase = RecordingPhraseService();
        phrase.onLaunch = () => outcome.future;
        phrase.onCancel = () async {
          if (!outcome.isCompleted) outcome.complete(PhraseOutcome.cancelled);
        };
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: PassphraseFake(),
          phraseService: phrase,
          accountDisplayNameStore: RecordingAccountDisplayNameStore(),
          accountAvatarStore: MemoryAvatarStore(),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: ProductShell(controller: app),
          ),
        );
        await tester.pumpAndSettle();
        final origin = tester.state(find.byType(SettingsScreen));
        Finder scrollable() => find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        final position = tester.state<ScrollableState>(scrollable()).position;
        expect(position.maxScrollExtent, greaterThan(0));
        position.jumpTo(position.maxScrollExtent / 2);
        await tester.pumpAndSettle();
        final before = tester
            .state<ScrollableState>(scrollable())
            .position
            .pixels;
        expect(before, greaterThan(0));
        app.openPhraseView();
        // Native admission is asynchronous. The remounted Settings ground must
        // remain fully painted before the credential page can begin covering it.
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(Duration(milliseconds: frame == 0 ? 0 : 16));
          final profile = vaultControl(VaultSemanticIds.settingsName);
          expect(tester.state(find.byType(SettingsScreen)), same(origin));
          expect(profile, findsOneWidget);
          for (final opacity in tester.widgetList<Opacity>(
            find.ancestor(of: profile, matching: find.byType(Opacity)),
          )) {
            expect(
              opacity.opacity,
              1,
              reason: 'Settings ground faded at frame $frame',
            );
          }
          expect(tester.takeException(), isNull);
        }
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.phraseView);
        expect(app.phraseBusy, isTrue);
        expect(phrase.launches, hasLength(1));
        await tester.tap(vaultControl(VaultSemanticIds.phraseClose));
        await tester.pumpAndSettle();
        expect(phrase.cancellations, [phrase.launches.single]);
        expect(app.stage, AppStage.shell);
        expect(app.section, AppSection.settings);
        expect(tester.state(find.byType(SettingsScreen)), same(origin));
        final after = tester
            .state<ScrollableState>(scrollable())
            .position
            .pixels;
        expect(after, closeTo(before, .01));
      },
    );
  }
}
