import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/account_display_native_fake.dart';
import 'support/credential_operation_actor.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final method in [CredentialMethod.pin, CredentialMethod.password]) {
    testWidgets(
      'removal preserves the selected avatar under $method and through edge Back',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        final native = CredentialOperationActor();
        final credentials = CredentialRouteController(
          native,
          contextFor: rig.app.credentialContext,
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          credentials.dispose();
          await native.dispose();
          await rig.dispose();
        });
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        rig.app.openRetirement();
        rig.retirement.onLaunch = (id) async {
          final receipt = await credentials.run(
            id,
            CredentialFlow.removal,
            () async => native.need(
              id,
              purpose: CredentialPurpose.delete,
              method: method,
            ),
          );
          expect(receipt.outcome, CredentialOutcome.cancelled);
          return RetirementStatus.cancelled;
        };
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            builder: (_, child) => VaultKeyboardToolbar(
              child: CredentialRoutePresenter(
                credentials: credentials,
                child: child!,
              ),
            ),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final avatar = find.byType(AccountAvatarImage);
        final name = find.text('Main');
        final profile = tester
            .getRect(avatar)
            .expandToInclude(tester.getRect(name));
        expect(profile.center.dx, closeTo(375 / 2, .01));
        expect(tester.getCenter(avatar).dx, lessThan(375 / 2));
        expect(tester.getTopLeft(name).dx - tester.getTopRight(avatar).dx, 12);
        void checkAvatar({double travel = 375}) {
          expect(
            tester.widget<AccountAvatarImage>(avatar).avatar,
            rig.avatars.stored,
          );
          final actual = tester
              .getRect(avatar)
              .expandToInclude(tester.getRect(name));
          if (travel == 375) {
            expect(actual, profile);
          } else {
            final shift = Offset(-.30 * (375 - travel), 0);
            expect(
              actual,
              rectMoreOrLessEquals(profile.shift(shift), epsilon: .001),
            );
          }
        }

        checkAvatar();
        await tester.drag(
          find.byKey(const ValueKey('slide-to-approve-knob')),
          const Offset(266, 0),
        );
        await tester.pumpAndSettle();
        expect(credentials.frame?.method, method);
        expect(rig.app.accountAvatar, isNull);
        checkAvatar();
        final swipe = await tester.startGesture(const Offset(2, 360));
        await swipe.moveBy(const Offset(160, 0));
        await tester.pump();
        checkAvatar(travel: 160);
        await swipe.up();
        final ground = find.byKey(const ValueKey('credential-return-ground'));
        await tester.pump();
        expect(tester.getTopLeft(ground).dx, closeTo(160, .001));
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (ground.evaluate().isEmpty) {
            checkAvatar();
          } else {
            checkAvatar(travel: tester.getTopLeft(ground).dx);
          }
        }
        expect(ground, findsNothing);
        expect(native.revokes, 1);
        expect(rig.app.retirementMessage, AppMessage.removalCancelled);
        expect(rig.app.canLaunchRetirement, isTrue);
      },
    );
  }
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
                throw PlatformException(code: 'vault_unavailable');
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
