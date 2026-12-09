import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';

import 'addition_retry_test.dart' show cancelledAddition, choose;

void main() {
  for (final mode in RecoveryMode.values) {
    testWidgets(
      '$mode keeps public Welcome during retry admission without entry',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final rig = await cancelledAddition();
        final capacity = Completer<bool>();
        rig.vault.onCapacityReached = () => capacity.future;
        rig.vault.onEntry = () => throw StateError('Retry must stay keyless');
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!capacity.isCompleted) capacity.complete(false);
          await rig.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final welcome = tester.element(find.byType(WelcomeScreen));
        final pending = choose(rig, mode);
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.element(find.byType(WelcomeScreen)), same(welcome));
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(find.byType(HomeContent), findsNothing);
        }
        capacity.complete(false);
        await tester.runAsync(() => pending);
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.hasWalletAdditionRoute, true);
        expect(rig.vault.walletAdditions, 1);
        expect(find.byType(CredentialRouteForm), findsNothing);
        expect(find.byType(HomeContent), findsNothing);
      },
    );
  }
}
