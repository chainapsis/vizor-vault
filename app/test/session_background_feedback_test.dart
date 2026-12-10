import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final lockWhileInactive in [false, true]) {
    test(
      'automatic full-selection Lock discards the former wallet response notice; background=$lockWhileInactive',
      () async {
        final service = RecordingSharedSpendService(canonicalRound: true)
          ..installChannel();
        final signer = VaultController(CustodyObservationNative());
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        final app = AppController(
          signer,
          vaultService: vault,
          passphraseService: PassphraseFake(sessions: vault.sessions),
          waitForHiddenFrame: () async {},
          sharedSpendService: service,
          requestCameraService: RequestCamera(),
        );
        addTearDown(() async {
          await app.requests.close(terminal: true);
          app.dispose();
          signer.dispose();
          await service.dispose();
        });
        await app.refreshInventory();
        await app.openRequestReview();
        service.emitScanReady(app.requests.operationId!);
        for (var i = 0; i < 8; i++) {
          await settle();
        }
        await app.requests.approve();
        expect(app.requests.response, isNotNull);
        await app.hideRequestResponse(completedNormally: false);
        expect(app.requests.hasUnconfirmedResponse, isTrue);
        app.onLifecycle(AppLifecycleState.paused);
        app.onLifecycle(AppLifecycleState.resumed);
        await settle();
        expect(
          app.requests.hasUnconfirmedResponse,
          isTrue,
          reason: 'Grace retains the same wallet selection',
        );
        if (lockWhileInactive) app.onLifecycle(AppLifecycleState.paused);
        vault.sessions.locking();
        vault.sessions.locked();
        await settle();
        if (lockWhileInactive) {
          app.onLifecycle(AppLifecycleState.resumed);
          await settle();
        }
        expect(app.requests.hasUnconfirmedResponse, isFalse);
        expect(app.requests.response, isNull);
        expect(app.requests.hasOwner, isFalse);
        vault.sessions.openBase();
        await app.refreshInventory();
        expect(
          app.requests.hasUnconfirmedResponse,
          isFalse,
          reason: 'The newly opened wallet cannot inherit old round notices',
        );
        await app.lockWallet();
        expect(app.requests.hasUnconfirmedResponse, isFalse);
      },
    );
  }

  for (final lockingSnapshot in [false, true]) {
    testWidgets('foreground removal cancellation keeps its result after Lock '
        'locking snapshot=$lockingSnapshot', (tester) async {
      final rig = RetirementRig();
      final launched = Completer<RetirementStatus>();
      addTearDown(() {
        if (!launched.isCompleted) {
          launched.complete(RetirementStatus.cancelled);
        }
      });
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      rig.app.openRetirement();
      rig.retirement.onLaunch = (_) => launched.future;
      rig.retirement.onCancel = (_) async => RetirementStatus.cancelled;
      final pending = rig.app.launchRetirement();
      await tester.pump();
      rig.app.onLifecycle(AppLifecycleState.paused);
      if (lockingSnapshot) rig.vault.sessions.locking();
      rig.vault.sessions.locked();
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(rig.retirement.cancellations, rig.retirement.launches);
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.retirementMessage, AppMessage.removalCancelled);
      expect(rig.app.hasViewingContext, isFalse);
      final entries = rig.vault.authenticatedInspections;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      // Base returns cancellation to the existing consent surface and Keep control.
      expect(find.text(ScreenCopy.removeThisWallet), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.retirementKeep), findsOneWidget);
      expect(rig.vault.authenticatedInspections, entries);
      launched.complete(RetirementStatus.cancelled);
      await pending;
      await tester.tap(vaultControl(VaultSemanticIds.retirementKeep));
      await tester.pumpAndSettle();
      expect(rig.vault.authenticatedInspections, entries + 1);
      expect(rig.app.stage, AppStage.shell);
    });
  }
}
