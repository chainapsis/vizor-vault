import 'support/account_display_native_fake.dart';

import 'support/setup_test_steps.dart';

import 'dart:math' as math;

import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/account_avatar_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts();
  });

  for (final viewport in remainingScreenViewports.where(
    (item) => !item.name.startsWith('375'),
  )) {
    testWidgets('pilot setup and wallet surfaces ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'walletSelectionSession' => {
            'version': 1,
            'session': '0500000000000000',
          },
          'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 1},
          'oneTimeAddressVerificationRead' => {'version': 1, 'enabled': false},
          'readScreenLockAdvice' => {'version': 1, 'state': 'set'},
          'appVersion' => {
            'version': 1,
            'name': '0.1.0',
            'build': '2026102124',
            'supportedNetworkUpgrade': 'NU7',
          },
          _ =>
            accountDisplayNativeReply(call) ??
                (throw MissingPluginException(call.method)),
        },
      );
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService();
      final recovery = RecordingRecoveryService();
      final account = RecordingAccountService();
      final connectionService = ConnectionFake()
        ..support = ConnectionSupport.iosPath
        ..result = const ConnectionObservation.networkPath(
          NetworkConnectionStatus.notDetected,
          {},
          ConnectionSetting.off,
        );
      final connections = ConnectionStateController(connectionService)
        ..onLifecycle(AppLifecycleState.resumed);
      final controller = AppController(
        signer,
        connections: connections,
        vaultService: vault,

        recoveryService: recovery,
        passphraseService: PassphraseFake(sessions: vault.sessions),
        accountService: account,
        accountDisplayNameStore: _Names(),
        accountAvatarStore: MemoryAvatarStore(),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        signer.dispose();
        connections.dispose();
        await account.privacy.close();
        messenger.setMockMethodCallHandler(channel, null);
      });
      await controller.refreshInventory();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(
            viewport.brightness,
            platform: TargetPlatform.iOS,
          ),
          debugShowCheckedModeBanner: false,
          home: RepaintBoundary(
            key: boundary,
            child: ProductShell(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> shot(String name) => captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'pilot-$name',
        viewport: viewport,
        primaryControls: [],
        devicePixelRatio: 3,
      );
      Future<void> tap(String id) async {
        if (id == VaultSemanticIds.setupCreate &&
            controller.stage == AppStage.protection) {
          for (var category = 0; category < 3; category++) {
            await tester.pump(const Duration(milliseconds: 420));
          }
          await tester.pumpAndSettle();
        }
        final control = vaultControl(id);
        if (!control.hitTestable().evaluate().any((_) => true)) {
          await Scrollable.ensureVisible(
            tester.element(control),
            alignment: .5,
          );
          await tester.pumpAndSettle();
        }
        expect(control.hitTestable(), findsOneWidget, reason: id);
        await tester.tap(control);
        await tester.pumpAndSettle();
      }

      expect(find.byType(VaultLogoMetal), findsOneWidget);
      expect(find.text('Set up new vault'), findsOneWidget);
      await shot('welcome');
      await tap(VaultSemanticIds.setupCreate);
      await continueSetupLockThroughUi(tester);
      expect(find.text('Two phones,\none wallet'), findsOneWidget);
      await shot('how-it-works');
      await tap(VaultSemanticIds.setupHowContinue);
      expect(find.text('Prepare this phone'), findsOneWidget);
      expect(find.bySemanticsLabel('Step 1 of 3: Prepare'), findsOneWidget);
      expect(find.text('Screenshots are off in Vizor Vault.'), findsNothing);
      await shot('prepare');
      final check = tester.widget<Semantics>(
        vaultControl(VaultSemanticIds.setupCheckProtection),
      );
      expect(check.properties.enabled, isFalse);
      await confirmPreparationChecks(tester);
      await tap(VaultSemanticIds.setupCheckProtection);
      expect(find.text('Vizor Vault checks'), findsOneWidget);
      expect(find.text('You confirmed'), findsOneWidget);
      await shot('readiness');
      await tap(VaultSemanticIds.setupCreate);
      await continueSetupLockThroughUi(tester);
      expect(controller.recoveryMessage, isNull);
      expect(controller.stage, AppStage.protection);
      expect(vault.state, VaultState.empty);
      recovery.onLaunch = () async {
        vault
          ..state = VaultState.locked
          ..profile = RecoveryProfile.androidStrongBox.wireId;
        return RecoveryOutcome.completed;
      };
      await tap(VaultSemanticIds.setupCreate);
      await continueSetupLockThroughUi(tester);
      expect(vaultControl(VaultSemanticIds.screenAccountExport), findsNothing);
      expect(controller.accountNames.value.customLabel, isNull);
      expect(controller.homeWalletName, defaultAccountDisplayName);
      expect(find.text('Scan request'), findsOneWidget);
      expect(find.text('Connect Vizor Wallet'), findsOneWidget);
      // The first Home enters after its bounded 700 ms lock wait.
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(find.text('My address'), findsOneWidget);
      expect(find.text('Account 0'), findsNothing);
      expect(find.text('Zcash mainnet'), findsNothing);
      await shot('home');
      await tap(VaultSemanticIds.homeConnectWallet);
      expect(find.text('Connect Vizor Wallet'), findsOneWidget);
      expect(find.text('Later'), findsNothing);
      await shot('home-connect');
      final back = vaultControl(VaultSemanticIds.actionBack);
      final primary = vaultControl(VaultSemanticIds.accountExportApprove);
      expect(back.hitTestable(), findsOneWidget);
      expect(primary.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(back).bottom,
        lessThan(tester.getRect(primary).top),
      );
      await tap(VaultSemanticIds.actionBack);
      await tap(VaultSemanticIds.settingsEntry);
      expect(find.text('ABCD EF01'), findsOneWidget);
      expect(controller.oneTimeAddressVerification.available, isTrue);
      expect(find.text('Vault'), findsOneWidget);
      expect(find.text('Security'), findsOneWidget);
      expect(find.text('Account'), findsNothing);
      expect(find.text('Appearance'), findsNothing);
      expect(find.text('Protection details'), findsNothing);
      expect(find.text('Unlock method'), findsOneWidget);
      expect(
        find.descendant(
          of: vaultControl(VaultSemanticIds.settingsUnlockMethod),
          matching: find.text('PIN'),
        ),
        findsOneWidget,
      );
      expect(
        vaultControl(VaultSemanticIds.settingsChangePasscode),
        findsNothing,
      );
      expect(vaultControl(VaultSemanticIds.settingsBiometrics), findsNothing);
      expect(find.text('1 of 5'), findsOneWidget);
      final settingsScroll = find
          .ancestor(
            of: find.text('ABCD EF01'),
            matching: find.byType(Scrollable),
          )
          .first;
      final settingsPosition = tester
          .state<ScrollableState>(settingsScroll)
          .position;
      expect(settingsPosition.pixels, settingsPosition.minScrollExtent);
      await shot('settings-top');
      expect(settingsPosition.maxScrollExtent, greaterThan(0));
      settingsPosition.jumpTo(settingsPosition.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(settingsPosition.pixels, settingsPosition.maxScrollExtent);
      expect(find.text('Remove this vault').hitTestable(), findsOneWidget);
      await shot('settings-bottom');
      settingsPosition.jumpTo(settingsPosition.minScrollExtent);
      await tester.pumpAndSettle();
      await tap(VaultSemanticIds.settingsConnectWallet);
      expect(find.text('Show QR'), findsOneWidget);
      await tap(VaultSemanticIds.actionBack);
      expect(vaultControl(VaultSemanticIds.screenSettings), findsOneWidget);
      await tap(VaultSemanticIds.settingsName);
      await shot('name-and-picture');
      const alias = 'Daily spending vault';
      await tester.enterText(find.byType(TextField), alias);
      await tap(VaultSemanticIds.settingsNameSave);
      expect(controller.accountDisplayName.customLabel, alias);
      await controller.accountNames.clear();
      await tester.pumpAndSettle();
      expect(controller.accountNames.value.customLabel, isNull);
      expect(controller.homeWalletName, defaultAccountDisplayName);
      await tap(VaultSemanticIds.settingsName);
      await tap(VaultSemanticIds.actionBack);
      await tap(VaultSemanticIds.settingsProtection);
      void expectSignal(ConnectionSignal signal) {
        if (signal == ConnectionSignal.manual) {
          expect(find.byType(ConnectionSignalPanel), findsNothing);
          expect(
            tester.getSize(
              find.byKey(const ValueKey('offline-check-manual-mark')),
            ),
            const Size.square(48),
          );
          return;
        }
        expect(
          tester
              .widget<ConnectionSignalPanel>(find.byType(ConnectionSignalPanel))
              .signal,
          signal,
        );
      }

      expect(find.text('Not connected'), findsOneWidget);
      expectSignal(ConnectionSignal.observedOff);
      expect(tester.getSize(find.byType(ConnectionSignalPanel)).height, 164);
      expect(find.text('Vizor Vault checks'), findsNothing);
      expect(vaultControl('vault.settings.confirm_location'), findsNothing);
      expect(find.text('You confirm'), findsOneWidget);
      expect(find.text('Check manually'), findsNothing);
      expect(vaultControl('vault.settings.confirm_airplane'), findsOneWidget);
      expect(vaultControl('vault.settings.confirm_wifi'), findsOneWidget);
      expect(vaultControl('vault.settings.confirm_bluetooth'), findsOneWidget);
      expect(find.text('This phone is offline'), findsNothing);
      await shot('offline-check');
      connectionService.result = const ConnectionObservation.networkPath(
        NetworkConnectionStatus.unknown,
      );
      await connections.refresh();
      await tester.pumpAndSettle();
      expect(find.text('Not connected'), findsNothing);
      expect(find.text('Check this phone'), findsOneWidget);
      expectSignal(ConnectionSignal.manual);
      expect(find.text('Check manually'), findsNothing);
      expect(
        vaultControl('vault.settings.confirm_network_path'),
        findsOneWidget,
      );
      expect(vaultControl('vault.settings.confirm_location'), findsOneWidget);
      await shot('offline-check-unknown');
      connectionService.result = const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.wifi},
        ConnectionSetting.off,
      );
      await connections.refresh();
      await tester.pumpAndSettle();
      expect(find.text('This phone is not offline'), findsOneWidget);
      expectSignal(ConnectionSignal.active);
      expect(find.text('Check manually'), findsNothing);
      expect(vaultControl('vault.settings.confirm_airplane'), findsOneWidget);
      expect(vaultControl('vault.settings.confirm_wifi'), findsOneWidget);
      expect(vaultControl('vault.settings.confirm_bluetooth'), findsOneWidget);
      await shot('offline-check-detected');
      await tap(VaultSemanticIds.actionBack);
      await tap(VaultSemanticIds.actionBack);
      expect(controller.homeConnectionBlocked, isTrue);
      controller.openAccountReveal();
      expect(controller.stage, AppStage.shell);
      for (final title in ['Connect Vizor Wallet', 'My address']) {
        final label = find.text(title);
        expect(label, findsOneWidget);
        final tile = find
            .ancestor(
              of: label,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is AnimatedContainer &&
                    widget.decoration is ShapeDecoration,
              ),
            )
            .first;
        final paint =
            tester.widget<AnimatedContainer>(tile).decoration!
                as ShapeDecoration;
        final foreground = tester.widget<Text>(label).style!.color!;
        final background = paint.color!;
        final ink = foreground.computeLuminance();
        final fill = background.computeLuminance();
        final high = math.max(ink, fill);
        final low = math.min(ink, fill);
        expect((high + .05) / (low + .05), greaterThanOrEqualTo(4.5));
        expect(
          find.ancestor(
            of: label,
            matching: find.byWidgetPredicate(
              (widget) => widget is AnimatedOpacity && widget.opacity < 1,
            ),
          ),
          findsNothing,
          reason: 'The disabled label must keep its actual ink contrast.',
        );
      }
      await shot('home-online');
      expect(tester.takeException(), isNull);
    });
  }
}

final class _Names implements AccountDisplayNameClient {
  AccountDisplayName? _value;

  @override
  Future<AccountDisplayName?> load() async => _value;

  @override
  Future<void> save(AccountDisplayName name) async => _value = name;

  @override
  Future<void> clear() async => _value = null;
}
