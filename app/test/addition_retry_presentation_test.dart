import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'addition_retry_test.dart' show cancelledAddition, choose;
import 'support/credential_operation_actor.dart';
import 'support/vault_semantic_finders.dart';

Future<void> paint(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

void main() {
  for (final mode in RecoveryMode.values) {
    for (final outcome in ['Prepare', 'capacity expiry', 'transfer expiry']) {
      final expires = outcome != 'Prepare';
      final capacityExpires = outcome == 'capacity expiry';
      testWidgets(
        '$mode retains cleared six-dot PIN until $outcome and adopts only a current Prepare result',
        (tester) async {
          tester.view.physicalSize = const Size(375, 812);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          final rig = await cancelledAddition();
          final native = CredentialOperationActor()
            ..terminal = const CredentialResult(
              CredentialOutcome.completed,
              '0100000000000000',
              false,
              null,
            );
          final credentials = CredentialRouteController(
            native,
            contextFor: rig.app.credentialContext,
          );
          final capacity = Completer<bool>();
          final transfer = Completer<WalletAdditionResult>();
          final operation = '1'.padLeft(64, '0');
          rig.vault.onEntry = () async {
            await credentials.run(
              operation,
              CredentialFlow.unlock,
              () async => native.need(operation),
            );
            return VaultEntryOpened(await rig.vault.inventory());
          };
          rig.vault.onCapacityReached = () => capacity.future;
          rig.vault.onBeginAddition = () => transfer.future;
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            if (!capacity.isCompleted) capacity.complete(false);
            if (!transfer.isCompleted) {
              transfer.complete(WalletAdditionResult.locked);
            }
            credentials.dispose();
            await rig.dispose();
            await native.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => CredentialRoutePresenter(
                credentials: credentials,
                child: child!,
              ),
              home: ProductShell(controller: rig.app),
            ),
          );
          final pending = choose(rig, mode);
          for (var frame = 0; frame < 4; frame++) {
            await paint(tester);
          }
          expect(credentials.inputEnabled, true);
          for (final digit in '123456'.split('')) {
            await tester.tap(
              find.descendant(
                of: find.byType(CredentialRouteForm),
                matching: vaultControl('vault.credential.pin.key.$digit'),
              ),
            );
            await paint(tester);
          }
          void retainedPin() {
            expect(credentials.inputEnabled, false);
            expect(credentials.paintsCredential, true);
            expect(credentials.showsCheckingCover, false);
            expect(find.byType(CredentialRouteForm), findsOneWidget);
            expect(
              tester
                  .widget<VaultPinDots>(
                    find.descendant(
                      of: find.byType(CredentialRouteForm),
                      matching: find.byType(VaultPinDots),
                    ),
                  )
                  .length,
              6,
            );
            expect(find.byType(HomeContent), findsNothing);
          }

          for (var frame = 0; frame < 4; frame++) {
            await tester.pump(const Duration(milliseconds: 100));
            retainedPin();
          }
          expect(native.comparisons, 1);
          if (!capacityExpires) {
            capacity.complete(false);
            for (var frame = 0; frame < 4; frame++) {
              await paint(tester);
              retainedPin();
            }
          }
          expect(rig.vault.walletAdditions, capacityExpires ? 1 : 2);
          if (expires) {
            await tester.pump(const Duration(seconds: 15));
            await paint(tester);
            expect(credentials.paintsCredential, false);
            expect(rig.app.stage, AppStage.storageBlocked);
            expect(find.byType(StorageScreen), findsOneWidget);
          }
          if (capacityExpires) {
            capacity.complete(false);
          } else {
            transfer.complete(WalletAdditionResult.locked);
          }
          await tester.runAsync(() => pending);
          await tester.pumpAndSettle();
          expect(find.byType(HomeContent), findsNothing);
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(
            rig.app.stage,
            expires ? AppStage.storageBlocked : AppStage.checklist,
          );
          expect(rig.app.hasWalletAdditionRoute, !expires);
          expect(rig.vault.walletAdditions, capacityExpires ? 1 : 2);
          expect(rig.vault.walletLocks, expires && !capacityExpires ? 2 : 1);
          if (!expires) {
            expect(
              vaultControl(VaultSemanticIds.setupCheckProtection),
              findsOneWidget,
            );
          }
          expect(native.comparisons, 1);
        },
      );
    }
  }
}
