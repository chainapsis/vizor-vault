import 'support/account_display_native_fake.dart';

import 'support/setup_test_steps.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in remainingScreenViewports.where(
    (v) => !v.name.startsWith('375'),
  )) {
    for (final mode in [RecoveryMode.create, RecoveryMode.restore]) {
      testWidgets(
        'verified ${mode.name} opens usable Home with the default name ${viewport.name}',
        (tester) async {
          configureCaptureViewport(
            tester,
            viewport,
            safeArea: true,
            devicePixelRatio: 3,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          const channel = MethodChannel('com.keplr.vizor.vault/native');
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'walletSelectionSession') {
              return {'version': 1, 'session': '0500000000000000'};
            }
            if (call.method == 'selectedWalletSummary') {
              return {'version': 2, 'number': 1, 'count': 1};
            }
            return accountDisplayNativeReply(call) ??
                (throw MissingPluginException(call.method));
          });
          final signer = VaultController(CustodyObservationNative());
          final vault = MemoryVaultService();
          final recovery = RecordingRecoveryService();
          final account = RecordingAccountService();
          final controller = AppController(
            signer,
            vaultService: vault,

            recoveryService: recovery,
            passphraseService: PassphraseFake(sessions: vault.sessions),
            accountService: account,
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            controller.dispose();
            signer.dispose();
            await account.privacy.close();
            messenger.setMockMethodCallHandler(channel, null);
          });
          await controller.refreshInventory();
          final key = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              debugShowCheckedModeBanner: false,
              home: RepaintBoundary(
                key: key,
                child: ProductShell(controller: controller),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (mode == RecoveryMode.create) {
            await controller.begin();
          } else {
            await controller.beginRestore();
          }
          controller.continueSetupIntroduction();
          await tester.pumpAndSettle();
          void assertPrepareProgress() {
            final position = tester
                .widget<StepProgress>(find.byType(StepProgress))
                .position;
            expect(position.index, 0);
            expect(position.count, 3);
          }

          expect(controller.setupMode, mode);
          expect(controller.stage, AppStage.checklist);
          assertPrepareProgress();
          await checkPhoneThroughPreparation(tester);
          expect(controller.stage, AppStage.protection);
          expect(controller.setupMode, mode);
          expect(controller.recoveryProfiles, isNotEmpty);
          expect(
            vaultControl(
              mode == RecoveryMode.create
                  ? VaultSemanticIds.setupCreate
                  : VaultSemanticIds.setupRestore,
            ),
            findsOneWidget,
          );
          assertPrepareProgress();
          recovery.onLaunch = () async {
            vault
              ..state = VaultState.locked
              ..profile = RecoveryProfile.androidStrongBox.wireId;
            return RecoveryOutcome.completed;
          };
          await launchRecoveryThroughLock(controller, mode);
          expect(controller.stage, AppStage.shell);
          expect(controller.setupCompletionSerial, 1);
          expect(controller.accountDisplayName.customLabel, isNull);
          await tester.pumpAndSettle();
          // First Home may wait 700 ms for its padlock before entering.
          await tester.pump(const Duration(milliseconds: 700));
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.screenAccountExport),
            findsNothing,
          );
          expect(find.byType(HomeScreen), findsOneWidget);
          expect(controller.homeWalletName, defaultAccountDisplayName);
          expect(controller.hasPassphraseWallet, isFalse);
          expect(controller.walletDisplayIdentity?.shortId, 'ABCD EF01');
          expect(controller.walletDisplayIdentity?.avatar, 2);
          expect(
            find.descendant(
              of: vaultControl(VaultSemanticIds.homeWalletName),
              matching: find.text(defaultAccountDisplayName),
            ),
            findsOneWidget,
          );
          expect(controller.homeAccessUnavailable, isFalse);
          expect(find.byType(StepProgress), findsNothing);
          expect(controller.selectedWalletNumber, 1);
          expect(controller.savedWalletCount, 1);
          if (viewport.textScale == 1) {
            final canvas = tester.getRect(
              find.ancestor(
                of: find.byType(HomeScreen),
                matching: find.byType(Scaffold),
              ),
            );
            for (final label in ['Connect Vizor Wallet', 'My address']) {
              final tile = vaultControl(
                label == 'Connect Vizor Wallet'
                    ? VaultSemanticIds.homeConnectWallet
                    : VaultSemanticIds.homeShowMyAddress,
              );
              await Scrollable.ensureVisible(
                tester.element(tile),
                alignment: .5,
              );
              await tester.pumpAndSettle();
              expect(tile.hitTestable(), findsOneWidget);
              expect(
                tester.getRect(tile).bottom,
                lessThanOrEqualTo(canvas.bottom),
              );
            }
          }
          expect(account.reveals, isEmpty);
          await captureDesignSurface(
            tester,
            boundaryKey: key,
            scenario: 'setup-first-home-${mode.name}',
            viewport: viewport,
            primaryControls: [],
            devicePixelRatio: 3,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
