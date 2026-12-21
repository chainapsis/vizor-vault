import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/settings/native/security_log_client.dart';
import 'package:vizor_vault/features/settings/screens/offline_update_screen.dart';
import 'package:vizor_vault/features/settings/screens/security_log_screen.dart';
import 'package:vizor_vault/features/settings/screens/vault_signing_settings_screen.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';
import 'package:vizor_vault/features/setup/screens/setup_backup_screens.dart';
import 'package:vizor_vault/features/setup/screens/setup_lock_screen.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_outcome_screens.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/button_semantics_audit.dart';
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/material_symbols_test_font.dart';
import 'support/vault_semantic_finders.dart';

void _action() {}

class _LockAdvice implements ScreenLockAdviceClient {
  @override
  Future<ScreenLockAdvice> read() async => ScreenLockAdvice.set;
}

class _UnavailableLog implements SecurityLogClient {
  @override
  Future<List<SecurityLogEvent>> read(String session) async =>
      throw const NativeFailure('vault_unavailable');
  @override
  Future<void> recordSignal(String session, SecurityEventKind kind) async {}
}

Future<void> _mount(
  WidgetTester tester,
  Widget page, {
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      builder: (_, child) => RepaintBoundary(
        key: const ValueKey('button-semantics-capture'),
        child: child!,
      ),
      home: page,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<RetirementRig> _opened(
  WidgetTester tester, {
  bool failedAvatar = false,
}) async {
  final rig = RetirementRig();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await rig.dispose();
  });
  if (failedAvatar) {
    rig.avatars.onLoad = () async =>
        throw const NativeFailure('vault_unavailable');
  }
  await rig.app.refreshInventory();
  rig.app.selectSection(AppSection.settings);
  return rig;
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });

  // These are the production screens with public callbacks, not button replicas.
  final pages = <(String, Widget)>[
    ('welcome initial', WelcomeScreen(onCreate: _action, onRestore: _action)),
    (
      'welcome additional',
      WelcomeScreen(onCreate: _action, onRestore: _action, onBack: _action),
    ),
    (
      'welcome notice',
      WelcomeScreen(
        onCreate: _action,
        onRestore: _action,
        notice: 'Public fixture notice',
        onReviewExposure: _action,
      ),
    ),
    (
      'how it works initial',
      HowItWorksScreen(onBack: _action, onContinue: _action),
    ),
    (
      'how it works additional',
      HowItWorksScreen(onBack: _action, onContinue: _action, another: true),
    ),
    (
      'backup introduction',
      SetupBackupIntroductionScreen(onShowWords: _action, onBack: _action),
    ),
    (
      'backup introduction exposes its primary action without the retired reminder',
      SetupBackupIntroductionScreen(onShowWords: _action, onBack: _action),
    ),
    ('backup exhausted', SetupBackupExhaustedScreen(onShowWords: _action)),
    (
      'backup confirmed',
      SetupBackupConfirmedScreen(
        saving: false,
        onSave: _action,
        onBack: _action,
      ),
    ),
    (
      'backup saving',
      const SetupBackupConfirmedScreen(
        saving: true,
        onSave: null,
        onBack: null,
      ),
    ),
    ('offline update', OfflineUpdateScreen(onDone: _action)),
    ('wallet full', WalletFullScreen(onDone: _action)),
  ];
  for (final (screen, page) in pages) {
    for (final brightness
        in screen == 'wallet full' ? Brightness.values : [Brightness.light]) {
      testWidgets('independent controls: $screen ${brightness.name}', (
        tester,
      ) async {
        await _mount(tester, page, brightness: brightness);
        await expectIndependentControls(
          tester,
          screen: '$screen/${brightness.name}',
        );
      });
    }
  }

  for (final config in [
    (
      method: SetupCredentialMethod.pin,
      availability: SetupBiometricAvailability.available,
      enabled: true,
    ),
    (
      method: SetupCredentialMethod.password,
      availability: SetupBiometricAvailability.available,
      enabled: true,
    ),
    (
      method: SetupCredentialMethod.pin,
      availability: SetupBiometricAvailability.available,
      enabled: false,
    ),
    (
      method: SetupCredentialMethod.pin,
      availability: SetupBiometricAvailability.unavailable,
      enabled: true,
    ),
    (
      method: SetupCredentialMethod.pin,
      availability: SetupBiometricAvailability.noHardware,
      enabled: true,
    ),
  ]) {
    final screen =
        'setup lock ${config.method.name} ${config.availability.name} enabled=${config.enabled}';
    testWidgets('independent controls: $screen', (tester) async {
      await _mount(
        tester,
        SetupLockScreen(
          method: config.method,
          useBiometrics: config.method == SetupCredentialMethod.password,
          biometricName: 'Face ID',
          biometricAvailability: config.availability,
          onMethodChanged: config.enabled ? (_) {} : null,
          onUseBiometricsChanged: config.enabled ? (_) {} : null,
          onContinue: config.enabled ? _action : null,
          onBack: config.enabled ? _action : null,
        ),
      );
      await expectIndependentControls(tester, screen: screen);
    });
  }

  for (final variant in [
    'manual',
    'observed',
    'partial',
    'result',
    'unsafe result',
    'unsupported',
  ]) {
    testWidgets('independent controls: prepare $variant', (tester) async {
      final native = CustodyObservationNative();
      if (variant == 'unsupported') native.status = 'unsupported';
      final service = ConnectionFake();
      if (variant == 'manual') service.support = ConnectionSupport.staticOnly;
      if (variant == 'partial' || variant == 'unsafe result') {
        service.result = const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.unknown,
          wifi: ConnectionSetting.on,
          bluetooth: ConnectionSetting.unknown,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
      }
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      await connections.refresh();
      final rig = RetirementRig(native: native, connections: connections)
        ..empty();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await rig.dispose();
      });
      await rig.app.refreshInventory();
      await rig.app.begin();
      rig.app.continueSetupIntroduction();
      await _mount(
        tester,
        ListenableBuilder(
          listenable: rig.app,
          builder: (_, _) => SetupPreparationScreen(
            controller: rig.app,
            connections: connections,
            checking: rig.app.stage == AppStage.protection,
            screenLockAdvice: _LockAdvice(),
          ),
        ),
      );
      if (variant == 'result' ||
          variant == 'unsafe result' ||
          variant == 'unsupported') {
        await confirmPreparationChecks(tester);
        await rig.app.inspectProtection();
        await tester.pump();
        for (var category = 0; category < 3; category++) {
          await tester.pump(const Duration(milliseconds: 420));
        }
        await tester.pumpAndSettle();
      }
      await expectIndependentControls(tester, screen: 'prepare $variant');
    });
  }

  testWidgets('independent controls: Prepare native probe pending', (
    tester,
  ) async {
    final probe = Completer<Map<String, dynamic>>();
    final native = CustodyObservationNative()..onProbe = () => probe.future;
    final connections = ConnectionStateController(ConnectionFake())
      ..onLifecycle(AppLifecycleState.resumed);
    addTearDown(connections.dispose);
    await connections.refresh();
    final rig = RetirementRig(native: native, connections: connections)
      ..empty();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
    });
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    await _mount(
      tester,
      ListenableBuilder(
        listenable: rig.app,
        builder: (_, _) => SetupPreparationScreen(
          controller: rig.app,
          connections: connections,
          checking: rig.app.stage == AppStage.protection,
          screenLockAdvice: _LockAdvice(),
        ),
      ),
    );
    await confirmPreparationChecks(tester);
    final checking = rig.app.inspectProtection();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    try {
      await expectIndependentControls(
        tester,
        screen: 'Prepare real native probe pending',
      );
    } finally {
      // Complete with the existing public fixture observation, even after an
      // audit failure, so the probe does not outlive its mounted owner.
      probe.complete(await CustodyObservationNative().probe());
      await checking;
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('independent controls: Settings bottom rows', (tester) async {
    final rig = await _opened(tester);
    await _mount(tester, ProductShell(controller: rig.app));
    final update = vaultControl(VaultSemanticIds.settingsOfflineUpdate);
    await Scrollable.ensureVisible(tester.element(update), alignment: .8);
    await tester.pumpAndSettle();
    await expectIndependentControls(tester, screen: 'Settings bottom rows');
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'independent controls: Settings Offline Done and confirmations ${brightness.name}',
      (tester) async {
        final rig = await _opened(tester);
        await _mount(
          tester,
          ProductShell(controller: rig.app),
          brightness: brightness,
        );
        final row = vaultControl(VaultSemanticIds.settingsProtection);
        await Scrollable.ensureVisible(tester.element(row), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        await expectIndependentControls(
          tester,
          screen: 'Settings Offline check manual/${brightness.name}',
        );
      },
    );
  }

  for (final variant in ['credential', 'both', 'off', 'read failure']) {
    testWidgets('independent controls: signing settings $variant', (
      tester,
    ) async {
      final rig = await _opened(tester);
      final settings = VaultSigningSettings(
        usesPassword: false,
        biometricName: 'Face ID',
        biometricEnabled: variant != 'off',
        biometricAvailable: true,
        policy: variant == 'both'
            ? VaultSigningPolicy.credentialThenBiometrics
            : VaultSigningPolicy.credential,
      );
      rig.vault.signingSettings = settings;
      if (variant == 'read failure') {
        rig.vault.onReadSigningSettings = () async =>
            throw const NativeFailure('invalid_vault_signing_settings');
      }
      await _mount(
        tester,
        VaultSigningSettingsScreen(
          controller: rig.app,
          initial: variant == 'read failure' ? null : settings,
          initialReadFailed: variant == 'read failure',
          onChanged: (_) {},
          onOpenUnlockMethod: () async {},
        ),
      );
      await expectIndependentControls(
        tester,
        screen: 'signing settings $variant',
      );
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'independent controls: Security log Try again ${brightness.name}',
      (tester) async {
        final rig = await _opened(tester);
        WalletSelectionController.observe('0100000000000000');
        final session = rig.app.securityLogSession!;
        await _mount(
          tester,
          SecurityLogScreen(
            controller: rig.app,
            session: session,
            epoch: rig.app.walletPresentationEpoch,
            client: _UnavailableLog(),
          ),
          brightness: brightness,
        );
        await expectIndependentControls(
          tester,
          screen: 'Security log read failure/${brightness.name}',
        );
      },
    );
  }

  testWidgets('compact name editor clears the Save dock', (tester) async {
    final rig = await _opened(tester);
    await _mount(tester, WalletNamePage(controller: rig.app));
    tester.view.physicalSize = const Size(360, 667);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 310);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(TextField)).bottom,
      lessThan(tester.getRect(find.text('Save')).top),
    );
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
  });

  for (final failedAvatar in [false, true]) {
    testWidgets(
      'independent controls: Name avatar selected/retry failed=$failedAvatar',
      (tester) async {
        final rig = await _opened(tester, failedAvatar: failedAvatar);
        await _mount(tester, WalletNamePage(controller: rig.app));
        await expectIndependentControls(
          tester,
          screen: 'Name failedAvatar=$failedAvatar',
        );
      },
    );
  }
}
