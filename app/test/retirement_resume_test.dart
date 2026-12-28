import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

void main() {
  for (final nativeAfterResume in [false, true]) {
    for (final terminal in RetirementStatus.values) {
      testWidgets(
        'unconfirmed removal resumes its exact $terminal receipt${nativeAfterResume ? ' after resume' : ''}',
        (tester) async {
          final rig = RetirementRig();
          addTearDown(rig.dispose);
          await rig.app.refreshInventory();
          // A lost launch reply remains uncertain. A typed busy refusal with
          // an exact absent query is a confirmed non-start, covered separately.
          rig.retirement.onLaunch = (_) =>
              Future.error(const NativeFailure('invalid_retirement_response'));
          rig.retirement.onCancel = (_) async =>
              rig.retirement.cancellations.length == 1
              ? RetirementStatus.absent
              : terminal;
          rig.app.openRetirement();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: ProductShell(controller: rig.app),
            ),
          );
          final launch = rig.app.launchRetirement();
          await tester.pumpAndSettle();
          await launch;
          expect(rig.app.canCheckRetirement, isTrue);
          rig.app.onLifecycle(AppLifecycleState.paused);
          if (nativeAfterResume) {
            rig.app.onLifecycle(AppLifecycleState.resumed);
          }
          rig.walletSelections.retire(1);
          if (!nativeAfterResume) {
            rig.app.onLifecycle(AppLifecycleState.resumed);
          }
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.screenWalletEntryWaiting),
            findsNothing,
          );
          expect(
            vaultControl(
              terminal == RetirementStatus.absent ||
                      terminal == RetirementStatus.cancelled
                  ? VaultSemanticIds.screenRetirement
                  : VaultSemanticIds.screenHome,
            ),
            findsOneWidget,
          );
          expect(rig.retirement.launches, hasLength(1));
          expect(
            rig.retirement.cancellations,
            List.filled(2, rig.retirement.launches.single),
          );
          expect(rig.app.stage, isNot(AppStage.loading));
          expect(find.text('Loading'), findsNothing);
          expect(
            find.text('Check vault removal'),
            terminal == RetirementStatus.absent ? findsOneWidget : findsNothing,
          );
          if (terminal == RetirementStatus.absent) {
            expect(rig.app.canCheckRetirement, isTrue);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
