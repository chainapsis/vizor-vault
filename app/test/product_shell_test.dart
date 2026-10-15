import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/product_shell.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';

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
  int probes = 0;

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(command);
    if (command['op'] == 'open') return _review();
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async {
    probes++;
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

SealController _controller(ProductNative native) => SealController(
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
      SealApp(controller: controller, vaultService: MemoryVaultService()),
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
      find.text('Create wallet').hitTestable(),
      180,
    );
    await tester.pumpAndSettle();
    expect(find.text('Create wallet').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'one protection check enables native setup without a preview escape',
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
        SealApp(controller: controller, vaultService: MemoryVaultService()),
      );
      await tester.pumpAndSettle();
      await _reachProtection(tester);

      expect(find.text('Protected storage available'), findsOneWidget);
      expect(find.text('Protection method'), findsOneWidget);
      expect(
        find.widgetWithIcon(FilledButton, Icons.security_outlined),
        findsNothing,
      );
      await tester.scrollUntilVisible(find.text('Create wallet'), 200);
      expect(find.text('Create wallet'), findsOneWidget);
      expect(find.text('Open limited preview'), findsNothing);
      expect(find.text('Scan request'), findsNothing);
      expect(find.text('Connect a wallet app'), findsNothing);
      expect(find.textContaining('Use test accounts only'), findsNothing);
      expect(native.probes, 1);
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
      SealApp(controller: controller, vaultService: MemoryVaultService()),
    );
    await tester.pumpAndSettle();
    await _reachProtection(tester);

    expect(
      find.text('Protection result could not be verified'),
      findsOneWidget,
    );
    expect(controller.capability!.recoveryProfiles, isEmpty);
    expect(find.text('Use a recovery phrase instead'), findsNothing);
    expect(find.text('Check protection again'), findsNothing);
    expect(find.text('Protection details'), findsOneWidget);
    expect(find.text('Try again').hitTestable(), findsOneWidget);
    expect(find.text('Open limited preview'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Restore wallet'), findsNothing);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(native.probes, 2);
    expect(
      find.text('Protection result could not be verified'),
      findsOneWidget,
    );
    await controller.cancel();
  });

  testWidgets('unobserved protection shows its task mark in a tile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _controller(ProductNative());
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    final app = AppController(
      controller,
      vaultService: MemoryVaultService(),
      initialStage: AppStage.protection,
    );
    addTearDown(app.dispose);
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Check this phone before continuing'), findsOneWidget);
    final mark = find.byKey(const ValueKey('protection-heading-mark'));
    expect(tester.getSize(mark), const Size(48, 48));
    final decoration =
        tester.widget<Container>(mark).decoration! as BoxDecoration;
    expect(decoration.border, isNotNull);
    expect(decoration.borderRadius, BorderRadius.circular(14));
    expect(
      find.descendant(of: mark, matching: find.byIcon(Icons.shield_outlined)),
      findsOneWidget,
    );
    expect(find.text('Other options'), findsNothing);
    expect(find.text('Check protection again'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final restoring in [false, true]) {
    testWidgets(
      'groups secondary protection options for ${restoring ? 'restore' : 'create'}',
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
          SealApp(controller: controller, vaultService: MemoryVaultService()),
        );
        await _reachProtection(tester, restoring: restoring);

        expect(find.text('Protected storage available'), findsOneWidget);
        final mark = find.byKey(const ValueKey('protection-heading-mark'));
        expect(tester.getSize(mark), const Size(48, 48));
        expect(find.text('StrongBox'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(HazeActionDock),
            matching: find.text(restoring ? 'Restore wallet' : 'Create wallet'),
          ),
          findsOneWidget,
        );
        final body = find.byType(ProtectionScreen);
        expect(
          find.descendant(of: body, matching: find.byType(OutlinedButton)),
          findsNothing,
        );
        expect(
          find.descendant(of: body, matching: find.byType(TextButton)),
          findsNothing,
        );
        expect(find.text('Check again'), findsNothing);

        final titles = [
          restoring
              ? 'Create a new wallet instead'
              : 'Use a recovery phrase instead',
          'Check protection again',
          'Protection details',
        ];
        await tester.scrollUntilVisible(
          find.text('Protection details').hitTestable(),
          200,
        );
        await tester.pumpAndSettle();
        expect(find.text('Other options'), findsOneWidget);
        final group = find.ancestor(
          of: find.text(titles.first),
          matching: find.byType(HazeSurface),
        );
        expect(group, findsOneWidget);
        final contentLeft = tester
            .getRect(
              find.descendant(of: group, matching: find.byType(Column)).first,
            )
            .left;
        for (final title in titles) {
          final label = find.text(title);
          expect(
            tester.element(
              find.ancestor(of: label, matching: find.byType(HazeSurface)),
            ),
            same(tester.element(group)),
            reason: title,
          );
          final row = find.ancestor(of: label, matching: find.byType(ListTile));
          expect(
            tester.getSize(row.first).height,
            greaterThanOrEqualTo(48),
            reason: title,
          );
          expect(
            tester.getRect(label).left,
            closeTo(contentLeft, 0.5),
            reason: title,
          );
          // The ExpansionTile header keeps its own disclosure semantics.
          if (title != 'Protection details') {
            expect(
              tester.getSemantics(label),
              isSemantics(isButton: true, isEnabled: true, hasTapAction: true),
              reason: title,
            );
          }
        }
        expect(
          find.descendant(
            of: find.ancestor(
              of: find.text('Check protection again'),
              matching: find.byType(ListTile),
            ),
            matching: find.byIcon(Icons.refresh),
          ),
          findsOneWidget,
        );
        expect(find.text('Open limited preview'), findsNothing);

        await tester.tap(find.text('Protection details'));
        await tester.pumpAndSettle();
        final report = find.byIcon(Icons.phonelink_lock_outlined);
        await tester.scrollUntilVisible(report.hitTestable(), 120);
        expect(
          tester.element(
            find.ancestor(of: report, matching: find.byType(HazeSurface)),
          ),
          same(tester.element(group)),
        );
        expect(tester.getRect(report).left, closeTo(contentLeft, 0.5));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('setup preserves its back path without a preview escape', (
    tester,
  ) async {
    final controller = _controller(ProductNative());
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    await tester.pumpWidget(
      SealApp(controller: controller, vaultService: MemoryVaultService()),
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
    expect(find.text('Open limited preview'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Prepare this phone'), findsOneWidget);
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
      SealApp(controller: controller, startInSyntheticReview: true),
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
        SealApp(
          controller: signer,
          vaultService: vault,
          recoveryService: recovery,
        ),
      );
      await _reachProtection(tester, restoring: true);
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
      expect(find.text('Zcash\u00A0testnet'), findsOneWidget);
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
      SealApp(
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
    expect(
      find.text('Scan a payment request from your wallet app.'),
      findsOneWidget,
    );
    expect(find.text('Scan request'), findsOneWidget);
    expect(find.text('Keys stay on this phone'), findsNothing);
    expect(find.text('Zcash\u00A0testnet'), findsOneWidget);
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
      find.text('Protection details').hitTestable(),
      180,
    );
    expect(find.text('Check device protection').hitTestable(), findsNothing);
    expect(find.text('Physical validation pending'), findsNothing);
    expect(find.textContaining('Use test accounts only'), findsNothing);
    expect(find.text('Keep this phone offline'), findsOneWidget);
    await tester.tap(find.text('Protection details'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('Keep the OS current'),
      120,
    );
    expect(find.textContaining('Keep the OS current'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Check device protection').hitTestable(),
      120,
    );
    expect(find.text('Check device protection').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('App information'), findsOneWidget);
    expect(find.text('Connection'), findsOneWidget);
    expect(find.text('QR only'), findsOneWidget);
    expect(find.text('Signing profile'), findsOneWidget);
    expect(find.text('Vault status'), findsNothing);
    expect(find.text('Protection'), findsNothing);
    expect(find.text('Offline updates are not configured'), findsNothing);
    vault.profile = null;
    vault.state = VaultState.inconsistent;
    await tester.pumpWidget(
      SealApp(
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
      SealApp(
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

  testWidgets('storage inspection displays a fixed code and remains blocked', (
    tester,
  ) async {
    final native = ProductNative();
    final signer = _controller(native);
    addTearDown(signer.dispose);
    final vault = MemoryVaultService()
      ..onInventory = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'inconsistent',
        'inspectionCode': 'IOS-A04',
      });
    await tester.pumpWidget(SealApp(controller: signer, vaultService: vault));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Storage inspection code: IOS-A04.'),
      findsOneWidget,
    );
    expect(find.text('Create a wallet'), findsNothing);
    expect(find.text('Scan request'), findsNothing);
    expect(find.text('Review recovery steps').hitTestable(), findsOneWidget);
    expect(
      find.text('Remove wallet from this phone').hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text('Inspect storage again'));
    await tester.pumpAndSettle();
    expect(vault.inspections, 2);
    expect(
      find.textContaining('Storage inspection code: IOS-A04.'),
      findsOneWidget,
    );
    expect(native.calls, isEmpty);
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
        'inspectionCode': 'IOS-K03',
      });
      var attempt = 0;
      vault.onInspect = () async {
        attempt++;
        if (attempt == 1) throw const NativeFailure('vault_denied');
        return VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-user-presence',
        });
      };
      await tester.pumpWidget(SealApp(controller: signer, vaultService: vault));
      await tester.pumpAndSettle();
      expect(find.text('Vault locked'), findsOneWidget);
      expect(find.text('Vault setup is unverified'), findsNothing);
      expect(find.textContaining('Storage inspection code:'), findsNothing);
      expect(find.text('Unlock vault').hitTestable(), findsOneWidget);
      expect(find.text('Trouble unlocking?').hitTestable(), findsOneWidget);
      expect(find.text('Review recovery steps'), findsNothing);
      expect(find.text('Remove wallet from this phone'), findsNothing);
      expect(vault.authenticatedInspections, 1);
      await tester.tap(find.text('Trouble unlocking?'));
      await tester.pumpAndSettle();
      expect(find.text('Recover on another signer'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Vault locked'), findsOneWidget);
      await tester.tap(find.text('Unlock vault'));
      await tester.pumpAndSettle();
      expect(vault.authenticatedInspections, 2);
      expect(find.text('Sign a payment'), findsOneWidget);
      expect(native.calls, isEmpty);
    },
  );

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
      SealApp(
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
      find.text('Protection details').hitTestable(),
      180,
    );
    await tester.tap(find.text('Protection details'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('Keep the OS current'),
      180,
    );
    expect(find.textContaining('Keep the OS current'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Security rows drop leading icons at large text', (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final signer = _controller(ProductNative());
    addTearDown(signer.dispose);
    await tester.pumpWidget(
      SealApp(
        controller: signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Security'));
    await tester.pumpAndSettle();

    final title = find.text('View recovery words');
    await tester.scrollUntilVisible(title.hitTestable(), 160);
    await tester.pumpAndSettle();
    // Rows are built lazily; check the icons once both rows are laid out.
    await tester.ensureVisible(find.text('My recovery words may be exposed'));
    await tester.pumpAndSettle();
    final security = find.byType(SecurityScreen);
    for (final icon in [Icons.key_outlined, Icons.warning_amber_outlined]) {
      expect(
        find.descendant(of: security, matching: find.byIcon(icon)),
        findsNothing,
      );
    }
    await tester.ensureVisible(title);
    await tester.pumpAndSettle();
    final titleRect = tester.getRect(title);
    final firstLine = 16 * 2 * 1.3;
    final chevron = tester.getRect(
      find.descendant(
        of: find.ancestor(of: title, matching: find.byType(ListTile)),
        matching: find.byIcon(Icons.chevron_right),
      ),
    );
    expect(chevron.top, greaterThanOrEqualTo(titleRect.top - 0.5));
    expect(chevron.bottom, lessThanOrEqualTo(titleRect.top + firstLine + 0.5));
    final card = find.ancestor(of: title, matching: find.byType(HazeSurface));
    final contentLeft = tester
        .getRect(find.descendant(of: card, matching: find.byType(Column)).first)
        .left;
    expect(titleRect.left, closeTo(contentLeft, 0.5));
    final titleStyle = tester.widget<Text>(title).style!;
    final detailStyle = tester
        .widget<Text>(find.text('Compare with your paper backup'))
        .style!;
    expect(detailStyle.color, tester.element(title).secondaryText);
    expect(detailStyle.fontSize, lessThan(titleStyle.fontSize!));
    expect(tester.takeException(), isNull);
  });

  group('Vizor Vault Home', () {
    setUpAll(loadCaptureFonts);

    Future<SealController> pumpLockedHome(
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
        SealApp(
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
      final account = tester.getRect(find.text('Account\u00A00'));
      final network = tester.getRect(find.text('Zcash\u00A0testnet'));
      expect(network.left, greaterThan(account.right));
      expect((network.center.dy - account.center.dy).abs(), lessThan(2));
      expect(find.text(' · '), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('stacks the account line at large text', (tester) async {
      await pumpLockedHome(tester, size: const Size(320, 740), textScale: 2);
      final account = tester.getRect(find.text('Account\u00A00'));
      final network = tester.getRect(find.text('Zcash\u00A0testnet'));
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
        find.widgetWithText(FilledButton, 'Scan request'),
      );
      expect(scan.top, greaterThanOrEqualTo(viewport.top));
      expect(scan.bottom, lessThanOrEqualTo(viewport.bottom - 32));
      expect(find.text('Scan request').hitTestable(), findsOneWidget);
      expect(find.byType(HazeHorizonBand), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final brightness in Brightness.values) {
      testWidgets(
        'rests the horizon band below content in ${brightness.name}',
        (tester) async {
          await pumpLockedHome(tester, brightness: brightness);
          expect(find.byIcon(Icons.qr_code_scanner), findsOneWidget);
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
                  of: find.text('Check receive address'),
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

    testWidgets('aligns Security notice and removal with the page inset', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(HazeFactRow), findsNWidgets(3));
      expect(find.text('Zcash testnet'), findsOneWidget);
      await tester.tap(find.text('Security'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(HazeNotice, 'Keep this phone offline'),
        findsOneWidget,
      );
      // Ordinary text keeps the leading row icons.
      expect(
        find.descendant(
          of: find.byType(SecurityScreen),
          matching: find.byIcon(Icons.key_outlined),
        ),
        findsOneWidget,
      );
      final remove = find.text('Remove wallet from this phone');
      await tester.scrollUntilVisible(remove.hitTestable(), 160);
      await tester.pumpAndSettle();
      final observation = find.text('Protection details');
      expect(
        tester.getRect(remove).left,
        closeTo(tester.getRect(observation).left, 1),
      );
      expect(
        tester
            .getSize(
              find.ancestor(of: remove, matching: find.byType(TextButton)),
            )
            .height,
        greaterThanOrEqualTo(48),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
