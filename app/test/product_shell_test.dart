import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/signer_network.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/vault_problem.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/passphrase_fakes.dart';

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
                'reason':
                    'The disposable key matched the requested prototype profile.',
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
    await tester.scrollUntilVisible(find.text(title).hitTestable(), 160);
    await tester.tap(find.text(title).hitTestable());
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
      SealApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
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
        SealApp(
          passphraseService: PassphraseFake(),
          controller: controller,
          vaultService: MemoryVaultService(),
        ),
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
      expect(find.text('Connect a wallet app'), findsNothing);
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
      SealApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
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
    // Without a profile only the re-check and the observation stay grouped;
    // the preview is the docked action and keeps its stated limit.
    expect(find.text('Use a recovery phrase instead'), findsNothing);
    expect(find.text('Check protection again'), findsOneWidget);
    expect(find.text('Device observation'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(HazeActionDock),
        matching: find.text('Open limited preview'),
      ),
      findsOneWidget,
    );
    expect(find.text('Open limited preview'), findsOneWidget);
    expect(
      find.text('The preview contains no active vault and cannot sign.'),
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
    await tester.pumpWidget(
      SealApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
    );
    await _reachProtection(tester);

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

  for (final tee in [false, true]) {
    testWidgets(
      'automatically selects ${tee ? 'TEE' : 'StrongBox'} without a profile picker',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = _controller(
          ProductNative(
            observation: tee ? _teeObservation() : null,
          ),
        );
        addTearDown(() async {
          await controller.cancel();
          controller.dispose();
        });
        await tester.pumpWidget(
          SealApp(
            passphraseService: PassphraseFake(),
            controller: controller,
            vaultService: MemoryVaultService(),
          ),
        );
        await _reachProtection(tester);
        await tester.tap(find.text('Inspect protection'));
        await tester.pumpAndSettle();
        expect(find.byType(ChoiceChip), findsNothing);

        expect(find.text('Protected storage available'), findsOneWidget);
        final mark = find.byKey(const ValueKey('protection-heading-mark'));
        expect(tester.getSize(mark), const Size(48, 48));
        expect(
          find.text(tee ? 'Trusted environment' : 'StrongBox'),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(HazeActionDock),
            matching: find.text('Create wallet'),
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
          'Use a recovery phrase instead',
          'Check protection again',
          'Open limited preview',
          'Device observation',
        ];
        await tester.scrollUntilVisible(
          find.text('Device observation').hitTestable(),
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
          if (title != 'Device observation') {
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
        expect(
          find.text('The preview contains no active vault and cannot sign.'),
          findsOneWidget,
        );

        await tester.tap(find.text('Device observation'));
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

  testWidgets('setup and limited preview preserve their back path', (
    tester,
  ) async {
    final controller = _controller(ProductNative());
    addTearDown(() async {
      await controller.cancel();
      controller.dispose();
    });
    await tester.pumpWidget(
      SealApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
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
      SealApp(
        passphraseService: PassphraseFake(),
        controller: controller,
        startInSyntheticReview: true,
      ),
    );
    await tester.tap(find.byTooltip('Back to preview'));
    await native.resetStarted.future;
    await tester.pumpWidget(const SizedBox.shrink());
    native.releaseReset.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  for (final profile in [RecoveryProfile.androidStrongBox, RecoveryProfile.androidTee]) {
    testWidgets(
      'automatic ${profile.name} restore routes to its freshly observed vault',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final native = ProductNative(
          observation: profile == RecoveryProfile.androidTee ? _teeObservation() : null,
        );
        final signer = _controller(native);
        final vault = MemoryVaultService();
        final recovery =
            RecordingRecoveryService()
              ..onLaunch = () async {
                vault.state = VaultState.locked;
                vault.profile = profile.wireId;
                return RecoveryOutcome.completed;
              };
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          SealApp(
            passphraseService: PassphraseFake(),
            controller: signer,
            vaultService: vault,
            recoveryService: recovery,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Restore a wallet'));
        await tester.pumpAndSettle();
        expect(native.probeCalls, 1);
        expect(recovery.calls, [
          (RecoveryMode.restore, profile),
        ]);
        expect(find.text('Prepare this phone'), findsNothing);
        expect(find.text('Inspect protection'), findsNothing);
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.byType(ProtectionScreen), findsNothing);
        expect(find.text('Connect your wallet app'), findsOneWidget);
        expect(find.text('Scan request'), findsOneWidget);
        expect(find.text('Zcash\u00A0testnet'), findsOneWidget);
        expect(find.textContaining('Zcash testnet ·'), findsNothing);
        expect(find.text('Create a wallet'), findsNothing);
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
      SealApp(
        passphraseService: PassphraseFake(),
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
    expect(
      find.text(kSignerNetworkLabel.replaceAll(' ', '\u00A0')),
      findsOneWidget,
    );
    expect(find.textContaining('$kSignerNetworkLabel ·'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Security'), findsOneWidget);
    expect(find.text('This wallet'), findsOneWidget);
    expect(find.text('Account name'), findsOneWidget);
    expect(find.text('Recovery backup'), findsNothing);
    expect(find.text('Vault status'), findsNothing);
    await tester.scrollUntilVisible(find.text('App information'), 120);
    await tester.scrollUntilVisible(find.text('Connection'), 120);
    expect(find.text('Connection'), findsOneWidget);
    expect(find.text('QR only'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Security').hitTestable(), -160);
    await tester.tap(find.text('Security').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(SecurityScreen), findsOneWidget);
    expect(find.text('Keep this phone offline'), findsOneWidget);
    expect(find.text('Protection details'), findsOneWidget);
    await tester.tap(find.text('Protection details'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Check device protection').hitTestable(),
      120,
    );
    final probesBeforeRetry = native.probeCalls;
    await tester.tap(find.text('Check device protection').hitTestable());
    await tester.pumpAndSettle();
    expect(native.probeCalls, probesBeforeRetry + 1);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Offline updates are not configured'), findsNothing);
    vault.profile = null;
    vault.state = VaultState.inconsistent;
    await tester.pumpWidget(
      SealApp(
        passphraseService: PassphraseFake(),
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
        passphraseService: PassphraseFake(),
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

  testWidgets('storage inspection keeps its fixed code in support details', (
    tester,
  ) async {
    final native = ProductNative();
    final signer = _controller(native);
    addTearDown(signer.dispose);
    final vault =
        MemoryVaultService()
          ..onInventory =
              () async => VaultInventory.fromNative({
                'version': 1,
                'state': 'inconsistent',
                'recoveryEligible': false,
                'inspectionCode': 'IOS-A04',
              });
    await tester.pumpWidget(
      SealApp(
        passphraseService: PassphraseFake(),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Storage inspection code:'), findsNothing);
    await tester.tap(find.text('Details for support'));
    await tester.pumpAndSettle();
    expect(find.text('Storage inspection code: IOS-A04'), findsOneWidget);
    expect(find.text('Create a wallet'), findsNothing);
    expect(find.text('Scan request'), findsNothing);
    await tester.tap(find.text('Inspect storage again'));
    await tester.pumpAndSettle();
    expect(vault.inspections, 2);
    expect(find.text('Details for support'), findsOneWidget);
    expect(native.calls, isEmpty);
  });

  group('automatic TEE protection presentation', () {
    setUpAll(loadCaptureFonts);
    for (final viewport in captureViewports) {
      testWidgets('read-only method and enabled setup ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        final boundary = GlobalKey();
        final signer = _controller(ProductNative(observation: _teeObservation()));
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: SealApp(
              passphraseService: PassphraseFake(),
              controller: signer,
              vaultService: MemoryVaultService(),
              recoveryService: RecordingRecoveryService(),
            ),
          ),
        );
        await _reachProtection(tester);
        await tester.tap(find.text('Inspect protection'));
        await tester.pumpAndSettle();
        expect(find.byType(ChoiceChip), findsNothing);
        await tester.scrollUntilVisible(find.text('Trusted environment'), 160);
        expect(find.text('Trusted environment'), findsOneWidget);
        final create = find.widgetWithText(FilledButton, 'Create wallet');
        expect(tester.widget<FilledButton>(create).onPressed, isNotNull);
        expect(create.hitTestable(), findsOneWidget);
        await tester.ensureVisible(find.text('Trusted environment'));
        await tester.pumpAndSettle();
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
        final vault =
            MemoryVaultService()
              ..onInventory =
                  () async => throw const NativeFailure('vault_storage');
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: SealApp(
              passphraseService: PassphraseFake(),
              controller: signer,
              vaultService: vault,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final advice = find.text(
          'Close this app completely, then reopen it to check storage again. '
          'This check does not access recovery words or sign a transaction.',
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
          primaryControls: ['Inspect storage again'],
        );
        await tester.tap(find.text('Inspect storage again'));
        await tester.pumpAndSettle();
        expect(vault.inspections, 2);
        expect(advice, findsOneWidget);
        expect(find.text('Scan request'), findsNothing);
        expect(native.calls, isEmpty);
        await tester.scrollUntilVisible(find.text('Details for support'), 180);
        await tester.tap(find.text('Details for support'));
        await tester.pumpAndSettle();
        expect(find.text('Storage inspection code: APP-I03'), findsOneWidget);
        await tester.ensureVisible(
          find.text('Storage inspection code: APP-I03'),
        );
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
      vault.onInventory =
          () async => VaultInventory.fromNative({
            'version': 1,
            'state': 'unavailable',
            'recoveryEligible': false,
            'inspectionCode': 'IOS-K03',
          });
      vault.onInspect =
          () async => VaultInventory.fromNative({
            'version': 1,
            'state': 'locked',
            'profile': 'ios-keychain-device-passcode',
            'recoveryEligible': true,
          });
      await tester.pumpWidget(
        SealApp(
          passphraseService: PassphraseFake(),
          controller: signer,
          vaultService: vault,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Vault locked'), findsOneWidget);
      expect(find.text('Vault setup is unverified'), findsNothing);
      expect(find.textContaining('Storage inspection code:'), findsNothing);
      expect(vault.authenticatedInspections, 0);
      await tester.tap(find.text('Unlock vault'));
      await tester.pumpAndSettle();
      expect(vault.authenticatedInspections, 1);
      expect(find.text('Sign a payment'), findsOneWidget);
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
      SealApp(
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
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('App information'), 180);
    expect(find.text('App information'), findsOneWidget);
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
      SealApp(
        passphraseService: PassphraseFake(),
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
    final settings = find.byType(SecurityScreen);
    for (final icon in [Icons.key_outlined, Icons.warning_amber_outlined]) {
      expect(
        find.descendant(of: settings, matching: find.byIcon(icon)),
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
    final contentLeft =
        tester
            .getRect(
              find.descendant(of: card, matching: find.byType(Column)).first,
            )
            .left;
    expect(titleRect.left, closeTo(contentLeft, 0.5));
    final titleStyle = tester.widget<Text>(title).style!;
    final detailStyle =
        tester.widget<Text>(find.text('Compare with your paper backup')).style!;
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

    ScrollPosition homeScroll(WidgetTester tester) =>
        tester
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
      final network = tester.getRect(
        find.text(kSignerNetworkLabel.replaceAll(' ', '\u00A0')),
      );
      expect(network.left, greaterThan(account.right));
      expect((network.center.dy - account.center.dy).abs(), lessThan(2));
      expect(find.text(' · '), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('stacks the account line at large text', (tester) async {
      await pumpLockedHome(tester, size: const Size(320, 740), textScale: 2);
      final account = tester.getRect(find.text('Account\u00A00'));
      final network = tester.getRect(
        find.text(kSignerNetworkLabel.replaceAll(' ', '\u00A0')),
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

    testWidgets('keeps merged Settings facts and removal reachable', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Account'), findsOneWidget);
      expect(find.text('Network'), findsOneWidget);
      expect(find.text('Security'), findsOneWidget);
      expect(find.text('Zcash testnet'), findsOneWidget);
      await tester.tap(find.text('Security'));
      await tester.pumpAndSettle();
      final remove = find.text('Remove wallet from this phone');
      await tester.scrollUntilVisible(remove.hitTestable(), 160);
      await tester.pumpAndSettle();
      expect(
        tester
            .getSize(find.ancestor(of: remove, matching: find.byType(ListTile)))
            .height,
        greaterThanOrEqualTo(48),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
