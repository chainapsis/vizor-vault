import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/credential_operation_actor.dart';

void main() {
  for (final lateState in [PrivacyState.lockUnconfirmed, PrivacyState.locked]) {
    testWidgets('latched failure guidance survives late $lateState', (
      tester,
    ) async {
      final rig = RetirementRig();
      final native = CredentialOperationActor();
      final privacy = PrivacyCoverController(native, clearInput: () {});
      void forward() {
        final c = privacy.current;
        if (c != null) rig.app.onNativePrivacyCover(c);
      }

      privacy.addListener(forward);
      final semantics = tester.ensureSemantics();
      native.onReady = (_) async => const PrivacyUnsafe();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        privacy.removeListener(forward);
        privacy.dispose();
        await native.dispose();
        await rig.dispose();
      });
      try {
        await rig.app.refreshInventory();
        native.covers.add(const PrivacyCover(5, 1, PrivacyState.open));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ListenableBuilder(
              listenable: rig.app,
              builder: (context, _) => AppPrivacyHost(
                privacy: privacy,
                lockFailure: rig.app.privacyLockFailure,
                child: const Scaffold(body: Text('Private route')),
              ),
            ),
          ),
        );
        native.covers.add(const PrivacyCover(6, 2, PrivacyState.unavailable));
        for (var i = 0; i < 6; i++) {
          await tester.pump();
        }
        expect(rig.app.privacyLockFailure, isTrue);
        expect(
          find.text(ScreenCopy.reopenBeforeProtectedAction),
          findsOneWidget,
        );
        native.covers.add(PrivacyCover(7, 3, lateState));
        for (var i = 0; i < 6; i++) {
          await tester.pump();
        }
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.app.privacyLockFailure, isTrue);
        expect(privacy.covered, isTrue);
        expect(find.bySemanticsLabel('Private route'), findsNothing);
        final painted = tester
            .widget<WalletEntryPublicScreen>(
              find.byType(WalletEntryPublicScreen),
            )
            .state;
        expect(painted, WalletEntryPublicState.lockFailure);
        expect(
          find.text(ScreenCopy.reopenBeforeProtectedAction),
          findsOneWidget,
        );
      } finally {
        semantics.dispose();
      }
    });
  }
}
