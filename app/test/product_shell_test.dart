import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/model_copy.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/action_dock.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/unified_scan_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/unified_scan_fakes.dart';

Map<String, dynamic> _review() {
  return requestReviewFixture(List.filled(64, 'a').join());
}

Map<String, dynamic> _teeObservation() => {
  'platform': 'android',
  'status': 'available',
  'physicalValidation': false,
  'details': ['A hardware-enforced TEE key was measured.'],
  'profiles': [
    {
      'id': 'android-tee',
      'status': 'available',
      'securityLevel': 'trusted_environment',
      'hardwareAuthentication': true,
      'reason': 'A hardware-enforced TEE key was measured.',
    },
  ],
};

class ProductNative implements NativeService {
  ProductNative({Map<String, dynamic>? observation})
    : observation =
          observation ??
          {
            'platform': 'android',
            'status': 'available',
            'physicalValidation': false,
            'details': [
              'Capability probes do not establish supported custody.',
            ],
            'profiles': [
              {
                'id': 'android-strongbox',
                'status': 'available',
                'securityLevel': 'strongbox',
                'hardwareAuthentication': true,
                'reason': 'The disposable key matched the requested prototype profile.',
              },
            ],
          };

  final Map<String, dynamic> observation;
  final calls = <Map<String, dynamic>>[];
  var probeCalls = 0;

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(command);
    if (command['op'] == 'open') return _review();
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async {
    probeCalls++;
    return observation;
  }
}

class DelayedResetNative extends ProductNative {
  final resetStarted = Completer<void>();
  final releaseReset = Completer<void>();

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    if (command['op'] == 'reset') {
      if (!resetStarted.isCompleted) resetStarted.complete();
      await releaseReset.future;
      return {'ok': true};
    }
    return super.call(command);
  }
}

VaultController _controller(ProductNative native) => VaultController(
  native,
  fixtureLoader: () async => {'account': '00', 'request': '00'},
);

