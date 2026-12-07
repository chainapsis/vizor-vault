import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/settings/screens/offline_update_screen.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

Future<void> _edgeBack(WidgetTester tester) async {
  final gesture = await tester.startGesture(const Offset(1, 380));
  for (var i = 0; i < 8; i++) {
    await gesture.moveBy(const Offset(12, 0));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await gesture.up();
  await _frames(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final page in [
    ('name', VaultSemanticIds.settingsName),
    ('unlock', VaultSemanticIds.settingsUnlockMethod),
    ('offline', VaultSemanticIds.settingsProtection),
    ('signing', VaultSemanticIds.settingsSigning),
    ('log empty', VaultSemanticIds.settingsSecurityLog),
    ('log list', VaultSemanticIds.settingsSecurityLog),
    ('log loading', VaultSemanticIds.settingsSecurityLog),
    ('log failure', VaultSemanticIds.settingsSecurityLog),
  ]) {
    testWidgets(
      'Settings ${page.$1} returns exactly one route by iOS edge Back',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        final pending = Completer<Object?>();
        WalletSelectionController.observe('0100000000000000');
        messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
          call,
        ) async {
          if (call.method == 'walletSelectionSession') {
            return {'version': 1, 'session': WalletSelectionController.latest};
          }
          if (call.method == 'securityLogRead') {
            if (page.$1 == 'log loading') return pending.future;
            if (page.$1 == 'log failure') {
              throw PlatformException(code: 'vault_unavailable');
            }
            return {
              'version': 1,
              'session': WalletSelectionController.latest,
              'events': [
                if (page.$1 == 'log list')
                  for (var i = 0; i < 20; i++)
                    {'kind': 4, 'timestamp': 1000 + i},
              ],
            };
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() async {
          if (!pending.isCompleted) {
            pending.complete({
              'version': 1,
              'session': WalletSelectionController.latest,
              'events': [],
            });
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await rig.dispose();
          messenger.setMockMethodCallHandler(
            PlatformCapabilityClient.channel,
            null,
          );
        });
        rig.vault.signingSettings = const VaultSigningSettings(
          usesPassword: false,
          biometricName: 'Face ID',
          biometricEnabled: true,
          biometricAvailable: true,
          policy: VaultSigningPolicy.credential,
        );
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            home: ProductShell(controller: rig.app),
          ),
        );
        await _frames(tester);
        final entry = vaultControl(page.$2);
        await Scrollable.ensureVisible(tester.element(entry), alignment: 0.5);
        await _frames(tester);
        await tester.tap(entry);
        await _frames(tester);
        final scaffold = find.byType(StepScaffold).last;
        expect(scaffold, findsOneWidget);
        final navigator = Navigator.of(tester.element(scaffold));
        expect(navigator.canPop(), isTrue);
        if (page.$1 == 'log list') {
          await tester.dragFrom(const Offset(185, 450), const Offset(0, -160));
          await _frames(tester);
        }
        await _edgeBack(tester);
        expect(navigator.canPop(), isFalse);
        expect(rig.app.section, AppSection.settings);
        expect(find.text('Settings'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('pushed update guide edge Back returns to its refusal owner', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var closes = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
        home: RequestRefusalPage(
          presentation: (
            title: 'Update needed',
            tone: ResultTone.warn,
            detail: 'Update before trying again.',
            action: RefusalAction.update,
            showSupport: false,
            homeActions: true,
          ),
          detail: 'Update before trying again.',
          close: () => closes++,
          closeIdentifier: 'refusal.close',
          homeIdentifier: 'refusal.home',
        ),
      ),
    );
    await _frames(tester);
    await tester.tap(vaultControl(VaultSemanticIds.settingsOfflineUpdate));
    await _frames(tester);
    expect(find.byType(OfflineUpdateScreen), findsOneWidget);
    await _edgeBack(tester);
    expect(find.byType(OfflineUpdateScreen), findsNothing);
    expect(find.byType(RequestRefusalPage), findsOneWidget);
    expect(closes, 0);
    expect(tester.takeException(), isNull);
  });
}
