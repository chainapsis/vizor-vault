import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/vault_motion.dart';
import 'package:vault/ui/unified_scan_screen.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/model_copy.dart';

import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/unified_scan_service.dart' show UnifiedScanPurpose;
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/unified_scan_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/unified_scan_fakes.dart';
import 'support/vault_icon_finders.dart';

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
                'reason': 'The disposable key matched the requested prototype profile.',
              },
            ],
          };

  final Map<String, dynamic> observation;
  var probeCalls = 0;
  Future<Map<String, dynamic>> Function()? onProbe;

  @override
  Future<Map<String, dynamic>> probe() async {
    probeCalls++;
    if (onProbe != null) return onProbe!();
    return observation;
  }
}

VaultController _controller(ProductNative native) => VaultController(native);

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
  for (final task in [
    'Install current OS updates',
    'Keep this phone offline',
    'Prepare a private space',
  ]) {
    await tester.scrollUntilVisible(find.text(task), 200);
    await tester.ensureVisible(find.text(task));
    await tester.pumpAndSettle();
    expect(find.text(task).hitTestable(), findsOneWidget);
  }
  await tester.scrollUntilVisible(
    vaultControl(VaultSemanticIds.setupCheckProtection),
    200,
  );
  await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
  await tester.pumpAndSettle();
  expect(find.text('Device protection'), findsOneWidget);
}