Future<void> _reachProtection(
  WidgetTester tester, {
  bool restoring = false,
}) async {
  await tester.pumpAndSettle();
  final action = vaultControl(
    restoring ? VaultSemanticIds.setupRestore : VaultSemanticIds.setupCreate,
  );
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  expect(action.hitTestable(), findsOneWidget);
  await tester.tap(action);
  await tester.pumpAndSettle();
  expect(find.text('Prepare this phone'), findsOneWidget);
  await tester.scrollUntilVisible(find.text('Check device protection'), 200);
  expect(
    tester
        .widget<FilledButton>(
          vaultControlDescendant<FilledButton>(
            VaultSemanticIds.setupCheckProtection,
          ),
        )
        .onPressed,
    isNotNull,
  );
  expect(find.byType(CheckboxListTile), findsNothing);
  expect(find.text('Set a screen lock'), findsOneWidget);
  expect(find.text('Keep this phone offline'), findsOneWidget);
  expect(find.text('Install current OS updates'), findsNothing);
  expect(find.text('Prepare a private space'), findsNothing);
  await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
  await tester.pumpAndSettle();
  expect(find.text('Device protection'), findsOneWidget);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  testWidgets('setup screens hint at more content at narrow large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final controller = _controller(ProductNative());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Create wallet').hitTestable(),
      240,
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Set a screen lock and keep this phone offline'),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    for (final task in ['Set a screen lock', 'Keep this phone offline']) {
      await tester.scrollUntilVisible(find.text(task), 160);
      expect(find.text(task), findsOneWidget);
    }
    await tester.scrollUntilVisible(
      find.text('Check device protection').hitTestable(),
      180,
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
    expect(
      find.widgetWithIcon(FilledButton, Icons.security_outlined),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      find.text('Check device protection').hitTestable(),
      180,
    );
    await tester.pumpAndSettle();
    expect(find.text('Check device protection').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'observed protection enables setup while signing integration remains disabled',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final native = ProductNative();
      final controller = _controller(native);
      addTearDown(() async {
        await controller.cancel();
        controller.dispose();
      });

      await tester.pumpWidget(
        VaultApp(
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          controller: controller,
          vaultService: MemoryVaultService(),
        ),
      );
      await tester.pumpAndSettle();
      await _reachProtection(tester);
      await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
      await tester.pumpAndSettle();

      expect(native.probeCalls, 1);
      expect(find.text('This phone can protect your wallet'), findsOneWidget);
      expect(find.text('Secure chip'), findsOneWidget);
      expect(
        find.widgetWithIcon(FilledButton, Icons.security_outlined),
        findsNothing,
      );
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.setupCreate),
        200,
      );
      expect(find.text('Create wallet'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.setupProtectionDetails));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Open limited preview').hitTestable(),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.setupOpenLimitedPreview),
      );
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.setupOpenLimitedPreview));
      await tester.pumpAndSettle();

      expect(find.text('No wallet on this phone'), findsOneWidget);
      expect(find.text('Scan request'), findsNothing);
      expect(find.text('Connect a wallet app'), findsNothing);
      expect(find.text('Open synthetic review'), findsNothing);
      expect(find.text('No wallet on this phone'), findsOneWidget);
      expect(controller.review, isNull);
      await controller.cancel();
    },
  );

  testWidgets('malformed native observation is visible and fails closed', (
    tester,
  ) async {
    final native = ProductNative(
      observation: {
        'platform': 'android',
        'status': 'available',
        'physicalValidation': false,
        'profiles': <Object>[],
      },
    );
    final controller = _controller(native);
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
    );
    await tester.pumpAndSettle();
    await _reachProtection(tester);
    await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();

    expect(find.text('This phone can’t protect a wallet yet'), findsOneWidget);
    expect(controller.capability!.recoveryProfiles, isEmpty);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Open limited preview'), findsNothing);
    expect(find.text('Check protection again'), findsOneWidget);
    await tester.tap(vaultControl(VaultSemanticIds.setupProtectionDetails));
    await tester.pumpAndSettle();
    expect(find.text('Open limited preview'), findsOneWidget);
    expect(
      find.text('The preview has no active wallet and cannot sign.'),
      findsOneWidget,
    );
    await controller.cancel();
  });

  testWidgets(
    'unobserved protection has a plain task mark and one next action',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _controller(ProductNative());
      addTearDown(() async {
        await controller.cancel();
        controller.dispose();
      });
      await tester.pumpWidget(
        VaultApp(
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          controller: controller,
          vaultService: MemoryVaultService(),
        ),
      );
      await _reachProtection(tester);

      expect(find.text('Device protection not checked'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('protection-heading-mark')),
        findsNothing,
      );
      expect(find.byIcon(Icons.phonelink_lock_outlined), findsOneWidget);
      expect(find.text('Other options'), findsNothing);
      expect(find.text('Check protection again'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final tee in [false, true]) {
    testWidgets(
      'automatically selects ${tee ? 'TEE' : 'StrongBox'} without a profile picker',
      (tester) async {
        final signer = _controller(
          ProductNative(observation: tee ? _teeObservation() : null),
        );
        final recovery = RecordingRecoveryService();
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          VaultApp(
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(),
            controller: signer,
            vaultService: MemoryVaultService(),
            recoveryService: recovery,
          ),
        );
        await _reachProtection(tester);
        await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
        await tester.pumpAndSettle();
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.text('This phone can protect your wallet'), findsOneWidget);
        expect(find.text('Secure chip'), findsOneWidget);
        expect(
          find.text(tee ? 'Android trusted environment' : 'Android StrongBox'),
          findsNothing,
        );
        expect(find.text('Open limited preview'), findsNothing);
        await tester.tap(vaultControl(VaultSemanticIds.setupProtectionDetails));
        await tester.pumpAndSettle();
        expect(
          find.text(tee ? 'Android trusted environment' : 'Android StrongBox'),
          findsOneWidget,
        );
        expect(find.text('Check protection again'), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.actionClose));
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
        await tester.pumpAndSettle();
        expect(recovery.calls, [
          (
            RecoveryMode.create,
            tee ? RecoveryProfile.androidTee : RecoveryProfile.androidStrongBox,
          ),
        ]);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('setup and limited preview preserve their back path', (
    tester,
  ) async {
    final controller = _controller(ProductNative());
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await tester.pumpAndSettle();
    expect(find.text('Create wallet'), findsOneWidget);

    await _reachProtection(tester);
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await tester.pumpAndSettle();
    expect(find.text('Prepare this phone'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Check device protection'), 200);
    await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupProtectionDetails));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Open limited preview').hitTestable(),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.setupOpenLimitedPreview),
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupOpenLimitedPreview));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Device protection'), findsOneWidget);
  });

  testWidgets('unmount ignores a delayed synthetic-review reset completion', (
    tester,
  ) async {
    final native = DelayedResetNative();
    final controller = _controller(native);
    addTearDown(() {
      if (!native.releaseReset.isCompleted) native.releaseReset.complete();
      controller.dispose();
    });

    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: controller,
        startInSyntheticReview: true,
      ),
    );
    await tester.tap(vaultControl(VaultSemanticIds.actionBackToPreview));
    await native.resetStarted.future;
    await tester.pumpWidget(const SizedBox.shrink());
    native.releaseReset.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  for (final profile in [
    RecoveryProfile.androidStrongBox,
    RecoveryProfile.androidTee,
  ]) {
    testWidgets(
      'automatic ${profile.name} restore routes to its freshly observed vault',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final native = ProductNative(
          observation: profile == RecoveryProfile.androidTee
              ? _teeObservation()
              : null,
        );
        final signer = _controller(native);
        final vault = MemoryVaultService();
        final recovery = RecordingRecoveryService()
          ..onLaunch = () async {
            vault.state = VaultState.locked;
            vault.profile = profile.wireId;
            return RecoveryOutcome.completed;
          };
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          VaultApp(
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(),
            controller: signer,
            vaultService: vault,
            recoveryService: recovery,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.setupRestore));
        await tester.pumpAndSettle();
        expect(native.probeCalls, 1);
        expect(recovery.calls, [(RecoveryMode.restore, profile)]);
        expect(find.text('Prepare this phone'), findsNothing);
        expect(find.text('Check device protection'), findsNothing);
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.byType(ProtectionScreen), findsNothing);
        expect(find.text('Connect your wallet app'), findsOneWidget);
        expect(find.text('Scan request'), findsOneWidget);
        expect(find.text('Zcash testnet'), findsOneWidget);
        expect(find.textContaining('Zcash testnet ·'), findsNothing);
        expect(find.text('Create wallet'), findsNothing);
      },
    );
  }

  testWidgets('existing and failed bootstrap inventories bypass empty setup', (
    tester,
  ) async {
    final native = ProductNative();
    final signer = _controller(native);
    addTearDown(signer.dispose);
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    );
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        key: const ValueKey('locked'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ready to sign'), findsOneWidget);
    expect(find.byType(HazeActionDock), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Scan request'),
        matching: find.byType(HazeActionDock),
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Show a signing request or receiving address from your wallet app.',
      ),
      findsNothing,
    );
    expect(find.text(signerNetworkState.signerNetworkLabel), findsOneWidget);
    expect(find.text('Create wallet'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pumpAndSettle();
    expect(find.text('Security'), findsNothing);
    expect(find.text('Account'), findsOneWidget);
    expect(find.text('Name'), findsOneWidget);
    expect(find.text('Recovery backup'), findsNothing);
    expect(find.text('Connection'), findsNothing);
    expect(find.text('Privacy'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.settingsProtection));
    await tester.pumpAndSettle();
    expect(find.text('Protection details'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Check device protection').hitTestable(),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    final probesBeforeRetry = native.probeCalls;
    await tester.tap(
      vaultControl(VaultSemanticIds.setupCheckProtection).hitTestable(),
    );
    await tester.pumpAndSettle();
    expect(native.probeCalls, probesBeforeRetry + 1);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    vault.profile = null;
    vault.state = VaultState.inconsistent;
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        key: const ValueKey('inconsistent'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Wallet records do not match'), findsOneWidget);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    vault.state = VaultState.missing;
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        key: const ValueKey('missing'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Protected storage is missing'), findsOneWidget);
    expect(
      find.textContaining('Your wallet data could not be found'),
      findsOneWidget,
    );
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
  });

  testWidgets('busy Home explains why its actions are unavailable', (
    tester,
  ) async {
    final native = ProductNative();
    final signer = _controller(native);
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    );
    final app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: vault,
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    final observed = await vault.inventory();
    final pendingInventory = Completer<VaultInventory>();
    vault.onInventory = () => pendingInventory.future;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    final refresh = app.refreshInventory();
    await tester.pump();

    expect(find.text('Finish the current action'), findsOneWidget);
    expect(
      find.text(
        'Finish the current action on this phone before scanning or changing settings.',
      ),
      findsOneWidget,
    );
    expect(find.text('Ready to sign'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            vaultControlDescendant<FilledButton>(
              VaultSemanticIds.actionScanRequest,
            ),
          )
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);

    pendingInventory.complete(observed);
    await refresh;
    await tester.pump();
  });

  testWidgets('storage inspection keeps its fixed code in support details', (
    tester,
  ) async {
    final native = ProductNative();
    final signer = _controller(native);
    addTearDown(signer.dispose);
    final vault = MemoryVaultService()
      ..onInventory = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'inconsistent',
        'recoveryEligible': false,
        'inspectionCode': 'IOS-A04',
      });
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Code:'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
    await tester.pumpAndSettle();
    expect(find.text('Code: IOS-A04'), findsOneWidget);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Scan request'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
    await tester.pumpAndSettle();
    expect(vault.inspections, 2);
    expect(find.text('Details for support'), findsOneWidget);
    expect(native.calls, isEmpty);
  });

  testWidgets('Home shows bounded scan failure and fixed support code', (
    tester,
  ) async {
    final signer = _controller(ProductNative());
    final unified = RecordingUnifiedScanService();
    final camera = RequestCamera();
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    );
    final app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: vault,
      unifiedScanService: unified,
      unifiedCameraService: camera,
      waitForHiddenFrame: () async {},
    );
    addTearDown(() async {
      app.dispose();
      signer.dispose();
      await unified.dispose();
    });
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );

    await app.openUnifiedScan();
    final session = unified.session;
    app.unified.acceptCameraResult(session.id, session.handle, {
      'ok': false,
      'error': 'camera_unavailable',
    });
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(
      find.text(
        controllerMessageText(UnifiedScanController.invalidCameraResultMessage),
      ),
      findsOneWidget,
    );
    expect(find.text('Details for support'), findsOneWidget);
    expect(find.text('Code: camera_unavailable'), findsNothing);

    await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
    await tester.pumpAndSettle();
    expect(find.text('Code: camera_unavailable'), findsOneWidget);
    expect(find.textContaining(session.id), findsNothing);
    expect(find.textContaining(session.handle), findsNothing);
  });

  group('automatic TEE protection presentation', () {
    setUpAll(loadCaptureFonts);
    for (final viewport in captureViewports) {
      testWidgets('read-only method and enabled setup ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport);
        final boundary = GlobalKey();
        final signer = _controller(
          ProductNative(observation: _teeObservation()),
        );
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: VaultApp(
              connectionStateService: ConnectionFake(),
              passphraseService: PassphraseFake(),
              controller: signer,
              vaultService: MemoryVaultService(),
              recoveryService: RecordingRecoveryService(),
            ),
          ),
        );
        await _reachProtection(tester);
        await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
        await tester.pumpAndSettle();
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.text('Secure chip'), findsOneWidget);
        expect(find.text('Trusted environment'), findsNothing);
        final create = vaultControlDescendant<FilledButton>(
          VaultSemanticIds.setupCreate,
        );
        expect(tester.widget<FilledButton>(create).onPressed, isNotNull);
        expect(create.hitTestable(), findsOneWidget);

        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'automatic-tee-protection',
          viewport: viewport,
          primaryControls: ['Create wallet'],
          evidence: {'selectedProfile': 'android-tee', 'profilePicker': false},
        );
      });
    }
  });

  group('startup storage fault guidance', () {
    setUpAll(loadCaptureFonts);

    test('temporary storage unavailability still permits an in-app retry', () {
      const problem = VaultProblem.observation(
        VaultProblemKind.unavailable,
        inspectionCode: VaultInspectionCode.channelBusy,
      );
      expect(problem.description, contains('Return to this app'));
      expect(problem.description, isNot(contains('Close this app')));
    });

    for (final viewport in captureViewports) {
      testWidgets('restart advice and support code ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport);
        final boundary = GlobalKey();
        final native = ProductNative();
        final signer = _controller(native);
        addTearDown(signer.dispose);
        final vault = MemoryVaultService()
          ..onInventory = () async =>
              throw const NativeFailure('vault_storage');
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: VaultApp(
              connectionStateService: ConnectionFake(),
              passphraseService: PassphraseFake(),
              controller: signer,
              vaultService: vault,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final advice = find.text(
          'Close this app completely, then reopen it to check your wallet.',
        );
        expect(find.text('Storage could not be checked'), findsOneWidget);
        expect(advice, findsOneWidget);
        expect(find.textContaining('APP-I03'), findsNothing);
        expect(find.textContaining('Return to this app'), findsNothing);
        await tester.ensureVisible(advice);
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'startup-storage-restart',
          viewport: viewport,
          primaryControls: const [],
        );
        expect(find.text('Check again'), findsNothing);
        expect(vault.inspections, 1);
        expect(advice, findsOneWidget);
        expect(find.text('Scan request'), findsNothing);
        expect(native.calls, isEmpty);
        await tester.scrollUntilVisible(
          vaultControl(VaultSemanticIds.reviewSupportDetails),
          180,
        );
        await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
        await tester.pumpAndSettle();
        expect(find.text('Code: APP-I03'), findsOneWidget);
        await tester.ensureVisible(find.text('Code: APP-I03'));
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'startup-storage-support',
          viewport: viewport,
          primaryControls: ['Details for support'],
        );
      });
    }
  });

  testWidgets(
    'an iOS metadata authentication requirement has a deliberate action',
    (tester) async {
      final native = ProductNative();
      final signer = _controller(native);
      addTearDown(signer.dispose);
      final vault = MemoryVaultService();
      vault.onInventory = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'unavailable',
        'recoveryEligible': false,
        'inspectionCode': 'IOS-K03',
      });
      vault.onInspect = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': 'ios-keychain-device-passcode',
        'recoveryEligible': true,
      });
      await tester.pumpWidget(
        VaultApp(
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          controller: signer,
          vaultService: vault,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Wallet locked'), findsOneWidget);
      expect(find.text('Wallet setup could not be confirmed'), findsNothing);
      expect(find.textContaining('Code:'), findsNothing);
      expect(vault.authenticatedInspections, 0);
      await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
      await tester.pumpAndSettle();
      expect(vault.authenticatedInspections, 1);
      expect(find.text('Ready to sign'), findsOneWidget);
      expect(native.calls, isEmpty);
    },
  );

  testWidgets('basic Home and Settings stay readable at narrow large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final signer = _controller(ProductNative());
    addTearDown(signer.dispose);
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('Scan request')), findsOneWidget);
    expect(
      find.widgetWithIcon(FilledButton, Icons.qr_code_scanner),
      findsNothing,
    );
    expect(find.text('Ready to sign'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Scan request').hitTestable(),
      160,
    );
    await tester.pumpAndSettle();
    expect(find.text('Scan request').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pumpAndSettle();
    expect(find.text('Security'), findsNothing);
    await tester.scrollUntilVisible(find.text('View recovery words'), 180);
    expect(find.text('View recovery words'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Version'), 180);
    expect(find.text('About'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings recovery rows drop leading icons at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final signer = _controller(ProductNative());
    addTearDown(signer.dispose);
    await tester.pumpWidget(
      VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pumpAndSettle();
    final title = find.text('View recovery words');
    await tester.scrollUntilVisible(
      vaultControl(VaultSemanticIds.phraseEntry),
      160,
    );
    expect(find.text('My recovery words may be exposed'), findsNothing);
    final row = vaultControlAncestor<HazeSettingsRow>(
      VaultSemanticIds.phraseEntry,
    );
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.key_outlined)),
      findsNothing,
    );
    expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
    final titleRect = tester.getRect(title);
    final chevron = tester.getRect(
      find.descendant(of: row, matching: find.byIcon(Icons.chevron_right)),
    );
    expect(chevron.top, greaterThanOrEqualTo(titleRect.top));
    expect(chevron.bottom, lessThanOrEqualTo(titleRect.top + 42.5));
    expect(tester.takeException(), isNull);
  });

  group('Vizor Vault Home', () {
    setUpAll(loadCaptureFonts);

    Future<VaultController> pumpLockedHome(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1,
      Brightness brightness = Brightness.light,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final signer = _controller(ProductNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          controller: signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return signer;
    }

    ScrollPosition homeScroll(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(Scrollable),
          ),
        )
        .position;

    testWidgets('presents the Vizor Vault lockup and one account line', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      expect(find.text('Haze'), findsNothing);
      expect(find.bySemanticsLabel('Vizor Vault'), findsOneWidget);
      expect(find.byType(HazeLockup), findsOneWidget);
      expect(find.byTooltip('Settings'), findsOneWidget);
      final account = tester.getRect(find.text('Account\u00a00'));
      final network = tester.getRect(
        find.text(signerNetworkState.signerNetworkLabel),
      );
      expect(network.left, greaterThan(account.right));
      expect((network.center.dy - account.center.dy).abs(), lessThan(2));
      expect(find.text(' · '), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('stacks the account line at large text', (tester) async {
      await pumpLockedHome(tester, size: const Size(320, 740), textScale: 2);
      final account = tester.getRect(find.text('Account\u00a00'));
      final network = tester.getRect(
        find.text(signerNetworkState.signerNetworkLabel),
      );
      expect(network.top, greaterThanOrEqualTo(account.bottom));
      expect(find.text(' · '), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps Scan request in the first large-text viewport', (
      tester,
    ) async {
      await pumpLockedHome(tester, size: const Size(320, 740), textScale: 2);
      expect(find.byIcon(Icons.qr_code_scanner), findsNothing);
      expect(homeScroll(tester).pixels, 0);
      final viewport = tester.getRect(
        find.descendant(
          of: find.byType(HomeScreen),
          matching: find.byType(Scrollable),
        ),
      );
      final scan = tester.getRect(
        vaultControlDescendant<FilledButton>(
          VaultSemanticIds.actionScanRequest,
        ),
      );
      expect(scan.top, greaterThanOrEqualTo(viewport.top));
      expect(scan.top, greaterThanOrEqualTo(viewport.bottom));
      expect(scan.bottom, lessThanOrEqualTo(740));
      expect(find.text('Scan request').hitTestable(), findsOneWidget);
      expect(find.byType(HazeHorizonBand), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final brightness in Brightness.values) {
      testWidgets(
        'rests the horizon band below content in ${brightness.name}',
        (tester) async {
          await pumpLockedHome(tester, brightness: brightness);
          final band = find.byType(HazeHorizonBand);
          expect(band, findsOneWidget);
          final image = tester.widget<Image>(
            find.descendant(of: band, matching: find.byType(Image)),
          );
          expect(
            (image.image as AssetImage).assetName,
            brightness == Brightness.dark
                ? 'assets/artwork/home-horizon-night.webp'
                : 'assets/artwork/home-horizon-paper.webp',
          );
          final position = homeScroll(tester);
          expect(position.maxScrollExtent, 0);
          final bandRect = tester.getRect(band);
          expect(bandRect.left, 0);
          expect(bandRect.right, 390);
          expect(bandRect.height, greaterThanOrEqualTo(96));
          expect(bandRect.height, lessThanOrEqualTo(844 * 0.22 + 0.01));
          final viewport = tester.getRect(
            find.descendant(
              of: find.byType(HomeScreen),
              matching: find.byType(Scrollable),
            ),
          );
          expect(bandRect.bottom, closeTo(viewport.bottom, 0.01));
          final lastRow = tester.getRect(
            find
                .ancestor(
                  of: find.text('Connect a wallet app'),
                  matching: find.byType(HazeSurface),
                )
                .first,
          );
          expect(bandRect.top, greaterThanOrEqualTo(lastRow.bottom));
          expect(
            find.byKey(const ValueKey('scroll-bottom-fade')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('omits the horizon band at larger text', (tester) async {
      await pumpLockedHome(tester, textScale: 1.3);
      expect(find.byType(HazeHorizonBand), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps merged Settings facts and removal reachable', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await tester.pumpAndSettle();
      expect(find.text('Account'), findsOneWidget);
      expect(find.byKey(const ValueKey('testnet-switch')), findsOneWidget);
      final accountGroup = find
          .ancestor(
            of: find.byKey(const ValueKey('testnet-switch')),
            matching: find.byType(HazeSurface),
          )
          .first;
      expect(
        find.descendant(of: accountGroup, matching: find.text('Name')),
        findsOneWidget,
      );
      final aboutGroup = find
          .ancestor(
            of: find.text('Version'),
            matching: find.byType(HazeSurface),
          )
          .first;
      expect(
        find.descendant(
          of: aboutGroup,
          matching: find.byKey(const ValueKey('testnet-switch')),
        ),
        findsNothing,
      );
      expect(find.text('Security'), findsNothing);
      expect(find.text('Experimental'), findsOneWidget);
      final experimental = tester.widget<HazeSettingsToggleTile>(
        find.byKey(const ValueKey('one-time-address-verification-switch')),
      );
      expect(experimental.value, isFalse);
      expect(experimental.subtitle, isNull);
      expect(
        tester
            .widget<HazeSettingsToggleTile>(
              find.byKey(const ValueKey('testnet-switch')),
            )
            .value,
        isTrue,
      );
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.retirementEntry),
        160,
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .getSize(
              vaultControlAncestor<HazeSettingsRow>(
                VaultSemanticIds.retirementEntry,
              ),
            )
            .height,
        greaterThanOrEqualTo(48),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'experimental toggle is disabled while native read is pending',
      (tester) async {
        await pumpLockedHome(tester);
        const channel = MethodChannel('com.chainapsis.seal/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final read = Completer<Object?>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          return switch (call.method) {
            'oneTimeAddressVerificationRead' => read.future,
            'qrAutoCloseRead' => {
              'version': 1,
              'enabled': true,
              'revision': 1,
              'retryRequired': false,
            },
            'appVersion' => {
              'version': 1,
              'name': 'host test',
              'build': 'd9',
              'supportedNetworkUpgrade': 'public upgrade',
            },
            _ => null,
          };
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pump();
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('one-time-address-verification-switch')),
          160,
        );
        final toggle = tester.widget<HazeSettingsToggleTile>(
          find.byKey(const ValueKey('one-time-address-verification-switch')),
        );
        expect(toggle.value, isFalse);
        expect(toggle.onChanged, isNull);

        read.complete({'version': 1, 'enabled': false});
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
  group('connection-state advisory', () {
    setUpAll(loadCaptureFonts);

    Future<MemoryVaultService> mount(
      WidgetTester tester,
      ConnectionFake service, {
      bool locked = true,
      double scale = 1,
      Size size = const Size(390, 844),
      Brightness brightness = Brightness.light,
      GlobalKey? boundaryKey,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final signer = _controller(ProductNative());
      addTearDown(signer.dispose);
      final vault = MemoryVaultService(
        state: locked ? VaultState.locked : VaultState.empty,
        profile: locked ? RecoveryProfile.androidStrongBox.wireId : null,
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: VaultApp(
            controller: signer,
            connectionStateService: service,
            vaultService: vault,
            passphraseService: PassphraseFake(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return vault;
    }

    for (final observation in [
      quietConnections,
      const ConnectionObservation.unknown(ConnectionSupport.observed),
      ConnectionObservation.fromNative({
        'version': 1,
        'support': 'observed',
        'airplaneMode': 'off',
        'wifi': 'on',
        'bluetooth': 'on',
        'usbDebugging': 'on',
      }),
      const ConnectionObservation.unknown(ConnectionSupport.staticOnly),
    ]) {
      testWidgets(
        'Home stays usable for ${observation.support.name}/${observation.warning}',
        (tester) async {
          final service = ConnectionFake()
            ..support = observation.support
            ..result = observation;
          await mount(tester, service);
          final expected = observation.warning;
          if (expected == null) {
            expect(find.text('Open connection settings'), findsNothing);
            expect(
              find.text('Some connection settings could not be checked.'),
              findsNothing,
            );
          } else {
            expect(find.text(expected), findsOneWidget);
            final notice = find.widgetWithText(HazeNotice, expected);
            expect(
              tester.widget<HazeNotice>(notice).tone,
              HazeNoticeTone.caution,
            );
            expect(
              find.descendant(
                of: notice,
                matching: find.byIcon(Icons.warning_amber_outlined),
              ),
              findsOneWidget,
            );
            expect(find.text('Open connection settings'), findsOneWidget);
            expect(
              vaultControlAncestor<HazeSettingsRow>(
                VaultSemanticIds.connectionSettingsOpen,
              ),
              findsOneWidget,
            );
            await tester.tap(
              vaultControl(VaultSemanticIds.connectionSettingsOpen),
            );
            await tester.pump();
            expect(service.opens, 1);
          }
          final scan = tester.widget<FilledButton>(
            vaultControlDescendant<FilledButton>(
              VaultSemanticIds.actionScanRequest,
            ),
          );
          expect(scan.onPressed, isNotNull);
          expect(
            service.reads,
            observation.support == ConnectionSupport.observed ? 1 : 0,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'Android preparation shows individual rows; setup is never gated',
      (tester) async {
        final service = ConnectionFake()
          ..result = ConnectionObservation.fromNative({
            'version': 1,
            'support': 'observed',
            'airplaneMode': 'off',
            'wifi': 'on',
            'bluetooth': 'unknown',
            'usbDebugging': 'unknown',
          });
        await mount(tester, service, locked: false, scale: 2);
        await tester.ensureVisible(vaultControl(VaultSemanticIds.setupCreate));
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
        await tester.pumpAndSettle();
        for (final (name, value) in [
          ('Airplane Mode', 'Off'),
          ('Wi-Fi', 'On'),
          ('Bluetooth', 'Check manually'),
          ('USB debugging', 'Check manually'),
        ]) {
          await tester.scrollUntilVisible(find.text(name), 160);
          final row = find.widgetWithText(HazeFactRow, name);
          expect(
            find.descendant(of: row, matching: find.text(value)),
            findsOneWidget,
          );
        }
        expect(
          find.text(
            'Cellular, NFC, and USB connections are not fully checked. Confirm them in system settings.',
          ),
          findsOneWidget,
        );
        final settings = vaultControlAncestor<HazeSettingsRow>(
          VaultSemanticIds.connectionSettingsOpen,
        );
        await tester.ensureVisible(settings);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: settings,
            matching: find.byIcon(Icons.chevron_right),
          ),
          findsOneWidget,
        );
        await tester.tap(settings);
        await tester.pumpAndSettle();
        expect(service.opens, 1);
        expect(find.byType(PreparationScreen), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                vaultControlDescendant<FilledButton>(
                  VaultSemanticIds.setupCheckProtection,
                ),
              )
              .onPressed,
          isNotNull,
        );
        await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
        await tester.pumpAndSettle();
        expect(find.text('Device protection'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    for (final brightness in Brightness.values) {
      for (final observation in [
        quietConnections,
        const ConnectionObservation.unknown(ConnectionSupport.observed),
        ConnectionObservation.fromNative({
          'version': 1,
          'support': 'observed',
          'airplaneMode': 'off',
          'wifi': 'on',
          'bluetooth': 'on',
          'usbDebugging': 'on',
        }),
      ]) {
        testWidgets(
          'preparation marks only risky values ${brightness.name}/${observation.warning}',
          (tester) async {
            await mount(
              tester,
              ConnectionFake()..result = observation,
              locked: false,
              brightness: brightness,
            );
            await tester.ensureVisible(
              vaultControl(VaultSemanticIds.setupCreate),
            );
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
            await tester.pumpAndSettle();
            for (final (name, risky) in [
              (
                'Airplane Mode',
                observation.airplaneMode == ConnectionSetting.off,
              ),
              ('Wi-Fi', observation.wifi == ConnectionSetting.on),
              ('Bluetooth', observation.bluetooth == ConnectionSetting.on),
              (
                'USB debugging',
                observation.usbDebugging == UsbDebuggingSetting.on,
              ),
            ]) {
              await tester.scrollUntilVisible(find.text(name), 140);
              final row = find.widgetWithText(HazeFactRow, name);
              final icon = find.descendant(
                of: row,
                matching: find.byIcon(Icons.warning_amber_outlined),
              );
              expect(icon, risky ? findsOneWidget : findsNothing);
              final value = tester
                  .widgetList<Text>(
                    find.descendant(of: row, matching: find.byType(Text)),
                  )
                  .last;
              final context = tester.element(row);
              if (risky) {
                expect(tester.widget<Icon>(icon).color, context.warningMark);
                expect(value.style?.color, context.warningMark);
              } else {
                expect(value.style?.color, isNot(context.warningMark));
                expect(
                  value.style?.fontWeight,
                  Theme.of(context).textTheme.bodyMedium?.fontWeight,
                );
              }
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets('iOS preparation is static and adds no Settings action', (
      tester,
    ) async {
      final service = ConnectionFake()..support = ConnectionSupport.staticOnly;
      await mount(tester, service, locked: false);
      await tester.ensureVisible(vaultControl(VaultSemanticIds.setupCreate));
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Check Airplane Mode, Wi-Fi, Bluetooth, cellular, and NFC in Settings before signing.',
        ),
        findsOneWidget,
      );
      expect(find.byType(HazeFactRow), findsNothing);
      expect(find.text('Open connection settings'), findsNothing);
      expect(service.reads, 0);
      expect(
        tester
            .widget<FilledButton>(
              vaultControlDescendant<FilledButton>(
                VaultSemanticIds.setupCheckProtection,
              ),
            )
            .onPressed,
        isNotNull,
      );
    });

    testWidgets(
      'late settings result updates Home without D22 inventory or owner replacement',
      (tester) async {
        final pending = Completer<ConnectionObservation>();
        final service = ConnectionFake()..onRead = () => pending.future;
        final vault = await mount(tester, service);
        final inspections = vault.inspections;
        final app = tester
            .widget<HomeScreen>(find.byType(HomeScreen))
            .controller;
        final requests = app.requests;
        expect(
          find.text('Some connection settings could not be checked.'),
          findsOneWidget,
        );
        pending.complete(quietConnections);
        await tester.pumpAndSettle();
        expect(find.text('Open connection settings'), findsNothing);
        expect(vault.inspections, inspections);
        expect(vault.authenticatedInspections, 0);
        expect(app.requests, same(requests));
        expect(service.reads, 1);
        expect(app.stage, AppStage.shell);
      },
    );

    testWidgets(
      'Protection details keep ADB manual and remove duplicate claims',
      (tester) async {
        await mount(tester, ConnectionFake());
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.settingsProtection),
        );
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.settingsProtection));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('USB debugging'),
          160,
          scrollable: find.byType(Scrollable).last,
        );
        expect(
          find.descendant(
            of: find.widgetWithText(HazeFactRow, 'USB debugging'),
            matching: find.text('Check manually'),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('This app cannot verify either condition'),
          findsNothing,
        );
        expect(
          find.textContaining('this app cannot verify their state'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
    for (final viewport in captureViewports) {
      for (final scenario in [
        'connection-home',
        'connection-prepare-android',
        'connection-prepare-android-neutral',
        'connection-prepare-ios',
      ]) {
        testWidgets('$scenario fits ${viewport.name}', (tester) async {
          final service = ConnectionFake()
            ..result = ConnectionObservation.fromNative({
              'version': 1,
              'support': 'observed',
              'airplaneMode': 'off',
              'wifi': 'on',
              'bluetooth': 'on',
              'usbDebugging': 'on',
            });
          if (scenario.endsWith('ios')) {
            service.support = ConnectionSupport.staticOnly;
          } else if (scenario.endsWith('neutral')) {
            service.result = quietConnections;
          }
          final boundary = GlobalKey();
          final home = scenario == 'connection-home';
          await mount(
            tester,
            service,
            locked: home,
            size: viewport.size,
            scale: viewport.textScale,
            brightness: viewport.brightness,
            boundaryKey: boundary,
          );
          if (!home) {
            await tester.scrollUntilVisible(
              find.text('Create wallet').hitTestable(),
              160,
            );
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
            await tester.pumpAndSettle();
          }
          final action = home ? 'Scan request' : 'Check device protection';
          expect(find.text(action).hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
          if (const bool.fromEnvironment('VAULT_CONNECTION_CAPTURES')) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: scenario,
              viewport: viewport,
              primaryControls: [action],
            );
            if (!home && !scenario.endsWith('ios')) {
              await tester.scrollUntilVisible(
                find.text('Open connection settings').hitTestable(),
                180,
              );
              await tester.ensureVisible(find.text('USB debugging'));
              await tester.pumpAndSettle();
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: '$scenario-settings',
                viewport: viewport,
                primaryControls: ['Open connection settings', action],
              );
            }
          }
        });
      }
    }
  });
}
