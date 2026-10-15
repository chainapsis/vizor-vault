import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/native_service.dart';
import 'package:haze/data/recovery_service.dart';
import 'package:haze/data/vault_service.dart';
import 'package:haze/main.dart';
import 'package:haze/ui/action_dock.dart';
import 'package:haze/ui/haze_components.dart';
import 'package:haze/ui/haze_controller.dart';

import 'support/custody_fakes.dart';

Map<String, dynamic> _review() {
  final manifest = jsonDecode(
    File('../fixtures/ordinary-send/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  return {
    'ok': true,
    'handle': List.filled(64, 'a').join(),
    'review': jsonDecode(
      File('../fixtures/ordinary-send/review.json').readAsStringSync(),
    ),
    'reviewHash': manifest['review_hash'],
    'requestDigest': manifest['request_digest'],
    'effectHash': manifest['effect_hash'],
  };
}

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

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(command);
    if (command['op'] == 'open') return _review();
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async => observation;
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

HazeController _controller(ProductNative native) => HazeController(
  native,
  fixtureLoader: () async => {'account': '00', 'request': '00'},
);

Future<void> _reachProtection(
  WidgetTester tester, {
  bool restoring = false,
}) async {
  await tester.pumpAndSettle();
  await tester.tap(
    find.text(restoring ? 'Restore a wallet' : 'Create a wallet'),
  );
  await tester.pumpAndSettle();
  expect(find.text('Prepare this phone'), findsOneWidget);
  await tester.scrollUntilVisible(find.text('Check device protection'), 200);
  expect(
    tester
        .widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Check device protection'),
        )
        .onPressed,
    isNotNull,
  );
  await tester.tap(find.text('Check device protection'));
  await tester.pump();
  expect(
    find.text('Confirm this preparation step to continue.'),
    findsOneWidget,
  );
  expect(
    tester
        .widget<CheckboxListTile>(find.byType(CheckboxListTile).first)
        .focusNode!
        .hasFocus,
    isTrue,
  );
  for (final title in [
    'Use a dedicated phone',
    'Install current OS updates',
    'Turn off radios',
    'Prepare a private space',
  ]) {
    await tester.scrollUntilVisible(find.text(title), 160);
    await tester.tap(
      find.ancestor(
        of: find.text(title),
        matching: find.byType(CheckboxListTile),
      ),
    );
    await tester.pump();
  }
  await tester.scrollUntilVisible(find.text('Check device protection'), 200);
  await tester.tap(find.text('Check device protection'));
  await tester.pumpAndSettle();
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
      HazeApp(controller: controller, vaultService: MemoryVaultService()),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Create a wallet').hitTestable(),
      240,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create a wallet'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('do not prove the phone is air-gapped'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
    for (final title in [
      'Use a dedicated phone',
      'Install current OS updates',
      'Turn off radios',
      'Prepare a private space',
    ]) {
      await tester.scrollUntilVisible(find.text(title).hitTestable(), 160);
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text(title),
          matching: find.byType(CheckboxListTile),
        ),
      );
      await tester.pump();
    }
    await tester.scrollUntilVisible(
      find.text('Check device protection').hitTestable(),
      180,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check device protection'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsOneWidget);
    expect(
      find.widgetWithIcon(FilledButton, Icons.security_outlined),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      find.text('Inspect protection').hitTestable(),
      180,
    );
    await tester.pumpAndSettle();
    expect(find.text('Inspect protection').hitTestable(), findsOneWidget);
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
        HazeApp(controller: controller, vaultService: MemoryVaultService()),
      );
      await tester.pumpAndSettle();
      await _reachProtection(tester);
      await tester.tap(find.text('Inspect protection'));
      await tester.pumpAndSettle();

      expect(find.text('Protected storage available'), findsOneWidget);
      expect(find.text('Protection method'), findsOneWidget);
      expect(
        find.widgetWithIcon(FilledButton, Icons.security_outlined),
        findsNothing,
      );
      await tester.scrollUntilVisible(find.text('Create wallet'), 200);
      expect(find.text('Create wallet'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Open limited preview').hitTestable(),
        200,
      );
      await tester.ensureVisible(find.text('Open limited preview'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open limited preview'));
      await tester.pumpAndSettle();

      expect(find.text('Set up your signer.'), findsOneWidget);
      expect(find.text('Scan request'), findsNothing);
      expect(find.text('Show account QR'), findsNothing);
      expect(find.text('Open synthetic review'), findsNothing);
      expect(find.text('Set up your signer.'), findsOneWidget);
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
      HazeApp(controller: controller, vaultService: MemoryVaultService()),
    );
    await tester.pumpAndSettle();
    await _reachProtection(tester);
    await tester.tap(find.text('Inspect protection'));
    await tester.pumpAndSettle();

    expect(
      find.text('Protection result could not be verified'),
      findsOneWidget,
    );
    expect(controller.capability!.recoveryProfiles, isEmpty);
    await controller.cancel();
  });

  testWidgets('setup and limited preview preserve their back path', (
    tester,
  ) async {
    final controller = _controller(ProductNative());
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    await tester.pumpWidget(
      HazeApp(controller: controller, vaultService: MemoryVaultService()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create a wallet'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Create a wallet'), findsOneWidget);

    await _reachProtection(tester);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Prepare this phone'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Check device protection'), 200);
    await tester.tap(find.text('Check device protection'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inspect protection'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Open limited preview').hitTestable(),
      200,
    );
    await tester.ensureVisible(find.text('Open limited preview'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open limited preview'));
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
      HazeApp(controller: controller, startInSyntheticReview: true),
    );
    await tester.tap(find.byTooltip('Back to preview'));
    await native.resetStarted.future;
    await tester.pumpWidget(const SizedBox.shrink());
    native.releaseReset.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'native recovery completion routes to a freshly observed locked vault',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final signer = _controller(ProductNative());
      final vault = MemoryVaultService();
      final recovery = RecordingRecoveryService()
        ..onLaunch = () async {
          vault.state = VaultState.locked;
          vault.profile = RecoveryProfile.androidStrongBox.wireId;
          return RecoveryOutcome.completed;
        };
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        HazeApp(
          controller: signer,
          vaultService: vault,
          recoveryService: recovery,
        ),
      );
      await _reachProtection(tester, restoring: true);
      await tester.tap(find.text('Inspect protection'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Restore wallet').hitTestable(),
        180,
      );
      await tester.pumpAndSettle();
      expect(find.text('Restore wallet').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Restore wallet'));
      await tester.pumpAndSettle();
      expect(recovery.calls, [
        (RecoveryMode.restore, RecoveryProfile.androidStrongBox),
      ]);
      expect(find.text('Sign a payment'), findsOneWidget);
      expect(find.text('Zcash testnet'), findsOneWidget);
      expect(find.textContaining('Zcash testnet ·'), findsNothing);
      expect(find.text('Create a wallet'), findsNothing);
    },
  );

  testWidgets('existing and failed bootstrap inventories bypass empty setup', (
    tester,
  ) async {
    final signer = _controller(ProductNative());
    addTearDown(signer.dispose);
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    );
    await tester.pumpWidget(
      HazeApp(
        key: const ValueKey('locked'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sign a payment'), findsOneWidget);
    expect(find.byType(HazeActionDock), findsNothing);
    expect(
      find.ancestor(
        of: find.text('Scan request'),
        matching: find.byType(HazeSurface),
      ),
      findsOneWidget,
    );
    expect(find.text('Scan a payment request from Vizor.'), findsOneWidget);
    expect(find.text('Scan request'), findsOneWidget);
    expect(find.text('Keys stay on this phone'), findsNothing);
    expect(find.text('Zcash testnet'), findsOneWidget);
    expect(find.textContaining('Zcash testnet ·'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Security'));
    await tester.pumpAndSettle();
    expect(find.text('Vault protected'), findsOneWidget);
    expect(find.textContaining('StrongBox ·'), findsOneWidget);
    expect(find.textContaining('Authentication on access'), findsOneWidget);
    expect(find.text('Recovery backup'), findsOneWidget);
    expect(find.text('Compare with your paper backup'), findsOneWidget);
    expect(find.text('Vault access'), findsNothing);
    expect(find.text('Vault status'), findsNothing);
    expect(find.text('Device checklist'), findsNothing);
    expect(find.text('Fresh device authentication'), findsNothing);
    expect(find.text('QR only'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('View latest device observation').hitTestable(),
      180,
    );
    expect(find.text('Inspect again').hitTestable(), findsNothing);
    await tester.tap(find.text('View latest device observation'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('Keep the OS current'),
      120,
    );
    expect(find.textContaining('Keep the OS current'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Inspect again').hitTestable(),
      120,
    );
    expect(find.text('Inspect again').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('App information'), findsOneWidget);
    expect(find.text('Connection'), findsOneWidget);
    expect(find.text('Vizor · QR only'), findsOneWidget);
    expect(find.text('Signing profile'), findsOneWidget);
    expect(find.text('Vault status'), findsNothing);
    expect(find.text('Protection'), findsNothing);
    expect(find.text('Offline updates are not configured'), findsNothing);
    vault.profile = null;
    vault.state = VaultState.inconsistent;
    await tester.pumpWidget(
      HazeApp(
        key: const ValueKey('inconsistent'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Vault records do not match'), findsOneWidget);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Create a wallet'), findsNothing);
    vault.state = VaultState.missing;
    await tester.pumpWidget(
      HazeApp(
        key: const ValueKey('missing'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Protected storage is missing'), findsOneWidget);
    expect(
      find.textContaining('protected vault needed by this app'),
      findsOneWidget,
    );
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Create a wallet'), findsNothing);
  });

  testWidgets('basic Home and Security stay readable at narrow large text', (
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
      HazeApp(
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
    expect(find.text('Sign a payment'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Scan request').hitTestable(),
      160,
    );
    await tester.pumpAndSettle();
    expect(find.text('Scan request').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Security'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Compare with your paper backup'),
      180,
    );
    expect(find.text('Compare with your paper backup'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('View latest device observation').hitTestable(),
      180,
    );
    await tester.tap(find.text('View latest device observation'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('Keep the OS current'),
      180,
    );
    expect(find.textContaining('Keep the OS current'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
