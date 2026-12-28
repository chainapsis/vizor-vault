import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/home/widgets/padlock_preload.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'product_shell_test.dart' show ProductNative;
import 'support/connection_state_fake.dart';
import 'support/credential_operation_actor.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/setup_test_steps.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  testWidgets(
    'only the visible unlock PIN preloads once, pauses and hands off to Home',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final native = CredentialOperationActor();
      native.onAttach = () =>
          native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
      final signer = VaultController(ProductNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final previous = PadlockPreload.debugLoad;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        PadlockPreload.debugReset();
        PadlockPreload.debugLoad = previous;
        signer.dispose();
        await native.dispose();
      });
      await tester.pumpWidget(
        VaultApp(
          controller: signer,
          credentialClient: native,
          vaultService: vault,
          recoveryService: RecordingRecoveryService(),
          passphraseService: PassphraseFake(sessions: vault.sessions),
          connectionStateService: ConnectionFake(),
        ),
      );
      await tester.pumpAndSettle();
      final app = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller;
      final credentials = tester
          .widget<CredentialRoutePresenter>(
            find.byType(CredentialRoutePresenter),
          )
          .credentials;
      final operation = '3'.padLeft(64, '0');
      final check = Completer<CredentialStep>();
      native.onSubmit = (_, _) => check.future;
      vault.onEntry = () async {
        await credentials.run(
          operation,
          CredentialFlow.unlock,
          () async => native.need(operation, method: CredentialMethod.password),
        );
        return VaultEntryOpened(await vault.inventory());
      };
      var loads = 0;
      PadlockPreload.debugLoad = () {
        loads++;
        return Completer<LoadedPadlock>().future;
      };
      unawaited(app.lockWallet());
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(credentials.frame?.method, CredentialMethod.password);
      expect(loads, 0);
      await credentials.perform(CredentialAction.switchToPin);
      await tester.pump(const Duration(milliseconds: 200));
      await credentials.perform(CredentialAction.switchToPassword);
      await tester.pump(const Duration(seconds: 1));
      expect(loads, 0);
      await credentials.perform(CredentialAction.switchToPin);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 1));
      expect(loads, 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }
      expect(credentials.frame?.method, CredentialMethod.pin);
      await tester.pump(const Duration(milliseconds: 349));
      expect(loads, 0);
      unawaited(
        credentials.submit(
          SecretPayload.pin(Uint8List.fromList([49, 50, 51, 52, 53, 54])),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(loads, 0);
      check.complete(
        native.need(operation, feedback: CredentialFeedback.mismatch),
      );
      await tester.pumpAndSettle();
      expect(loads, 1);
      expect(find.byType(HomeContent), findsNothing);
      native.onSubmit = null;
      native.terminal = const CredentialResult(
        CredentialOutcome.completed,
        '0100000000000000',
        false,
        null,
      );
      await credentials.submit(
        SecretPayload.pin(Uint8List.fromList([49, 50, 51, 52, 53, 54])),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeContent), findsOneWidget);
      expect(loads, 1);
    },
  );

  for (final method in CredentialMethod.values) {
    testWidgets(
      'screenshots during ${method.name} and the privacy cover are dropped',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final native = CredentialOperationActor();
        native.onAttach = () =>
            native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
        final signer = VaultController(ProductNative());
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        final screenshots = StreamController<void>.broadcast(sync: true);
        await tester.pumpWidget(
          VaultApp(
            controller: signer,
            credentialClient: native,
            vaultService: vault,
            recoveryService: RecordingRecoveryService(),
            passphraseService: PassphraseFake(sessions: vault.sessions),
            connectionStateService: ConnectionFake(),
            screenshotBlockedEvents: screenshots.stream,
          ),
        );
        await tester.pumpAndSettle();
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        final credentials = tester
            .widget<CredentialRoutePresenter>(
              find.byType(CredentialRoutePresenter),
            )
            .credentials;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await screenshots.close();
          signer.dispose();
          await native.dispose();
        });
        const operation =
            'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
        vault.onEntry = () async {
          final result = await credentials.run(
            operation,
            CredentialFlow.unlock,
            () async => native.need(operation, method: method),
          );
          return result.outcome == CredentialOutcome.cancelled
              ? const VaultEntryCancelled()
              : VaultEntryOpened(await vault.inventory());
        };
        unawaited(app.lockWallet());
        await tester.pumpAndSettle();
        expect(credentials.frame, isNotNull);
        final sheet = find.text(ShellCopy.screenshotBlockedTitle);

        screenshots.add(null);
        await tester.pumpAndSettle();
        expect(
          sheet,
          findsNothing,
          reason: 'Credential entry stays above the navigator',
        );
        expect(credentials.frame, isNotNull);

        await credentials.revoke(operation);
        await tester.pumpAndSettle();
        expect(credentials.frame, isNull);
        expect(
          sheet,
          findsNothing,
          reason: 'The credential screenshot is never replayed',
        );
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pumpAndSettle();
        screenshots.add(null);
        await tester.pumpAndSettle();
        expect(
          sheet,
          findsNothing,
          reason: 'The privacy cover suppresses the sheet',
        );
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(
          sheet,
          findsNothing,
          reason: 'The covered screenshot is never replayed',
        );
        screenshots.add(null);
        await tester.pumpAndSettle();
        expect(
          sheet,
          findsOneWidget,
          reason: 'A fresh ordinary-screen event still informs',
        );
        await tester.tap(vaultControl(VaultSemanticIds.actionClose));
        await tester.pumpAndSettle();
        expect(sheet, findsNothing);
      },
    );
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final method in CredentialMethod.values) {
      for (final origin in [
        'lock',
        'addition',
        'cancelled-addition',
        'retry-create',
        'retry-import',
      ]) {
        final behavior = origin.startsWith('retry-')
            ? 'continues keyless addition without unlock'
            : 'unlock is a locked root';
        testWidgets('$platform $method $origin $behavior', (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view.physicalSize = const Size(375, 812);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final native = CredentialOperationActor();
          native.onAttach = () =>
              native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
          final signer = VaultController(ProductNative());
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          final recovery = RecordingRecoveryService();
          await tester.pumpWidget(
            VaultApp(
              controller: signer,
              credentialClient: native,
              vaultService: vault,

              recoveryService: recovery,
              passphraseService: PassphraseFake(sessions: vault.sessions),
              connectionStateService: ConnectionFake(),
            ),
          );
          await tester.pumpAndSettle();
          final app = tester
              .widget<ProductShell>(find.byType(ProductShell))
              .controller;
          final credentials = tester
              .widget<CredentialRoutePresenter>(
                find.byType(CredentialRoutePresenter),
              )
              .credentials;
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            signer.dispose();
            await native.dispose();
          });
          expect(app.stage, AppStage.shell);
          if (origin != 'lock') {
            await app.addWallet();
            app.continueAdditionIntroduction();
            final prepare =
                origin.startsWith('retry-') || origin == 'cancelled-addition'
                ? restoreThroughPreparation(app)
                : app.begin();
            var prepared = false;
            unawaited(prepare.then((_) => prepared = true));
            // VaultApp supplies a real public-frame waiter. Drive its frames
            // before awaiting the action, including the first addition transfer.
            for (var i = 0; i < 20 && !prepared; i++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(prepared, isTrue);
            await prepare;
            if (origin == 'addition') {
              await app.goBack();
            }
            expect(app.stage, AppStage.welcome);
          }
          const operation =
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
          vault.onEntry = () async {
            final result = await credentials.run(
              operation,
              CredentialFlow.unlock,
              () async => native.need(operation, method: method),
            );
            return result.outcome == CredentialOutcome.cancelled
                ? const VaultEntryCancelled()
                : VaultEntryOpened(await vault.inventory());
          };
          if (origin == 'lock') {
            unawaited(app.lockWallet());
          } else if (origin.startsWith('retry-')) {
            unawaited(
              origin == 'retry-create' ? app.begin() : app.beginRestore(),
            );
          } else {
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          }
          await tester.pumpAndSettle();
          if (origin.startsWith('retry-')) {
            expect(credentials.frame, isNull);
            expect(app.stage, AppStage.checklist);
            expect(app.walletEntryState, WalletEntryState.adding);
            expect(vault.authenticatedInspections, 1);
            expect(vault.walletAdditions, 1);
            expect(native.revokes, 0);
            // Prepare now reads optional phone-lock advice on this route.
            // Let the missing platform reply reach its public manual fallback.
            await tester.pump(const Duration(milliseconds: 1500));
            return;
          }
          final frame = credentials.frame;
          expect(frame, isNotNull);
          expect(find.text('Storage could not be checked'), findsNothing);
          expect(
            vaultControl(VaultSemanticIds.actionBack).hitTestable(),
            findsNothing,
          );
          expect(
            vaultControl(VaultSemanticIds.actionCancel).hitTestable(),
            findsNothing,
          );

          // A password keyboard can defer the gesture; test the unfocused edge.
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          await tester.dragFrom(const Offset(1, 350), const Offset(280, 0));
          await tester.pumpAndSettle();
          expect(credentials.frame, same(frame));
          expect(native.revokes, 0);
          // Dispatch through VaultApp, not a stand-alone form's PopScope.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(credentials.frame, same(frame));
          expect(native.revokes, 0);
          expect(app.hasViewingContext, isFalse);
          expect(find.text('Storage could not be checked'), findsNothing);
          expect(credentials.canPerform(CredentialAction.cancel), isFalse);
          expect(credentials.canPerform(CredentialAction.back), isFalse);

          // Native revocation remains possible and is a retryable locked state.
          await credentials.revoke(operation);
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.storageBlocked);
          expect(find.text('Storage could not be checked'), findsNothing);
          expect(
            find.text('Enter this vault’s PIN or password'),
            findsOneWidget,
          );
          expect(app.hasViewingContext, isFalse);
          final additions = vault.walletAdditions;
          vault.onEntry = null;
          await app.inspectStorage();
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.shell);
          expect(
            vault.walletAdditions,
            additions,
            reason: 'A cancelled retry cannot replay Create or Import',
          );
        });
      }
    }
  }
}
