import 'support/credential_terminal_fixture.dart';
import 'support/account_display_native_fake.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final confirmedCancellation in [true, false]) {
    testWidgets(
      confirmedCancellation
          ? 'exact removal cancellation restores consent and Keep returns to Settings'
          : 'absent after an unconfirmed launch keeps removal unconfirmed',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        final calls = <String>[];
        final attempts = <String>[];
        final client = PlatformRetirementClient(
          credentialOperations: const TerminalCredentialRunner(),
        );
        mockCredentialMethods(
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
          PlatformCapabilityClient.channel,
          (call) async {
            final display = accountDisplayNativeReply(call, name: 'Main');
            if (display != null) {
              if (call.method == 'walletSelectionSession') {
                expect(call.arguments, {'version': 1});
              } else {
                expect((call.arguments as Map)['version'], 2);
              }
              return display;
            }
            calls.add(call.method);
            final id = (call.arguments as Map)['id'];
            expect(id, rig.retirement.launches.single);
            attempts.add(id as String);
            if (call.method == 'launchVaultRetirement') {
              if (!confirmedCancellation) {
                throw PlatformException(code: 'retirement_unconfirmed');
              }
              return {'version': 1, 'id': id, 'status': 'cancelled'};
            }
            if (call.method == 'cancelVaultRetirement') {
              return {'version': 1, 'id': id, 'status': 'absent'};
            }
            throw MissingPluginException(call.method);
          },
        );
        addTearDown(() {
          mockCredentialMethods(
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
            PlatformCapabilityClient.channel,
            null,
          );
        });
        rig.retirement.onLaunch = client.launch;
        rig.retirement.onCancel = client.cancel;
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.retirement);
        if (confirmedCancellation) {
          expect(rig.app.retirementMessage, AppMessage.removalCancelled);
          expect(rig.app.canCheckRetirement, isFalse);
          expect(find.text('Check vault removal'), findsNothing);
          expect(
            vaultControl(VaultSemanticIds.retirementRecheck),
            findsNothing,
          );
          expect(calls, ['launchVaultRetirement']);
          await tester.tap(vaultControl(VaultSemanticIds.retirementKeep));
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.shell);
          expect(rig.app.section, AppSection.settings);
          expect(
            find.bySemanticsIdentifier(VaultSemanticIds.screenSettings),
            findsOneWidget,
          );
        } else {
          expect(rig.app.retirementMessage, AppMessage.removalUnconfirmed);
          expect(rig.app.canCheckRetirement, isTrue);
          expect(find.text('Check vault removal'), findsOneWidget);
          expect(calls, ['launchVaultRetirement', 'cancelVaultRetirement']);
          await rig.app.closeRetirement();
          await tester.pumpAndSettle();
          expect(calls, [
            'launchVaultRetirement',
            'cancelVaultRetirement',
            'cancelVaultRetirement',
          ]);
          expect(rig.app.stage, AppStage.retirement);
          expect(rig.app.canCheckRetirement, isTrue);
        }
        expect(tester.takeException(), isNull);
        expect(
          attempts,
          List.filled(
            confirmedCancellation ? 1 : 3,
            rig.retirement.launches.single,
          ),
        );
      },
    );
  }
}
