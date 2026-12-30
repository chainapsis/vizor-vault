import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/current_account_display_fixture.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
      for (final displayingQr in [false, true]) {
        testWidgets(
          '${platform.name} $state closes account ${displayingQr ? 'QR' : 'confirmation'} within grace',
          (tester) async {
            final rig = RetirementRig(waitForHiddenFrame: () async {});
            addTearDown(rig.dispose);
            final display = AccountDisplay.fromNative(
              currentAccountDisplayFixture(),
            );
            addTearDown(display.close);
            rig.account.onReveal = () async => display;
            await rig.app.refreshInventory();
            rig.app.openAccountReveal();
            if (displayingQr) {
              rig.app.acknowledgeAccount(true);
              await rig.app.revealAccount();
            }
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                home: ProductShell(controller: rig.app),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byType(AccountScreen), findsOneWidget);
            expect(
              rig.app.accountDisplay,
              displayingQr ? same(display) : isNull,
            );
            final context = rig.vault.sessions.current!.context;
            final reads = rig.account.reveals.length;
            rig.app.onLifecycle(state);
            await tester.pump();
            expect(find.byType(AccountScreen), findsNothing);
            expect(rig.app.accountDisplay, isNull);
            if (displayingQr) expect(display.isClosed, isTrue);
            await tester.pumpAndSettle();
            expect(find.byType(AccountScreen), findsNothing);
            expect(rig.app.accountDisplay, isNull);
            if (displayingQr) {
              expect(display.isClosed, isTrue);
              expect(rig.account.cancellations, rig.account.reveals);
            }
            expect(rig.vault.sessions.current!.context, context);
            expect(rig.vault.walletLocks, 0);
            rig.app.onLifecycle(AppLifecycleState.resumed);
            await tester.pumpAndSettle();
            expect(find.byType(AccountScreen), findsNothing);
            expect(rig.account.reveals, hasLength(reads));
          },
        );
      }
    }
  }
}