void main() {
  _homeEntryRouteTests();
  testWidgets('wallet loading presentation waits 300ms', (tester) async {
    final signer = _controller(ProductNative());
    final vault = MemoryVaultService();
    final app = AppController(signer, vaultService: vault);
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: StorageScreen(controller: app),
      ),
    );
    expect(find.text('Opening your wallet…'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 299));
    expect(find.text('Opening your wallet…'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('Opening your wallet…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(vault.authenticatedInspections, 0);
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
  });

  testWidgets('wallet loading fast return never publishes stale copy', (
    tester,
  ) async {
    final signer = _controller(ProductNative());
    final app = AppController(signer, vaultService: MemoryVaultService());
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: StorageScreen(controller: app),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Opening your wallet…'), findsNothing);
    await tester.pumpWidget(const MaterialApp(home: Text('Home')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Opening your wallet…'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'wallet loading reduced motion keeps the same delay and static indicator',
    (tester) async {
      final signer = _controller(ProductNative());
      final app = AppController(signer, vaultService: MemoryVaultService());
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: StorageScreen(controller: app),
        ),
      );
      expect(find.text('Opening your wallet…'), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Opening your wallet…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
      vaultControl(VaultSemanticIds.setupCreate).hitTestable(),
      240,
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
    await tester.pumpAndSettle();

    for (final number in ['1', '2']) {
      final label = find.text(number);
      expect(tester.widget<Text>(label).style!.fontSize, 11);
      expect(tester.widget<Text>(label).style!.fontWeight, FontWeight.w600);
      final badge = find
          .ancestor(of: label, matching: find.byType(Container))
          .first;
      expect(tester.getSize(badge), const Size(36, 36));
    }
    expect(
      find.textContaining('Set a screen lock and keep this phone offline'),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    for (final task in [
      'Install current OS updates',
      'Keep this phone offline',
    ]) {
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

    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
    expect(
      find.widgetWithIcon(FilledButton, Icons.security_outlined),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      vaultControl(VaultSemanticIds.setupCreate).hitTestable(),
      180,
    );
    await tester.pumpAndSettle();
    expect(
      vaultControl(VaultSemanticIds.setupCreate).hitTestable(),
      findsOneWidget,
    );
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

      expect(native.probeCalls, 1);
      expect(find.text('This phone can protect your wallet'), findsOneWidget);
      expect(find.text('Secure chip'), findsNothing);
      expect(
        find.widgetWithIcon(FilledButton, Icons.security_outlined),
        findsNothing,
      );
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.setupCreate),
        200,
      );
      expect(vaultControl(VaultSemanticIds.setupCreate), findsOneWidget);
      expect(find.text('Create wallet').hitTestable(), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.setupProtectionDetails));
      await tester.pumpAndSettle();
      expect(find.text('Check protection again'), findsOneWidget);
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

    expect(find.text('This phone can’t protect a wallet yet'), findsOneWidget);
    expect(controller.capability!.recoveryProfiles, isEmpty);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('New Vault'), findsNothing);
    expect(find.text('Check protection again'), findsOneWidget);
    await tester.tap(vaultControl(VaultSemanticIds.setupProtectionDetails));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'first protection assessment keeps one disabled action while pending',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pending = Completer<Map<String, dynamic>>();
      final native = ProductNative()..onProbe = () => pending.future;
      final controller = _controller(native);
      addTearDown(() async {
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
      expect(native.probeCalls, 1);
      expect(controller.busy, isTrue);

      expect(find.text('Device protection not checked'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('protection-heading-mark')),
        findsNothing,
      );
      expect(findVaultIcon(VaultGlyph.phoneLock), findsOneWidget);
      expect(find.text('Other options'), findsNothing);
      expect(find.text('Check protection again'), findsNothing);
      expect(tester.takeException(), isNull);
      pending.complete(native.observation);
      await tester.pumpAndSettle();
      expect(find.text('This phone can protect your wallet'), findsOneWidget);
      expect(native.probeCalls, 1);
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
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.text('This phone can protect your wallet'), findsOneWidget);
        expect(find.text('Secure chip'), findsNothing);
        expect(
          find.text(tee ? 'Android trusted environment' : 'Android StrongBox'),
          findsNothing,
        );
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.setupProtectionDetails),
        );
        await tester.pumpAndSettle();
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

  testWidgets('setup screens preserve their back path', (tester) async {
    final controller = _controller(ProductNative());
    addTearDown(() async {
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
    expect(vaultControl(VaultSemanticIds.setupCreate), findsOneWidget);

    await _reachProtection(tester);
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await tester.pumpAndSettle();
    expect(find.text('Prepare this phone'), findsOneWidget);
    expect(find.text('Prepare this phone'), findsOneWidget);
  });

  for (final completed in [true, false]) {
    testWidgets(
      'native setup keeps prior pages covered until its ${completed ? 'completed' : 'cancelled'} return settles',
      (tester) async {
        final signer = _controller(ProductNative());
        addTearDown(signer.dispose);
        final nativeResult = Completer<RecoveryOutcome>();
        final entry = Completer<VaultEntryResult>();
        var entryRequested = false;
        final vault = MemoryVaultService();
        final recovery = RecordingRecoveryService()
          ..onLaunch = () => nativeResult.future;
        await tester.pumpWidget(
          VaultApp(
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(),
            controller: signer,
            vaultService: vault,
            recoveryService: recovery,
          ),
        );
        await _reachProtection(tester);
        vault.onEntry = () {
          entryRequested = true;
          return entry.future;
        };
        await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
        await tester.pumpAndSettle();
        expect(recovery.calls, hasLength(1));
        expect(find.byType(ProtectionScreen), findsNothing);
        expect(find.text('Create wallet'), findsNothing);
        expect(find.text('New Vault'), findsNothing);
        expect(find.text('Opening your wallet…'), findsNothing);

        if (completed) {
          vault.state = VaultState.locked;
          vault.profile = RecoveryProfile.androidStrongBox.wireId;
        }
        nativeResult.complete(
          completed ? RecoveryOutcome.completed : RecoveryOutcome.cancelled,
        );
        await tester.pump();
        if (completed) {
          expect(entryRequested, isTrue);
          await tester.pump(const Duration(milliseconds: 220));
          expect(find.byType(ProtectionScreen), findsNothing);
          expect(find.text('Create wallet'), findsNothing);
          expect(find.text('New Vault'), findsNothing);
          expect(find.byType(HomeScreen), findsNothing);
          entry.complete(VaultEntryOpened(await vault.inventory()));
        }
        await tester.pumpAndSettle();
        expect(
          find.byType(HomeScreen),
          completed ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(ProtectionScreen),
          completed ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final code in ['vault_busy', 'vault_inactive']) {
    for (final atEntry in [false, true]) {
      testWidgets(
        'completed setup with $code at ${atEntry ? 'entry' : 'inventory'} shows a retryable problem instead of an endless cover',
        (tester) async {
          final signer = _controller(ProductNative());
          addTearDown(signer.dispose);
          final result = Completer<RecoveryOutcome>();
          final vault = MemoryVaultService();
          final recovery = RecordingRecoveryService()
            ..onLaunch = () => result.future;
          await tester.pumpWidget(
            VaultApp(
              connectionStateService: ConnectionFake(),
              passphraseService: PassphraseFake(),
              controller: signer,
              vaultService: vault,
              recoveryService: recovery,
            ),
          );
          await _reachProtection(tester);
          await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
          await tester.pumpAndSettle();
          vault.state = VaultState.locked;
          vault.profile = RecoveryProfile.androidStrongBox.wireId;
          if (atEntry) {
            vault.onEntry = () => Future.error(NativeFailure(code));
          } else {
            vault.onInventory = () => Future.error(NativeFailure(code));
          }
          result.complete(RecoveryOutcome.completed);
          await tester.pumpAndSettle();
          expect(find.byType(StorageScreen), findsOneWidget);
          expect(
            vaultControl(VaultSemanticIds.settingsRecheck),
            findsOneWidget,
          );
          expect(find.byType(HomeScreen), findsNothing);
          expect(find.byType(ProtectionScreen), findsNothing);
          final reads = vault.inspections;
          final entries = vault.authenticatedInspections;
          await tester.pump(const Duration(seconds: 1));
          expect(vault.inspections, reads);
          expect(vault.authenticatedInspections, entries);
          vault.onInventory = null;
          vault.onEntry = null;
          await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
          await tester.pumpAndSettle();
          expect(find.byType(HomeScreen), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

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
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(
          tester
              .widget<ProductShell>(find.byType(ProductShell))
              .controller
              .recoveryMessage,
          AppMessage.setupCompleted,
        );
        expect(
          find.byKey(const ValueKey('home-introduction-cutout')),
          findsOneWidget,
        );
        final intro = find.byKey(const ValueKey('home-introduction-dismiss'));
        expect(intro, findsOneWidget);
        await tester.tapAt(
          tester
              .getRect(vaultControl(VaultSemanticIds.actionScanRequest))
              .center,
        );
        await tester.pumpAndSettle();
        expect(intro, findsNothing);
        expect(find.text('Scan Request'), findsOneWidget);
        expect(find.text('Zcash testnet'), findsOneWidget);
        expect(find.textContaining('Zcash testnet ·'), findsNothing);
        expect(find.text('Create wallet'), findsNothing);
        expect(find.text('New Vault'), findsNothing);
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
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(
      tester.widget<HomeDialButton>(find.byType(HomeDialButton)).onTap,
      isNotNull,
    );
    expect(
      find.text(
        'Show a signing request or receiving address from your wallet app.',
      ),
      findsNothing,
    );
    expect(find.text(signerNetworkState.signerNetworkLabel), findsOneWidget);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('New Vault'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pumpAndSettle();
    expect(find.text('Security'), findsNothing);
    expect(find.text('Account'), findsOneWidget);
    expect(find.text('Name'), findsOneWidget);
    expect(find.text('Recovery backup'), findsNothing);
    expect(find.text('Connection'), findsNothing);
    expect(find.text('Privacy'), findsNothing);
    expect(vaultControl(VaultSemanticIds.settingsProtection), findsNothing);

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
    expect(find.text('New Vault'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('New Vault'), findsNothing);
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
    expect(find.text('New Vault'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('New Vault'), findsNothing);
  });

  testWidgets(
    'busy Home keeps its actions unavailable during a quiet refresh',
    (tester) async {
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

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(
        tester.widget<HomeDialButton>(find.byType(HomeDialButton)).onTap,
        isNull,
      );
      for (final tile in tester.widgetList<HomeActionTile>(
        find.byType(HomeActionTile),
      )) {
        expect(tile.onTap, isNull);
      }
      expect(tester.takeException(), isNull);

      pendingInventory.complete(observed);
      await refresh;
      await tester.pump();
    },
  );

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
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewSupportDetails),
    );
    await tester.pumpAndSettle();
    expect(
      vaultControl(VaultSemanticIds.reviewSupportDetails).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
    await tester.pumpAndSettle();
    expect(find.text('Code: IOS-A04'), findsOneWidget);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('New Vault'), findsNothing);
    expect(find.text('Scan Request'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
    await tester.pumpAndSettle();
    expect(vault.inspections, 1);
    expect(vault.authenticatedInspections, 1);
    expect(find.text('Details for support'), findsOneWidget);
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
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.text('Secure chip'), findsNothing);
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
        expect(find.text('Scan Request'), findsNothing);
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
    'an iOS keychain failure offers explicit storage recheck without an OS unlock action',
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
      expect(find.text('Storage could not be checked'), findsOneWidget);
      expect(find.text('Enter this wallet’s passcode'), findsNothing);
      expect(find.text('Unlock wallet'), findsNothing);
      expect(find.text('Wallet setup could not be confirmed'), findsNothing);
      expect(find.textContaining('Code:'), findsNothing);
      expect(vault.authenticatedInspections, 0);
      await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
      await tester.pumpAndSettle();
      expect(vault.authenticatedInspections, 1);
      expect(find.byType(HomeScreen), findsOneWidget);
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
    expect(
      vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('Scan request')), findsOneWidget);
    expect(find.byType(HomeDialButton), findsOneWidget);
    expect(find.byType(HomeScreen), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Scan Request').hitTestable(),
      160,
    );
    await tester.pumpAndSettle();
    expect(find.text('Scan Request').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    // This test deliberately scrolled down to the large caption. Return to
    // the page's header before opening Settings; initial visibility is pinned above.
    await tester.drag(
      find.byKey(const ValueKey('home-page-scroll')),
      const Offset(0, 5000),
    );
    await tester.pumpAndSettle();
    expect(
      vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
      findsOneWidget,
    );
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
    final row = vaultControlAncestor<VaultListRow>(
      VaultSemanticIds.phraseEntry,
    );
    expect(
      find.descendant(of: row, matching: findVaultIcon(VaultGlyph.key)),
      findsNothing,
    );
    expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
    final titleRect = tester.getRect(title);
    final chevron = tester.getRect(
      find.descendant(
        of: row,
        matching: find.byKey(const ValueKey('vault-chevron')),
      ),
    );
    expect(chevron.top, greaterThanOrEqualTo(titleRect.top));
    expect(chevron.bottom, lessThanOrEqualTo(titleRect.bottom));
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
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final signer = _controller(ProductNative());
      addTearDown(signer.dispose);
      final app = VaultApp(
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      );
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();
      expect(
        vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
        findsOneWidget,
        reason: 'Initial Home exposes Settings without scrolling.',
      );
      expect(find.text('Scan Request'), findsOneWidget);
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

    testWidgets('iOS edge back returns Settings to Home after threshold', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await pumpLockedHome(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pumpAndSettle();
        expect(app.section, AppSection.settings);

        await tester.dragFrom(const Offset(10, 300), const Offset(150, 0));
        await tester.pumpAndSettle();
        expect(app.section, AppSection.home);
        expect(find.byType(HomeScreen), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('iOS edge back leaves X-only account QR open', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await pumpLockedHome(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        await tester.tap(vaultControl(VaultSemanticIds.homeConnectWallet));
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.accountReveal);

        await tester.dragFrom(const Offset(10, 300), const Offset(180, 0));
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.accountReveal);
        expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    for (final brightness in Brightness.values) {
      for (final compact in [false, true]) {
        for (final origin in VaultSetupOrigin.values) {
          testWidgets(
            'draft Home replaces the introductory card and ring: ${brightness.name} $compact ${origin.name}',
            (tester) async {
              tester.platformDispatcher.accessibilityFeaturesTestValue =
                  const FakeAccessibilityFeatures(disableAnimations: true);
              addTearDown(
                tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
              );
              final size = compact
                  ? const Size(320, 693)
                  : const Size(390, 844);
              await pumpLockedHome(
                tester,
                size: size,
                textScale: compact ? 2 : 1,
                brightness: brightness,
              );
              final app = tester
                  .widget<ProductShell>(find.byType(ProductShell))
                  .controller;
              final tile = find.byWidgetPredicate(
                (w) =>
                    w is HomeActionTile &&
                    w.identifier == VaultSemanticIds.homeConnectWallet,
              );
              app
                ..connectionIntroductionPending = true
                ..setupMetadata = VaultSetupMetadata(
                  origin: origin,
                  month: '2026-10',
                );
              app.notifyListeners();
              await tester.pump();
              expect(tester.widget<HomeActionTile>(tile).onTap, isNotNull);
              expect(
                find.byKey(const ValueKey('home-guidance-introduction')),
                findsNothing,
              );
              await tester.ensureVisible(tile);
              await tester.pumpAndSettle();
              final material = tester.widget<Material>(
                find.descendant(of: tile, matching: find.byType(Material)),
              );
              expect(
                (material.shape! as RoundedRectangleBorder).side,
                BorderSide.none,
              );
              expect(tester.getRect(tile).top, greaterThanOrEqualTo(47));
              expect(
                tester.getRect(tile).bottom,
                lessThanOrEqualTo(size.height),
              );
              expect(tester.takeException(), isNull);
            },
          );
        }
      }
    }

    testWidgets(
      'draft introduction is removed but the dismissible setup status remains',
      (tester) async {
        await pumpLockedHome(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        app
          ..connectionIntroductionPending = true
          ..recoveryMessage = AppMessage.setupCompleted
          ..notifyListeners();
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('home-guidance-introduction')),
          findsNothing,
        );
        expect(
          find.text('Vault setup completed. Keep your recovery backup safe.'),
          findsOneWidget,
        );

        app
          ..connectionIntroductionPending = false
          ..notifyListeners();
        await tester.pumpAndSettle();
        expect(
          find.text('Vault setup completed. Keep your recovery backup safe.'),
          findsOneWidget,
        );

        app.dismissRecoveryMessage();
        await tester.pumpAndSettle();
        expect(
          find.text('Vault setup completed. Keep your recovery backup safe.'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'additional-wallet Welcome hides Home guidance until Back returns Home',
      (tester) async {
        await pumpLockedHome(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        final guidance = AppCopy.message(AppMessage.phraseInterrupted);
        app
          ..recoveryMessage = AppMessage.phraseInterrupted
          ..notifyListeners();
        await tester.pumpAndSettle();
        expect(find.text(guidance), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          vaultControl(VaultSemanticIds.settingsAddWallet),
          240,
          scrollable: find.descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.settingsAddWallet),
        );
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.settingsAddWallet));
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.welcome);
        expect(app.recoveryMessage, AppMessage.phraseInterrupted);
        expect(find.text(guidance), findsNothing);

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.shell);
        expect(app.section, AppSection.settings);
        expect(app.recoveryMessage, AppMessage.phraseInterrupted);
        expect(find.text(guidance), findsNothing);

        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await tester.pumpAndSettle();
        expect(app.section, AppSection.home);
        expect(find.text(guidance), findsOneWidget);
      },
    );

    testWidgets('initial Welcome keeps its setup interruption notice', (
      tester,
    ) async {
      final signer = _controller(ProductNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          controller: signer,
          vaultService: MemoryVaultService(),
        ),
      );
      await tester.pumpAndSettle();
      final app = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller;
      app
        ..recoveryMessage = AppMessage.recoveryInterrupted
        ..notifyListeners();
      await tester.pumpAndSettle();

      expect(app.stage, AppStage.welcome);
      expect(app.hasWalletAdditionRoute, isFalse);
      expect(
        find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
        findsOneWidget,
      );
    });

    testWidgets(
      'hidden-response safety reminder remains without an introductory card',
      (tester) async {
        await pumpLockedHome(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        app
          ..connectionIntroductionPending = true
          ..recoveryMessage = AppMessage.responseHiddenCheckWallet
          ..notifyListeners();
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('home-guidance-introduction')),
          findsNothing,
        );
        expect(
          find.text(
            'The response QR was closed. Check your wallet app before signing this request again.',
          ),
          findsOneWidget,
        );

        app
          ..connectionIntroductionPending = false
          ..notifyListeners();
        await tester.pumpAndSettle();
        expect(
          find.text(
            'The response QR was closed. Check your wallet app before signing this request again.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('presents the actual account above its signing hero', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      expect(find.byType(VaultLockup), findsNothing);
      expect(find.byTooltip('Settings'), findsOneWidget);
      final account = find
          .textContaining('Account')
          .evaluate()
          .where((e) => e.widget is Text)
          .first;
      final network = find.text(signerNetworkState.signerNetworkLabel);
      expect(
        tester.getRect(find.byWidget(account.widget)).bottom,
        lessThan(tester.getRect(network).top),
      );
      final app = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller;
      var reveals = 0;
      var previousStage = app.stage;
      void observeRoute() {
        if (app.stage == AppStage.accountReveal && previousStage != app.stage) {
          reveals++;
        }
        previousStage = app.stage;
      }

      app.addListener(observeRoute);
      addTearDown(() => app.removeListener(observeRoute));
      final semantics = tester.ensureSemantics();
      try {
        for (final target in ['icon', 'row', 'padding']) {
          final card = vaultControl(VaultSemanticIds.homeConnectWallet);
          final icon = find.descendant(
            of: card,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Image &&
                  widget.image is AssetImage &&
                  (widget.image as AssetImage).assetName.endsWith(
                    'icon-link.webp',
                  ),
            ),
          );
          final label = find.descendant(
            of: card,
            matching: find.text('Connect wallet'),
          );
          expect(
            find.descendant(
              of: card,
              matching: find.byWidgetPredicate(
                (widget) => widget is InkWell && widget.onTap != null,
              ),
            ),
            findsOneWidget,
          );
          expect(
            tester
                .getSemantics(card)
                .getSemanticsData()
                .hasAction(SemanticsAction.tap),
            isTrue,
          );
          final iconBounds = tester.getRect(icon);
          final labelBounds = tester.getRect(label);
          expect(iconBounds.width, closeTo(18.1748, .001));
          expect(
            tester.getSize(
              find
                  .ancestor(
                    of: icon,
                    matching: find.byWidgetPredicate(
                      (w) => w is SizedBox && w.width == 24 && w.height == 24,
                    ),
                  )
                  .first,
            ),
            const Size.square(24),
          );
          expect(labelBounds.top, greaterThanOrEqualTo(iconBounds.bottom));
          final point = switch (target) {
            'icon' => iconBounds.center,
            'row' => labelBounds.center,
            _ => tester.getRect(card).centerLeft + const Offset(4, 0),
          };
          final before = reveals;
          await tester.tapAt(point);
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.accountReveal);
          expect(reveals, before + 1);
          final closing = app.closeAccountReveal();
          await tester.pumpAndSettle();
          await closing;
          expect(app.stage, AppStage.shell);
        }
      } finally {
        semantics.dispose();
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Home receive and request actions share unified scan admission',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await pumpLockedHome(tester);
          final app = tester
              .widget<ProductShell>(find.byType(ProductShell))
              .controller;
          final receive = tester.widget<HomeActionTile>(
            find.byWidgetPredicate(
              (w) =>
                  w is HomeActionTile &&
                  w.identifier == 'vault.home.check_receive_address',
            ),
          );
          final scan = tester.widget<HomeDialButton>(
            find.byType(HomeDialButton),
          );
          expect(receive.onTap, isNotNull);
          receive.onTap!();
          await tester.pump();
          expect(app.stage, AppStage.unifiedScan);
          expect(app.unified.purpose, UnifiedScanPurpose.address);
          await app.closeUnifiedScan();
          await tester.pumpAndSettle();

          expect(scan.onTap, isNotNull);
          scan.onTap!();
          await tester.pump();
          expect(app.stage, AppStage.unifiedScan);
          expect(app.unified.purpose, UnifiedScanPurpose.any);
          expect(find.byType(HomeScreen), findsAtLeastNWidgets(1));
          expect(
            vaultSemanticsControl(VaultSemanticIds.screenHome),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets('keeps the account header above the hero at large text', (
      tester,
    ) async {
      await pumpLockedHome(tester, size: const Size(320, 740), textScale: 2);
      expect(find.byTooltip('Settings').hitTestable(), findsOneWidget);
      expect(find.text(signerNetworkState.signerNetworkLabel), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'keeps the receive check reachable by scrolling at large text',
      (tester) async {
        await pumpLockedHome(tester, size: const Size(320, 693), textScale: 2);
        expect(homeScroll(tester).pixels, 0);
        expect(
          tester.getSize(find.byKey(const ValueKey('home-vault-card'))).height,
          greaterThan(400),
        );
        final connect = tester.getRect(
          vaultControl(VaultSemanticIds.homeConnectWallet),
        );
        final receive = tester.getRect(
          vaultControl('vault.home.check_receive_address'),
        );
        expect(receive.top, greaterThanOrEqualTo(connect.bottom + 11));
        expect(receive.width, connect.width);
        expect(
          vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
          findsOneWidget,
        );
        expect(receive.bottom, greaterThan(693));
        await tester.scrollUntilVisible(
          vaultControl('vault.home.check_receive_address'),
          200,
          scrollable: find.descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        expect(homeScroll(tester).pixels, greaterThan(0));
        expect(
          tester
              .getRect(vaultControl('vault.home.check_receive_address'))
              .bottom,
          lessThanOrEqualTo(693),
        );
        expect(find.byType(Scrollbar), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    for (final brightness in Brightness.values) {
      testWidgets('uses the vector dial in ${brightness.name}', (tester) async {
        await pumpLockedHome(tester, brightness: brightness);
        final dial = vaultControl(VaultSemanticIds.actionScanRequest);
        expect(
          tester.getSize(dial).width,
          closeTo(254 * (390 - 33) / 360, .01),
        );
        expect(tester.getCenter(dial).dx, 196.5);
        expect(tester.getRect(dial).top, greaterThan(200));
        final panel = tester.getRect(
          find.byKey(const ValueKey('home-action-panel')),
        );
        expect(
          panel.top,
          tester.getRect(find.byKey(const ValueKey('home-vault-card'))).bottom,
        );
        expect(panel.height, greaterThan(134));
        expect(tester.takeException(), isNull);
      });
    }
    testWidgets('retains the hero and reachable scan at larger text', (
      tester,
    ) async {
      await pumpLockedHome(tester, textScale: 1.3);
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.actionScanRequest),
        200,
        scrollable: find.descendant(
          of: find.byType(HomeScreen),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-vault-card')), findsOneWidget);
      expect(find.text('Scan Request').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Appearance keeps Theme without an image picker entry', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.settingsTheme),
        160,
        scrollable: find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('Theme'), findsOneWidget);
      expect(find.text('Home image'), findsNothing);
      expect(vaultControl('vault.settings.home_image'), findsNothing);
    });

    testWidgets('Settings group titles are headings for screen readers', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpLockedHome(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pumpAndSettle();
        for (final title in ['Account', 'Appearance', 'Protection']) {
          await tester.scrollUntilVisible(
            find.text(title),
            120,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            tester.getSemantics(find.text(title)).flagsCollection.isHeader,
            isTrue,
            reason: title,
          );
        }
        expect(
          tester.getSemantics(find.text('Name')).flagsCollection.isHeader,
          isFalse,
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('keeps merged Settings facts and removal reachable', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await tester.pumpAndSettle();
      expect(find.text('Account'), findsOneWidget);
      expect(find.byKey(const ValueKey('network-row')), findsOneWidget);
      final accountGroup = find
          .ancestor(
            of: find.byKey(const ValueKey('network-row')),
            matching: find.byType(VaultSurface),
          )
          .first;
      expect(
        tester.getTopLeft(accountGroup).dy -
            tester.getBottomLeft(find.byType(AppBar)).dy,
        20,
      );
      expect(
        find.descendant(of: accountGroup, matching: find.text('Name')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<VaultListRow>(find.byKey(const ValueKey('network-row')))
            .value,
        'Testnet',
      );
      await tester.scrollUntilVisible(
        find.text('Version'),
        200,
        scrollable: find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        ),
      );
      final aboutGroup = find
          .ancestor(
            of: find.text('Version'),
            matching: find.byType(VaultSurface),
          )
          .first;
      expect(
        find.descendant(
          of: aboutGroup,
          matching: find.byKey(const ValueKey('network-row')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: aboutGroup, matching: find.byType(Divider)),
        findsNothing,
      );
      expect(find.text('Security'), findsNothing);
      expect(find.text('Experimental'), findsOneWidget);
      final experimental = tester.widget<VaultToggleTile>(
        find.byKey(const ValueKey('one-time-address-verification-switch')),
      );
      expect(experimental.value, isFalse);
      expect(
        (experimental.subtitle! as Text).data,
        'When off, this phone refuses one-time address requests.',
      );
      final semanticsHandle = tester.ensureSemantics();
      await tester.pump();
      final experimentalSemantics = tester
          .getSemantics(
            find.byKey(const ValueKey('one-time-address-verification-switch')),
          )
          .getSemanticsData();
      expect(
        experimentalSemantics.label,
        contains('One-time address verification'),
      );
      expect(
        experimentalSemantics.label,
        contains('When off, this phone refuses one-time address requests.'),
      );
      semanticsHandle.dispose();
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.retirementEntry),
        160,
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .getSize(
              vaultControlAncestor<VaultListRow>(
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
          200,
          scrollable: find.descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pump(const Duration(milliseconds: 220));
        final toggle = tester.widget<VaultToggleTile>(
          find.byKey(const ValueKey('one-time-address-verification-switch')),
        );
        expect(toggle.value, isFalse);
        expect(toggle.onChanged, isNull);

        read.complete({'version': 1, 'enabled': false});
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'experimental toggle stays closed after a failed read and offers a recheck',
      (tester) async {
        const channel = MethodChannel('com.chainapsis.seal/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var reads = 0, writes = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'oneTimeAddressVerificationRead':
              if (++reads == 1) throw PlatformException(code: 'vault_busy');
              return {'version': 1, 'enabled': false};
            case 'oneTimeAddressVerificationSet':
              writes++;
              return {'version': 1, 'enabled': true};
            case 'qrAutoCloseRead':
              return {
                'version': 1,
                'enabled': true,
                'revision': 1,
                'retryRequired': false,
              };
            case 'appVersion':
              return {
                'version': 1,
                'name': 'host test',
                'build': 'd9',
                'supportedNetworkUpgrade': 'public upgrade',
              };
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await pumpLockedHome(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pumpAndSettle();
        final key = find.byKey(
          const ValueKey('one-time-address-verification-switch'),
        );
        await tester.scrollUntilVisible(
          key,
          200,
          scrollable: find.descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        expect(reads, 1);
        expect(
          find.text('This setting could not be checked. Try again.'),
          findsOneWidget,
        );
        expect(
          tester.widget<VaultToggleTile>(key).onChanged,
          isNull,
          reason: 'An unread setting drawn as off must not accept a write.',
        );
        final recheck = find.byKey(
          const ValueKey('one-time-address-verification-recheck'),
        );
        await tester.scrollUntilVisible(
          recheck,
          120,
          scrollable: find.descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          find.descendant(
            of: recheck,
            matching: find.text('Check setting again'),
          ),
          findsOneWidget,
        );
        await tester.tap(recheck);
        await tester.pumpAndSettle();
        expect(reads, 2);
        expect(writes, 0);
        expect(recheck, findsNothing);
        expect(tester.widget<VaultToggleTile>(key).onChanged, isNotNull);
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

    void expectCompleteRadioLabels(WidgetTester tester) {
      final radios = [
        ('airplane', 'Airplane Mode'),
        ('wifi', 'Wi-Fi'),
        ('bluetooth', 'Bluetooth'),
        ('cellular', 'Cellular'),
      ];
      for (final (id, name) in radios) {
        final tile = find.byKey(ValueKey('preparation-radio-$id'));
        final label = find.descendant(of: tile, matching: find.text(name));
        final circle = find.descendant(
          of: tile,
          matching: find.byKey(const ValueKey('preparation-radio-circle')),
        );
        final paragraph = tester.renderObject<RenderParagraph>(label);
        final style = (paragraph.text as TextSpan).style!;
        expect(style.fontSize, 12);
        expect(style.fontWeight, FontWeight.w500);
        expect(style.letterSpacing, .25);
        expect(paragraph.maxLines, 1);
        expect(paragraph.softWrap, isFalse);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(
          paragraph.size.width,
          closeTo(paragraph.getMaxIntrinsicWidth(double.infinity), .01),
        );
        expect(
          tester.getRect(label).center.dx,
          closeTo(tester.getRect(circle).center.dx, .01),
        );
        expect(tester.getSize(circle), const Size(48, 48));
      }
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
            final notice = find.byWidgetPredicate(
              (w) => w is HomeGuidanceCard && w.kind == 'connection',
            );
            expect(notice, findsOneWidget);
            expect(
              find.descendant(
                of: notice,
                matching: findVaultIcon(VaultGlyph.warning),
              ),
              findsOneWidget,
            );
            expect(find.text('Open connection settings'), findsOneWidget);
            expect(
              vaultControl(VaultSemanticIds.connectionSettingsOpen),
              findsOneWidget,
            );
            await tester.tap(
              vaultControl(VaultSemanticIds.connectionSettingsOpen),
            );
            await tester.pump();
            expect(service.opens, 1);
          }
          final scan = tester.widget<HomeDialButton>(
            find.byType(HomeDialButton),
          );
          expect(scan.onTap, isNotNull);
          expect(
            service.reads,
            observation.support == ConnectionSupport.observed ? 1 : 0,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('connection warning precedes the hidden-response reminder', (
      tester,
    ) async {
      final warning = ConnectionObservation.fromNative({
        'version': 1,
        'support': 'observed',
        'airplaneMode': 'off',
        'wifi': 'on',
        'bluetooth': 'off',
        'usbDebugging': 'unknown',
      });
      await mount(tester, ConnectionFake()..result = warning);
      final app = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller;
      app
        ..recoveryMessage = AppMessage.responseHiddenCheckWallet
        ..notifyListeners();
      await tester.pumpAndSettle();

      expect(find.text(warning.warning!), findsOneWidget);
      expect(
        find.text(
          'The response QR was closed. Check your wallet app before signing this request again.',
        ),
        findsNothing,
      );
    });

    testWidgets(
      'Android preparation shows observed tiles without gating setup',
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
        for (final (id, value) in [
          ('airplane', 'Off'),
          ('wifi', 'On'),
          ('bluetooth', 'Check manually'),
          ('cellular', 'Off'),
        ]) {
          final tile = find.byKey(ValueKey('preparation-radio-$id'));
          await tester.scrollUntilVisible(tile, 160);
          expect(
            find.descendant(of: tile, matching: find.text(value)),
            findsOneWidget,
          );
        }
        expect(
          find.text('Turn on Airplane Mode before signing.'),
          findsOneWidget,
        );
        expect(find.text('Turn off Wi-Fi before signing.'), findsOneWidget);
        expect(
          find.text('Turn off USB debugging before signing.'),
          findsNothing,
        );
        expect(
          find.text(
            'Cellular, NFC, and USB connections are not fully checked. Confirm them in system settings.',
          ),
          findsOneWidget,
        );
        final settings = vaultControlDescendant<TextButton>(
          VaultSemanticIds.connectionSettingsOpen,
        );
        await tester.scrollUntilVisible(settings, 160);
        await tester.pumpAndSettle();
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
          'preparation distinguishes correct wrong and unknown ${brightness.name}/${observation.warning}',
          (tester) async {
            final semantics = tester.ensureSemantics();
            try {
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
              for (final (id, value, target) in [
                ('airplane', observation.airplaneMode, ConnectionSetting.on),
                ('wifi', observation.wifi, ConnectionSetting.off),
                ('bluetooth', observation.bluetooth, ConnectionSetting.off),
              ]) {
                final tile = find.byKey(ValueKey('preparation-radio-$id'));
                await tester.scrollUntilVisible(tile, 140);
                final wrong =
                    value != ConnectionSetting.unknown && value != target;
                final checked =
                    value != ConnectionSetting.unknown && value == target;
                expect(
                  find.descendant(
                    of: tile,
                    matching: findVaultIcon(VaultGlyph.warning),
                  ),
                  wrong ? findsOneWidget : findsNothing,
                );
                expect(
                  find.descendant(
                    of: tile,
                    matching: findVaultIcon(VaultGlyph.checkCircle),
                  ),
                  checked ? findsOneWidget : findsNothing,
                );
                if (value == ConnectionSetting.unknown) {
                  expect(
                    find.descendant(
                      of: tile,
                      matching: find.text('Check manually'),
                    ),
                    findsOneWidget,
                  );
                  expect(
                    tester.getSemantics(tile).getSemanticsData().label,
                    contains('check manually'),
                  );
                }
              }
              final cellular = find.byKey(
                const ValueKey('preparation-radio-cellular'),
              );
              expect(
                find.descendant(
                  of: cellular,
                  matching: findVaultIcon(VaultGlyph.checkCircle),
                ),
                findsNothing,
              );
              expect(
                tester.getSemantics(cellular).getSemanticsData().label,
                'Cellular, should be off',
              );
              expect(
                find.text('Turn off USB debugging before signing.'),
                observation.usbDebugging == UsbDebuggingSetting.on
                    ? findsOneWidget
                    : findsNothing,
              );
              expect(tester.takeException(), isNull);
            } finally {
              semantics.dispose();
            }
          },
        );
      }
    }

    testWidgets(
      'iOS preparation shows only target states and no Settings action',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final service = ConnectionFake()
            ..support = ConnectionSupport.staticOnly;
          await mount(tester, service, locked: false);
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.setupCreate),
          );
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
          await tester.pumpAndSettle();
          expect(
            find.text(
              'Set them like this in Control Center, and turn NFC off if this phone has it.',
            ),
            findsOneWidget,
          );
          for (final (id, label) in [
            ('airplane', 'Airplane Mode, should be on'),
            ('wifi', 'Wi-Fi, should be off'),
            ('bluetooth', 'Bluetooth, should be off'),
            ('cellular', 'Cellular, should be off'),
          ]) {
            final tile = find.byKey(ValueKey('preparation-radio-$id'));
            expect(tester.getSemantics(tile).getSemanticsData().label, label);
            expect(
              find.descendant(
                of: tile,
                matching: findVaultIcon(VaultGlyph.checkCircle),
              ),
              findsNothing,
            );
            expect(
              find.descendant(
                of: tile,
                matching: findVaultIcon(VaultGlyph.warning),
              ),
              findsNothing,
            );
          }
          expect(find.text('Open connection settings'), findsNothing);
          expect(find.byType(VaultDetailsRow), findsNothing);
          expect(find.text('Install current OS updates'), findsOneWidget);
          expect(find.text('Prepare a private space'), findsOneWidget);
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
        } finally {
          semantics.dispose();
        }
      },
    );

    for (final brightness in Brightness.values) {
      testWidgets(
        'preparation cards fit390 and retain20px header gap ${brightness.name}',
        (tester) async {
          final service = ConnectionFake()
            ..result = ConnectionObservation.fromNative({
              'version': 1,
              'support': 'observed',
              'airplaneMode': 'on',
              'wifi': 'on',
              'bluetooth': 'off',
              'usbDebugging': 'unknown',
            });
          tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewPadding);
          await mount(tester, service, locked: false, brightness: brightness);
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.setupCreate),
          );
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
          await tester.pumpAndSettle();
          final scroll = find.byKey(const ValueKey('preparation-scroll'));
          final position = tester
              .state<ScrollableState>(
                find.descendant(of: scroll, matching: find.byType(Scrollable)),
              )
              .position;
          expect(position.maxScrollExtent, 0);
          final first = tester.getRect(
            find.byKey(const ValueKey('preparation-lock-update-card')),
          );
          final offline = tester.getRect(
            find.byKey(const ValueKey('preparation-offline-card')),
          );
          final privacy = tester.getRect(
            find.byKey(const ValueKey('preparation-private-space-card')),
          );
          expectCompleteRadioLabels(tester);
          expect(first.top - tester.getRect(scroll).top, 20);
          expect(offline.top - first.bottom, 10);
          expect(privacy.top - offline.bottom, 10);
          expect(find.byType(Scrollbar), findsNothing);
          final circles = find.byKey(
            const ValueKey('preparation-radio-circle'),
          );
          expect(circles, findsNWidgets(4));
          for (final circle in circles.evaluate()) {
            expect(
              tester.getSize(find.byWidget(circle.widget)),
              const Size(48, 48),
            );
          }
          expect(tester.takeException(), isNull);
        },
      );
    }

    for (final brightness in Brightness.values) {
      testWidgets(
        'short375 preparation uses available space and keeps its dock ${brightness.name}',
        (tester) async {
          tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewPadding);
          await mount(
            tester,
            ConnectionFake()..support = ConnectionSupport.staticOnly,
            locked: false,
            size: const Size(375, 667),
            brightness: brightness,
          );
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.setupCreate),
          );
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
          await tester.pumpAndSettle();
          expectCompleteRadioLabels(tester);
          final scroll = find.byKey(const ValueKey('preparation-scroll'));
          final position = tester
              .state<ScrollableState>(
                find.descendant(of: scroll, matching: find.byType(Scrollable)),
              )
              .position;
          expect(position.maxScrollExtent, 0);
          final dock = find.byKey(
            const ValueKey('preparation-primary-action-dock'),
          );
          final before = tester.getRect(dock);
          expect(before.bottom, 667);
          expect(find.byType(Scrollbar), findsNothing);
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(
            find.text('Prepare a private space').hitTestable(),
            findsOneWidget,
          );
          expect(tester.getRect(dock), before);
          expect(tester.takeException(), isNull);
        },
      );
    }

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
        expect(vault.authenticatedInspections, 1);
        expect(app.requests, same(requests));
        expect(service.reads, 1);
        expect(app.stage, AppStage.shell);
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
              vaultControl(VaultSemanticIds.setupCreate).hitTestable(),
              160,
            );
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
            await tester.pumpAndSettle();
          }
          final action = home ? 'Scan Request' : 'Check device protection';
          if (home) {
            await tester.ensureVisible(
              vaultControl(VaultSemanticIds.actionScanRequest),
            );
            await tester.pumpAndSettle();
          }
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

void _homeEntryRouteTests() {
  group('Home private entry motion', () {
    setUpAll(loadCaptureFonts);
    Future<
      ({
        AppController app,
        RecordingUnifiedScanService service,
        List<String> mounts,
      })
    >
    mount(
      WidgetTester tester, {
      bool reduced = false,
      RequestCamera? camera,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final signer = _controller(ProductNative());
      final service = RecordingUnifiedScanService(timed: false);
      final mounts = <String>[];
      await tester.pumpWidget(
        VaultApp(
          controller: signer,
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          unifiedScanService: service,
          unifiedCameraService: camera ?? RequestCamera(),
          cameraBuilder: (handle, _) {
            mounts.add(handle);
            return const ColoredBox(
              key: ValueKey('mounted-test-camera'),
              color: Colors.blueGrey,
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      final app = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller;
      expect(app.stage, AppStage.shell);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        signer.dispose();
        await service.dispose();
      });
      return (app: app, service: service, mounts: mounts);
    }

    for (final action in [
      VaultSemanticIds.actionScanRequest,
      'vault.home.check_receive_address',
    ]) {
      testWidgets(
        '$action delays camera only until the scan card entry finishes',
        (tester) async {
          final fixture = await mount(tester);
          final control = vaultControl(action);
          await tester.ensureVisible(control);
          await tester.pumpAndSettle();
          await tester.tap(control);
          await tester.pump();
          await tester.pump();
          expect(fixture.app.stage, AppStage.unifiedScan);
          expect(fixture.service.starts, hasLength(1));
          expect(fixture.mounts, isEmpty);
          expect(
            find.byKey(const ValueKey('scan-entry-camera-placeholder')),
            findsOneWidget,
          );
          final page = tester.getRect(find.byType(UnifiedScanScreen));
          final frame = find.byKey(const ValueKey('scan-modal-card'));
          final initial = tester.getTopLeft(frame);
          await tester.pump(const Duration(milliseconds: 110));
          expect(tester.getTopLeft(frame).dx, initial.dx);
          expect(tester.getTopLeft(frame).dy, lessThan(initial.dy));
          expect(tester.getRect(find.byType(UnifiedScanScreen)), page);
          expect(fixture.mounts, isEmpty);
          fixture.app.notifyListeners();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 110));
          expect(fixture.mounts, hasLength(1));
          expect(
            find.byKey(const ValueKey('mounted-test-camera')),
            findsOneWidget,
          );
          final opacity = tester.widget<Opacity>(
            find
                .ancestor(
                  of: find.byKey(const ValueKey('mounted-test-camera')),
                  matching: find.byType(Opacity),
                )
                .first,
          );
          expect(opacity.opacity, 1);
          final closing = fixture.app.closeUnifiedScan();
          await tester.pumpAndSettle();
          await closing;
          expect(fixture.app.stage, AppStage.shell);
          expect(fixture.service.cancellations, hasLength(1));
        },
      );
    }

    testWidgets('Connect enters without translating its consent or QR area', (
      tester,
    ) async {
      final fixture = await mount(tester);
      final control = vaultControl(VaultSemanticIds.homeConnectWallet);
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      await tester.tap(control);
      await tester.pump();
      expect(fixture.app.stage, AppStage.accountReveal);
      final target = find.byKey(const ValueKey('account-connection-facts'));
      final start = tester.getTopLeft(target);
      final opacity = tester.widget<Opacity>(
        find.ancestor(of: target, matching: find.byType(Opacity)).first,
      );
      expect(opacity.opacity, 0);
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.getTopLeft(target), start);
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.getTopLeft(target), start);
      expect(fixture.mounts, isEmpty);
    });

    testWidgets(
      'quick X before220ms closes the admitted owner without mounting a camera',
      (tester) async {
        final fixture = await mount(tester);
        await fixture.app.openUnifiedScan();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
        await tester.pumpAndSettle();
        expect(fixture.app.stage, AppStage.shell);
        expect(fixture.service.cancellations, hasLength(1));
        expect(fixture.mounts, isEmpty);
        await tester.pump(const Duration(milliseconds: 300));
        expect(fixture.mounts, isEmpty);
        expect(find.byType(UnifiedScanScreen), findsNothing);
      },
    );

    testWidgets(
      'pending permission keeps the entry card static and cancels without a view',
      (tester) async {
        final permission = Completer<bool>();
        final camera = RequestCamera()..onPermission = () => permission.future;
        final fixture = await mount(tester, camera: camera);
        final opening = fixture.app.openUnifiedScan();
        await tester.pump();
        final card = find.byKey(
          const ValueKey('scan-entry-camera-placeholder'),
        );
        expect(tester.widget<ColoredBox>(card).color, const Color(0xFF1B1F1F));
        await tester.pump(const Duration(milliseconds: 110));
        expect(card, findsOneWidget);
        expect(fixture.service.starts, isEmpty);
        await fixture.app.closeUnifiedScan();
        permission.complete(true);
        await opening;
        await tester.pumpAndSettle();
        expect(fixture.app.stage, AppStage.shell);
        expect(fixture.service.starts, isEmpty);
        expect(fixture.mounts, isEmpty);
      },
    );

    testWidgets(
      'reduced motion fades the card without travel before mounting',
      (tester) async {
        final fixture = await mount(tester, reduced: true);
        await fixture.app.openUnifiedScan();
        await tester.pump();
        await tester.pump();
        final card = find.byKey(const ValueKey('scan-modal-card'));
        final rectangle = tester.getRect(card);
        expect(fixture.mounts, isEmpty);
        expect(
          find.byKey(const ValueKey('scan-entry-camera-placeholder')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.getRect(card), rectangle);
        expect(fixture.mounts, isEmpty);
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.getRect(card), rectangle);
        expect(fixture.mounts, hasLength(1));
        expect(
          VaultPageTransition.entryCompleteOf(
            tester.element(find.byType(UnifiedScanScreen)),
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'background during entry cannot later mount the cancelled camera',
      (tester) async {
        final fixture = await mount(tester);
        await fixture.app.openUnifiedScan();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(fixture.mounts, isEmpty);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(fixture.mounts, isEmpty);
        expect(fixture.app.stage, AppStage.shell);
        expect(fixture.service.cancellations, hasLength(1));
      },
    );
  });
}
