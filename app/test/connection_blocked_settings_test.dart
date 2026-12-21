import 'dart:ui' show Tristate;
import 'dart:async';

import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);
  test(
    'connection arrival does not cancel an already admitted hidden opening',
    () async {
      final service = ConnectionFake();
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      final rig = RetirementRig(connections: connections);
      addTearDown(() async {
        await rig.dispose();
        connections.dispose();
      });
      await connections.refresh();
      await rig.app.refreshInventory();
      final pending = Completer<PassphraseOutcome>();
      rig.passphrase.onLaunch = () => pending.future;
      final opening = rig.app.openPassphraseWallet();
      await Future<void>.delayed(Duration.zero);
      expect(rig.passphrase.launches, hasLength(1));
      service.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      await connections.refresh();
      expect(rig.app.homeConnectionBlocked, isTrue);
      expect(rig.passphrase.cancellations, isEmpty);
      rig.passphrase.selected = WalletContextKind.passphrase;
      pending.complete(PassphraseOutcome.opened);
      await opening;
      expect(rig.app.hasPassphraseWallet, isTrue);
      await rig.app.closePassphraseWallet();
      expect(rig.app.hasPassphraseWallet, isFalse);
      expect(rig.passphrase.closures, hasLength(1));
    },
  );
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '$platform online Home opens remediation only after an action',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'public-online',
          size: const Size(390, 844),
          textScale: 1,
          brightness: Brightness.light,
        ), safeArea: true);
        final service = ConnectionFake();
        if (platform == TargetPlatform.iOS) {
          service.support = ConnectionSupport.iosPath;
          service.result = const ConnectionObservation.networkPath(
            NetworkConnectionStatus.detected,
            {ConnectionInterface.wifi},
            ConnectionSetting.off,
          );
        } else {
          service.result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.off,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.off,
            locationServices: ConnectionSetting.off,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
        }
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        final rig = RetirementRig(connections: connections);
        addTearDown(() async {
          await rig.dispose();
          connections.dispose();
        });
        await connections.refresh();
        await rig.app.refreshInventory();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: ProductShell(
              controller: rig.app,
              connectionState: connections,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        expect(rig.app.homeConnectionBlocked, isTrue);
        for (final id in [
          VaultSemanticIds.homeConnectWallet,
          VaultSemanticIds.homeShowMyAddress,
          VaultSemanticIds.homeConnectionWarning,
        ]) {
          final action = vaultControl(id);
          await tester.ensureVisible(action);
          await tester.pumpAndSettle();
          await tester.tap(action);
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsOneWidget);
          expect(find.text('Set this phone offline'), findsNothing);
          expect(rig.app.stage, AppStage.shell);
          await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
          await tester.pumpAndSettle();
          await connections.refresh();
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsNothing);
        }
        expect(rig.app.homeConnectionBlocked, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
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
            VaultSemanticIds.passphraseEntry,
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
                (widget) => widget is AnimatedOpacity && widget.opacity == .4,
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
          expect(rig.passphrase.launches, isEmpty);
          service.result = quietConnections;
          await connections.refresh();
          await tester.runAsync(rig.app.openPassphraseWallet);
          service.result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.off,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.off,
            locationServices: ConnectionSetting.off,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
          await connections.refresh();
          await tester.pumpAndSettle();
          expect(rig.app.homeConnectionBlocked, isTrue);
          expect(rig.app.hasPassphraseWallet, isTrue);
          final close = vaultControl(VaultSemanticIds.passphraseEntry);
          await tester.ensureVisible(close);
          await tester.pumpAndSettle();
          expect(find.text('Unlock passphrase account'), findsOneWidget);
          expect(
            tester
                .getSemantics(close)
                .getSemanticsData()
                .flagsCollection
                .isEnabled,
            Tristate.isFalse,
          );
          await tester.tap(close);
          await tester.pumpAndSettle();
          expect(find.text('Return'), findsNothing);
          expect(find.byType(BottomSheet), findsOneWidget);
          expect(rig.passphrase.closures, isEmpty);
          await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
          service.result = quietConnections;
          await connections.refresh();
          await tester.pumpAndSettle();
          await tester.tap(close);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Return'));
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
            VaultSemanticIds.passphraseEntry,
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
