import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'support/credential_operation_actor.dart';
import 'support/custody_fakes.dart';
import 'support/setup_test_steps.dart';

import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/account_name_fakes.dart';

Future<void> _paint(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

void main() {
  testWidgets('Save keeps setup inert while the new Home name loads', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final native = CredentialOperationActor();
    final name = Completer<AccountDisplayName?>();
    late AppController app;
    final credentials = CredentialRouteController(
      native,
      contextFor: (flow) => app.credentialContext(flow),
    );
    final vault = MemoryVaultService();
    final recovery = RecordingRecoveryService()
      ..onLaunch = () async {
        vault
          ..state = VaultState.locked
          ..profile = RecoveryProfile.androidStrongBox.wireId;
        return RecoveryOutcome.completed;
      };
    vault.onEntry = () async {
      // The native open session completes without presenting another PIN form.
      final id = '2'.padLeft(64, '0');
      await credentials.run(
        id,
        CredentialFlow.unlock,
        () async => CredentialDone(
          id,
          const CredentialResult(
            CredentialOutcome.completed,
            '0100000000000000',
            false,
            null,
          ),
        ),
      );
      return VaultEntryOpened(await vault.inventory());
    };
    final signer = VaultController(CustodyObservationNative());
    app = AppController(
      signer,
      vaultService: vault,
      recoveryService: recovery,
      credentialOperations: credentials,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      accountDisplayNameStore: EditorStore()..onLoad = () => name.future,
      networkService: RemovalNetworkService(),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      if (!name.isCompleted) name.complete(null);
      credentials.dispose();
      app.dispose();
      signer.dispose();
      await vault.sessions.close();
      await native.dispose();
    });
    await app.refreshInventory();
    await app.begin();
    app.continueSetupIntroduction();
    await app.inspectProtection();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (_, child) =>
            CredentialRoutePresenter(credentials: credentials, child: child!),
        home: ProductShell(controller: app),
      ),
    );
    final save = launchRecoveryThroughLock(app, RecoveryMode.create);
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(WalletEntryPublicScreen), findsNothing);
    }
    expect(app.setupCompletionSerial, 1);
    expect(app.preparingWalletEntry, isTrue);
    expect(app.recoveryPresentationCovered, isTrue);
    name.complete(null);
    await tester.pumpAndSettle();
    await save;
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(app.recoveryPresentationCovered, isFalse);
  });

  for (final outcome in ['ready', 'cancelToRetry', 'failure']) {
    testWidgets('biometric $outcome keeps a logo until its real successor', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final native = CredentialOperationActor()
        ..terminal = const CredentialResult(
          CredentialOutcome.completed,
          '0100000000000000',
          false,
          null,
        );
      final biometric = Completer<CredentialStep>();
      final adoption = Completer<VaultEntryResult>();
      final context = Completer<AccountDisplayName?>();
      late AppController app;
      final credentials = CredentialRouteController(
        native,
        contextFor: (flow) => app.credentialContext(flow),
      );
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final operation = '2'.padLeft(64, '0');
      vault.onEntry = () async {
        await credentials.run(
          operation,
          CredentialFlow.unlock,
          () => biometric.future,
        );
        return adoption.future;
      };
      final signer = VaultController(CustodyObservationNative());
      app = AppController(
        signer,
        vaultService: vault,

        credentialOperations: credentials,
        passphraseService: PassphraseFake(sessions: vault.sessions),
        accountDisplayNameStore: EditorStore()..onLoad = () => context.future,
        networkService: RemovalNetworkService(),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        credentials.dispose();
        app.dispose();
        signer.dispose();
        if (!biometric.isCompleted) {
          biometric.complete(
            CredentialDone(
              operation,
              const CredentialResult(
                CredentialOutcome.cancelled,
                null,
                false,
                null,
              ),
            ),
          );
        }
        if (!adoption.isCompleted) {
          adoption.complete(const VaultEntryCancelled());
        }
        if (!context.isCompleted) context.complete(null);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await native.dispose();
      });
      app.onNativePrivacyCover(const PrivacyCover(1, 1, PrivacyState.locked));
      final inventory = app.refreshInventory();
      await _paint(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (_, child) =>
              CredentialRoutePresenter(credentials: credentials, child: child!),
          home: ProductShell(controller: app),
        ),
      );
      await _paint(tester);
      expect(find.byType(CredentialRouteForm), findsNothing);
      expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
      expect(tester.getSize(find.byType(Image)), const Size(88, 88));
      if (outcome == 'failure') {
        biometric.complete(
          CredentialFailed(operation, CredentialFailureCode.unavailable),
        );
        await inventory;
        await _paint(tester);
        expect(find.byType(WalletEntryPublicScreen), findsNothing);
        expect(find.byType(StorageScreen), findsOneWidget);
        expect(find.byType(HomeContent), findsNothing);
        expect(native.comparisons, 0);
        return;
      }
      if (outcome == 'cancelToRetry') {
        biometric.complete(
          native.need(
            operation,
            feedback: CredentialFeedback.biometricCancelled,
          ),
        );
        await _paint(tester);
        expect(find.byType(CredentialRouteForm), findsNothing);
        expect(credentials.inputEnabled, isFalse);
        await tester.tap(find.text('Try Biometrics again'));
        await _paint(tester);
        expect(find.text('Vizor Vault'), findsNothing);
        expect(
          find.image(const AssetImage('assets/marks/vault-lock.webp')),
          findsWidgets,
        );
        expect(find.text('Try Biometrics again'), findsNothing);
      } else {
        biometric.complete(CredentialDone(operation, native.terminal));
      }
      for (var frame = 0; frame < 4; frame++) {
        await _paint(tester);
        expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
        expect(find.byType(HomeContent), findsNothing);
      }
      adoption.complete(VaultEntryOpened(await vault.inventory()));
      for (var frame = 0; frame < 4; frame++) {
        await _paint(tester);
        expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
        expect(find.byType(HomeContent), findsNothing);
      }
      context.complete(null);
      await inventory;
      for (var frame = 0; frame < 4; frame++) {
        await _paint(tester);
        expect(find.byType(WalletEntryPublicScreen), findsNothing);
        expect(find.byType(CredentialRouteForm), findsNothing);
        expect(find.byType(HomeContent), findsOneWidget);
        expect(
          find.image(const AssetImage('assets/marks/vault-lock.webp')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      }
      expect(native.comparisons, 0);
      expect(native.biometricRetries, outcome == 'cancelToRetry' ? 1 : 0);
      expect(native.readyCalls, isEmpty);
    });
  }
  for (final method in CredentialMethod.values) {
    for (final outcome in [
      'ready',
      'publicLock',
      'failure',
      'expired',
      'metadataExpired',
      'afterPromptReady',
      'afterPromptCancel',
      'afterPromptDoneInactive',
    ]) {
      testWidgets('${method.name} retains cleared paint until $outcome', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final native = CredentialOperationActor()
          ..terminal = const CredentialResult(
            CredentialOutcome.completed,
            '0100000000000000',
            false,
            null,
          );
        final prompt = Completer<CredentialStep>();
        final afterPrompt = outcome.startsWith('afterPrompt');
        if (afterPrompt) native.onSubmit = (_, _) => prompt.future;
        late AppController app;
        final credentials = CredentialRouteController(
          native,
          contextFor: (flow) => app.credentialContext(flow),
        );
        final adoption = Completer<VaultEntryResult>();
        final context = Completer<AccountDisplayName?>();
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        vault.onEntry = () async {
          await credentials.run(
            '1'.padLeft(64, '0'),
            CredentialFlow.unlock,
            () async => native.need('1'.padLeft(64, '0'), method: method),
          );
          return adoption.future;
        };
        final signer = VaultController(CustodyObservationNative());
        app = AppController(
          signer,
          vaultService: vault,

          credentialOperations: credentials,
          passphraseService: PassphraseFake(sessions: vault.sessions),
          accountDisplayNameStore: EditorStore()..onLoad = () => context.future,
          networkService: RemovalNetworkService(),
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          credentials.dispose();
          app.dispose();
          signer.dispose();
          if (!adoption.isCompleted) {
            adoption.complete(const VaultEntryCancelled());
          }
          if (!context.isCompleted) context.complete(null);
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await native.dispose();
        });
        final privacy = PrivacyCoverController(
          native,
          clearInput: credentials.clearForPrivacy,
          released: credentials.restoreAfterPrivacy,
        );
        addTearDown(privacy.dispose);
        privacy.addListener(() => app.onNativePrivacyCover(privacy.current!));
        final publicLock = outcome == 'publicLock';
        final initial = publicLock
            ? const PrivacyCover(3, 2, PrivacyState.open)
            : const PrivacyCover(1, 1, PrivacyState.locked);
        native.covers.add(initial);
        await privacy.acknowledgeFrame(initial);
        native.readyCalls.clear();
        if (publicLock) {
          native.covers.add(const PrivacyCover.settledLock(5, 3));
          native.onSubmit = (operation, _) async {
            native.covers.add(const PrivacyCover(5, 3, PrivacyState.open));
            return CredentialDone(operation, native.terminal);
          };
        }
        final inventory = app.refreshInventory();
        await _paint(tester);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (_, child) => AppPrivacyHost(
              privacy: privacy,
              lockFailure: false,
              child: CredentialRoutePresenter(
                credentials: credentials,
                child: child!,
              ),
            ),
            home: ProductShell(controller: app),
          ),
        );
        await _paint(tester);
        final original = tester.element(find.byType(CredentialRouteForm));
        final payload = method == CredentialMethod.pin
            ? SecretPayload.pin(Uint8List.fromList([49, 50, 51, 52, 53, 54]))
            : SecretPayload.password(
                Uint8List.fromList('PublicFixture1!'.codeUnits),
              );
        // Input may remain untimed. Only successful-result presentation gets
        // the local bound; neither input nor native checking gets a new timer.
        if (outcome == 'expired') {
          await tester.pump(const Duration(minutes: 3));
          expect(credentials.inputEnabled, isTrue);
        }
        final submitting = credentials.submit(payload);
        if (afterPrompt) {
          await _paint(tester);
          credentials.setForeground(false);
          app.onLifecycle(AppLifecycleState.inactive);
          await _paint(tester);
          expect(find.byType(CredentialRouteForm), findsNothing);
          final reply = outcome == 'afterPromptCancel'
              ? native.need(
                  '1'.padLeft(64, '0'),
                  method: method,
                  feedback: CredentialFeedback.biometricCancelled,
                )
              : CredentialDone('1'.padLeft(64, '0'), native.terminal);
          if (outcome == 'afterPromptDoneInactive') {
            prompt.complete(reply);
            await submitting;
            await _paint(tester);
            expect(find.byType(CredentialRouteForm), findsNothing);
          }
          app.onLifecycle(AppLifecycleState.resumed);
          credentials.setForeground(true);
          if (!prompt.isCompleted) prompt.complete(reply);
        }
        await submitting;
        if (publicLock) {
          expect(privacy.current, const PrivacyCover(5, 3, PrivacyState.open));
          expect(privacy.covered, isFalse);
        }
        if (outcome == 'afterPromptCancel') {
          await _paint(tester);
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(find.text('Try Biometrics again'), findsOneWidget);
          expect(credentials.inputEnabled, isFalse);
          expect(payload.isDisposed, isTrue);
          expect(native.comparisons, 1);
          expect(native.issued, 2);
          return;
        }
        for (var frame = 0; frame < 4; frame++) {
          await _paint(tester);
          expect(
            find.byType(CredentialRouteForm),
            afterPrompt ? findsNothing : findsOneWidget,
            reason: 'native terminal must not uncover loading frame $frame',
          );
          if (afterPrompt) {
            expect(find.byType(WalletEntryPublicScreen), findsWidgets);
          } else {
            expect(
              tester.element(find.byType(CredentialRouteForm)),
              same(original),
            );
          }
          expect(credentials.inputEnabled, isFalse);
          expect(payload.isDisposed, isTrue);
          expect(native.comparisons, 1);
        }
        if (outcome == 'failure') {
          adoption.completeError(const NativeFailure('vault_expired'));
          await inventory;
          await _paint(tester);
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(find.byType(StorageScreen), findsOneWidget);
          expect(find.byType(HomeContent), findsNothing);
          expect(native.comparisons, 1);
          expect(native.readyCalls, isEmpty);
          return;
        }
        if (outcome == 'expired') {
          await tester.pump(const Duration(seconds: 14));
          expect(
            find.byType(CredentialRouteForm),
            afterPrompt ? findsNothing : findsOneWidget,
          );
          await tester.pump(const Duration(seconds: 1));
          await _paint(tester);
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(find.byType(StorageScreen), findsOneWidget);
          expect(find.byType(HomeContent), findsNothing);
          // A result that arrives after expiry cannot adopt Home or spend a
          // second credential capability automatically.
          adoption.complete(VaultEntryOpened(await vault.inventory()));
          context.complete(null);
          await inventory;
          for (var frame = 0; frame < 4; frame++) {
            await _paint(tester);
            expect(find.byType(HomeContent), findsNothing);
          }
          expect(native.comparisons, 1);
          expect(native.readyCalls, isEmpty);
          return;
        }
        adoption.complete(VaultEntryOpened(await vault.inventory()));
        for (var frame = 0; frame < 4; frame++) {
          await _paint(tester);
          expect(
            find.byType(CredentialRouteForm),
            afterPrompt ? findsNothing : findsOneWidget,
          );
          expect(credentials.inputEnabled, isFalse);
        }
        if (outcome == 'metadataExpired') {
          await tester.pump(const Duration(seconds: 15));
          await _paint(tester);
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(find.byType(StorageScreen), findsOneWidget);
          expect(find.byType(HomeContent), findsNothing);
          context.complete(null);
          await inventory;
          for (var frame = 0; frame < 4; frame++) {
            await _paint(tester);
            expect(find.byType(HomeContent), findsNothing);
            expect(app.canManageWallet, isFalse);
          }
          expect(native.comparisons, 1);
          expect(native.readyCalls, isEmpty);
          return;
        }
        context.complete(null);
        await inventory;
        for (var frame = 0; frame < 4; frame++) {
          await _paint(tester);
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(find.byType(HomeContent), findsOneWidget);
          expect(
            find.image(const AssetImage('assets/marks/vault-lock.webp')),
            findsNothing,
          );
          expect(find.byType(StorageScreen), findsNothing);
          expect(tester.takeException(), isNull);
        }
        expect(native.readyCalls, isEmpty);
      });
    }
  }
}
