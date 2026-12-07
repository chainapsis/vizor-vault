import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/features/settings/screens/settings_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '$platform blocked Settings rows explain without opening secrets',
      (tester) async {
        tester.view
          ..physicalSize = const Size(375, 812)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        ConnectionSignalPanel.debugDisableMotion = true;
        addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
        final service = ConnectionFake()
          ..result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.off,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.off,
            locationServices: ConnectionSetting.off,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        final rig = RetirementRig(connections: connections);
        addTearDown(() async {
          await rig.dispose();
          connections.dispose();
        });
        await connections.refresh();
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: SettingsScreen(controller: rig.app),
            ),
          );
          await tester.pumpAndSettle();
          for (final id in [
            VaultSemanticIds.settingsConnectWallet,
            VaultSemanticIds.phraseEntry,
          ]) {
            final row = vaultControl(id);
            expect(row, findsOneWidget);
            await tester.ensureVisible(row);
            await tester.pumpAndSettle();
            final data = tester.getSemantics(row).getSemanticsData();
            expect(data.flagsCollection.isEnabled, Tristate.isFalse);
            expect(data.hint, ScreenCopy.connectedToNetwork);
            final opacity = find.descendant(
              of: row,
              matching: find.byWidgetPredicate(
                (widget) => widget is Opacity && widget.opacity == .4,
              ),
            );
            expect(opacity, findsOneWidget);
            await tester.tap(row);
            await tester.pumpAndSettle();
            expect(find.byType(BottomSheet), findsOneWidget);
            expect(rig.app.stage, AppStage.shell);
            expect(rig.phrase.launches, isEmpty);
            await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
            await tester.pumpAndSettle();
          }
          await tester.runAsync(rig.app.openPassphraseWallet);
          await tester.pumpAndSettle();
          expect(rig.app.homeConnectionBlocked, isTrue);
          expect(rig.app.hasPassphraseWallet, isTrue);
          final close = vaultControl(VaultSemanticIds.passphraseEntry);
          await tester.ensureVisible(close);
          await tester.pumpAndSettle();
          expect(find.text('Close hidden vault'), findsOneWidget);
          expect(
            tester
                .getSemantics(close)
                .getSemanticsData()
                .flagsCollection
                .isEnabled,
            Tristate.isTrue,
          );
          await tester.tap(close);
          await tester.pumpAndSettle();
          expect(rig.passphrase.closures, hasLength(1));
          expect(rig.app.hasPassphraseWallet, isFalse);
          rig.app.ignoreHomeConnectionWarning(
            walletEpoch: rig.app.walletPresentationEpoch,
          );
          await tester.pumpAndSettle();
          for (final id in [
            VaultSemanticIds.settingsConnectWallet,
            VaultSemanticIds.phraseEntry,
          ]) {
            final row = vaultControl(id);
            await tester.ensureVisible(row);
            await tester.pumpAndSettle();
            final data = tester.getSemantics(row).getSemanticsData();
            expect(data.flagsCollection.isEnabled, Tristate.isTrue);
            expect(data.hint, isEmpty);
          }
          expect(rig.phrase.launches, isEmpty);
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
