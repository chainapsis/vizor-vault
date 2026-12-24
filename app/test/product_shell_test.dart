import 'support/account_display_native_fake.dart';
import 'support/account_name_fakes.dart' show EditorStore;

import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/credential_terminal_fixture.dart';
import 'support/setup_test_steps.dart';

import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/home/native/home_presentation_client.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultStatusBlock;

import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_action.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/widgets/vault_result.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/features/scanning/screens/unified_scan_screen.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';

import 'dart:async';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart'
    show UnifiedScanPurpose;
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/scanning/state/unified_scan_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/scanning/widgets/scan_permission_page.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/setup_check_expectations.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/unified_scan_fakes.dart';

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

class ProductNative implements CapabilityClient {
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

Future<void> _openHomeConnectionAdvice(WidgetTester tester) async {
  final warning = vaultControl(VaultSemanticIds.homeConnectionWarning);
  await tester.ensureVisible(warning);
  await tester.tap(warning);
  await tester.pumpAndSettle();
}

Future<void> _reachPreparation(
  WidgetTester tester, {
  bool restoring = false,
}) async {
  await tester.pumpAndSettle();
  final action = vaultControl(
    restoring ? VaultSemanticIds.setupRestore : VaultSemanticIds.setupCreate,
  );
  await tester.ensureVisible(action);
  expect(action.hitTestable(), findsOneWidget);
  await tester.tap(action);
  await tester.pumpAndSettle();
  expect(find.text('Two phones,\none wallet'), findsOneWidget);
  expect(
    tester.getTopLeft(find.text('Vizor Wallet shows and sends')).dy,
    lessThan(tester.getTopLeft(find.text('Vizor Vault holds the keys')).dy),
  );
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
  expect(find.text('Prepare this phone'), findsOneWidget);
}

Future<void> _reachProtection(
  WidgetTester tester, {
  bool restoring = false,
}) async {
  await _reachPreparation(tester, restoring: restoring);
  await _confirmAndCheck(tester);
}

Future<void> _confirmAndCheck(WidgetTester tester) async {
  final action = vaultControl(VaultSemanticIds.setupCheckProtection);
  final handle = tester.ensureSemantics();
  try {
    expect(
      tester
          .getSemantics(action)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isFalse,
    );
    // Optional native lock advice can fall back to a personal confirmation.
    await tester.pump(const Duration(milliseconds: 1500));
    await confirmPreparationChecks(tester);
    expect(action.hitTestable(), findsOneWidget);
    expect(
      tester
          .getSemantics(action)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    await tester.tap(action);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    final readiness = find.byWidgetPredicate(
      (widget) => widget is SetupPreparationScreen && widget.checking,
    );
    expect(readiness, findsOneWidget);
    final presentation = tester.widget<SetupPreparationScreen>(readiness);
    if (!presentation.controller.signer.busy) {
      // A public row resolves every 420ms after the actual probe. Settlement
      // alone does not advance timers when Reduce Motion mutes the spinner.
      for (var row = 0; row < 3; row++) {
        await tester.pump(const Duration(milliseconds: 420));
      }
      await tester.pumpAndSettle();
      expect(
        find.text('You confirmed'),
        presentation.controller.recoveryProfiles.isEmpty
            ? findsNothing
            : findsOneWidget,
      );
    }
  } finally {
    handle.dispose();
  }
}

void main() {
  setUpAll(loadCaptureFonts);
  _homeEntryRouteTests();
  for (final reduced in [false, true]) {
    testWidgets(
      'entry waiting has no intermediate loading page reduced=$reduced',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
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
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: reduced,
              ),
              child: child!,
            ),
            home: StorageScreen(controller: app),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Opening your wallet…'), findsNothing);
        expect(
          find.text('Stay in this app while your phone checks access.'),
          findsNothing,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(VaultStatusBlock), findsNothing);
        expect(find.byType(VaultButton), findsNothing);
        expect(vault.authenticatedInspections, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const MaterialApp(home: Text('Home')));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Opening your wallet…'), findsNothing);
        expect(find.text('Home'), findsOneWidget);
      },
    );
  }

  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  var optionalProfileUnavailable = false;
  setUp(() {
    optionalProfileUnavailable = false;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // These shell scenarios use unknown public lock advice. Resolve that OS
    // query explicitly instead of relying on a spinner to advance its timeout.
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      (call) async {
        if (call.method == 'readScreenLockAdvice') {
          return {'version': 1, 'state': 'unknown'};
        }
        if (optionalProfileUnavailable &&
            call.method == 'selectedWalletDisplayIdentity') {
          throw PlatformException(code: 'vault_inactive');
        }
        return accountDisplayNativeReply(call) ??
            (throw MissingPluginException(call.method));
      },
    );
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        null,
      ),
    );
  });
  for (final failed in [false, true]) {
    testWidgets(
      'lock cover drops screenshot notice and consumes back (failed=$failed)',
      (tester) async {
        final controller = _controller(ProductNative());
        addTearDown(controller.dispose);
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        );
        final screenshots = StreamController<void>.broadcast(sync: true);
        addTearDown(screenshots.close);
        await tester.pumpWidget(
          VaultApp(
            credentialClient: appCredentialClient(),
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(sessions: vault.sessions),
            controller: controller,
            vaultService: vault,
            screenshotBlockedEvents: screenshots.stream,
          ),
        );
        await tester.pumpAndSettle();
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        if (failed) {
          vault.sessions.locking(failed: true);
          expect(app.privacyLockFailure, isTrue);
        } else {
          unawaited(app.lockWallet());
          expect(app.preparingExplicitLock, isTrue);
        }
        screenshots.add(null);
        expect(await tester.binding.handlePopRoute(), isTrue);
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey('screenshot-blocked-sheet'),
            skipOffstage: false,
          ),
          findsNothing,
        );
      },
    );
  }
  for (final viewport in captureViewports) {
    for (final blocked in [true, false]) {
      final surface = blocked ? 'screen' : 'sheet';
      testWidgets(
        'storage full notice is informational and exact $surface ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final boundary = GlobalKey();
          final controller = _controller(ProductNative());
          addTearDown(controller.dispose);
          final vault = MemoryVaultService();
          if (blocked) {
            vault.onInventory = () async =>
                throw const NativeFailure('vault_storage');
          }
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: VaultApp(
                credentialClient: appCredentialClient(),
                connectionStateService: ConnectionFake(),
                passphraseService: PassphraseFake(),
                controller: controller,
                vaultService: vault,
              ),
            ),
          );
          await tester.pumpAndSettle();
          Future<void> send(String method, Object? args) async {
            await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
              PlatformCapabilityClient.channel.name,
              const StandardMethodCodec().encodeMethodCall(
                MethodCall(method, args),
              ),
              (_) {},
            );
            await tester.pumpAndSettle();
          }

          if (blocked) {
            expect(find.text('Storage could not be checked'), findsOneWidget);
          }
          void expectCenteredResult() {
            final link = vaultControl(VaultSemanticIds.reviewSupportDetails);
            final viewport = tester.getRect(
              find
                  .ancestor(
                    of: link,
                    matching: find.byType(SingleChildScrollView),
                  )
                  .first,
            );
            final group = tester
                .getRect(find.byType(ResultBadge))
                .expandToInclude(tester.getRect(link));
            // Match the plain result's 24 pt top inset and 36 pt footer.
            final center = (viewport.top + 24 + viewport.bottom - 36) / 2;
            expect(group.center.dy, closeTo(center, 1));
          }

          if (blocked && viewport.textScale == 1) expectCenteredResult();
          final inspections = vault.inspections;
          await send('storageFull', {'version': 1, 'message': 'ENOSPC'});
          await send('storageFull', {'version': 2});
          expect(find.text(ShellCopy.storageFullTitle), findsNothing);
          await send('storageFull', {'version': 1});
          await send('storageFull', {'version': 1});
          expect(find.text(ShellCopy.storageFullTitle), findsOneWidget);
          expect(find.text(ShellCopy.storageFullBody), findsOneWidget);
          if (blocked && viewport.textScale == 1) expectCenteredResult();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'storage-full-$surface',
            viewport: viewport,
            primaryControls: blocked
                ? const ['Review recovery steps']
                : const ['Close'],
          );
          expect(find.text('Storage could not be checked'), findsNothing);
          if (viewport.textScale > 1) {
            final body = find.text(ShellCopy.storageFullBody);
            final scroll = Scrollable.of(tester.element(body)).position;
            expect(scroll.maxScrollExtent, greaterThan(0));
            scroll.jumpTo(scroll.maxScrollExtent);
            await tester.pumpAndSettle();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'storage-full-$surface-scrolled',
              viewport: viewport,
              primaryControls: blocked
                  ? const ['Review recovery steps']
                  : const ['Close'],
            );
          }
          if (blocked) {
            expect(find.byType(VaultSheetContents), findsNothing);
            expect(find.text('Check again'), findsNothing);
            expect(
              vaultControl(VaultSemanticIds.reviewSupportDetails),
              findsOneWidget,
            );
            await tester.tap(vaultControl(VaultSemanticIds.recoverySteps));
            await tester.pumpAndSettle();
            expect(
              vaultControl(VaultSemanticIds.screenRecovery),
              findsOneWidget,
            );
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(find.text(ShellCopy.storageFullTitle), findsOneWidget);
          } else {
            await tester.tap(vaultControl(VaultSemanticIds.actionClose));
            await tester.pumpAndSettle();
            expect(find.text(ShellCopy.storageFullTitle), findsNothing);
            expect(vaultControl(VaultSemanticIds.setupCreate), findsOneWidget);
          }
          expect(vault.inspections, inspections);
        },
      );
    }
  }
  for (final viewport in captureViewports.where((v) => v.name == '390-light')) {
    testWidgets('screenshot shield notice keeps setup ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final boundary = GlobalKey();
      final controller = _controller(ProductNative());
      addTearDown(controller.dispose);
      final screenshots = StreamController<void>.broadcast(sync: true);
      addTearDown(screenshots.close);

      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: VaultApp(
            credentialClient: appCredentialClient(),
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(),
            controller: controller,
            vaultService: MemoryVaultService(),
            screenshotBlockedEvents: screenshots.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.setupCreate).hitTestable(),
        240,
      );
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
      await continueSetupLockThroughUi(tester);
      await tester.pumpAndSettle();
      expect(find.text('Two phones,\none wallet'), findsOneWidget);

      screenshots.add(null);
      await tester.pumpAndSettle();
      screenshots.add(null);
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('screenshot-blocked-sheet'));
      expect(sheet, findsOneWidget, reason: 'Repeated events show one sheet');
      expect(find.text(ShellCopy.screenshotBlockedTitle), findsOneWidget);
      expect(find.text(ShellCopy.screenshotBlockedBody), findsOneWidget);
      expect(
        tester.widget<VaultResult>(find.byType(VaultResult)).variant,
        VaultResultVariant.notice,
      );
      expect(
        tester
            .widget<VaultSheetContents>(find.byType(VaultSheetContents))
            .showTitle,
        isFalse,
      );
      expect(find.text(ShellCopy.notice), findsNothing);
      final mark = find.byType(ResultBadge);
      expect(tester.widget<ResultBadge>(mark).icon, VaultIcons.screenshotOff);
      expect(
        tester.getCenter(mark).dx,
        closeTo(
          tester.getCenter(find.text(ShellCopy.screenshotBlockedTitle)).dx,
          1,
        ),
      );
      expect(
        tester.getBottomLeft(mark).dy,
        lessThan(
          tester.getTopLeft(find.text(ShellCopy.screenshotBlockedTitle)).dy,
        ),
      );
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'screenshot-blocked-notice',
        viewport: viewport,
        primaryControls: const ['Close'],
      );
      expect(
        find.textContaining('recording or mirroring', findRichText: true),
        findsNothing,
      );
      expect(
        find.text('Two phones,\none wallet', skipOffstage: false),
        findsOneWidget,
        reason: 'The setup step stays underneath the informational sheet',
      );

      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text('Two phones,\none wallet'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Disconnect from all networks'), findsOneWidget);

      screenshots.add(null);
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget, reason: 'A later screenshot informs again');
    });
  }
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
        credentialClient: appCredentialClient(),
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
    await continueSetupLockThroughUi(tester);
    await tester.pumpAndSettle();

    expect(find.text('Two phones,\none wallet'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Disconnect from all networks'), findsOneWidget);
    expect(find.byType(ShaderMask), findsWidgets);
    for (final task in ['Update the system', 'Have pen and paper']) {
      await tester.ensureVisible(find.text(task));
      await tester.pumpAndSettle();
      expect(find.text(task).hitTestable(), findsOneWidget);
    }
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.setupCheckProtection),
    );
    await tester.pumpAndSettle();
    await _confirmAndCheck(tester);
    expect(find.text('This phone is ready for Vizor Vault'), findsOneWidget);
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
          credentialClient: appCredentialClient(),
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          controller: controller,
          vaultService: MemoryVaultService(),
        ),
      );
      await tester.pumpAndSettle();
      await _reachProtection(tester);

      expect(native.probeCalls, 1);
      expect(find.text('This phone is ready for Vizor Vault'), findsOneWidget);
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
      expect(find.text('Continue').hitTestable(), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.setupProtectionDetails),
        findsNothing,
      );
      expect(
        controller.capability!.recoveryProfiles,
        contains(RecoveryProfile.androidStrongBox),
      );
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
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1500));
      controller.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        credentialClient: appCredentialClient(),
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
    );
    await tester.pumpAndSettle();
    await _reachProtection(tester);

    expect(find.text('Protection could not be confirmed'), findsWidgets);
    expect(controller.capability!.recoveryProfiles, isEmpty);
    expect(find.text('Create Wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    expect(vaultControl(VaultSemanticIds.setupCreate), findsNothing);
    expect(vaultControl(VaultSemanticIds.setupRestore), findsNothing);
    expect(find.text('Continue'), findsNothing);
    final retry = vaultControl(VaultSemanticIds.actionRetry);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(native.probeCalls, 2);
    expect(controller.capability!.recoveryProfiles, isEmpty);
    expect(vaultControl(VaultSemanticIds.setupCreate), findsNothing);
    expect(vaultControl(VaultSemanticIds.setupRestore), findsNothing);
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
          credentialClient: appCredentialClient(),
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(),
          controller: controller,
          vaultService: MemoryVaultService(),
        ),
      );
      await _reachProtection(tester);
      expect(native.probeCalls, 1);
      expect(controller.busy, isTrue);

      expect(find.text('Checking this phone…'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('protection-heading-mark')),
        findsNothing,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Other options'), findsNothing);
      expect(find.text('Check again'), findsNothing);
      expect(tester.takeException(), isNull);
      pending.complete(native.observation);
      await tester.pump();
      for (var row = 0; row < 3; row++) {
        await tester.pump(const Duration(milliseconds: 420));
      }
      await tester.pumpAndSettle();
      expect(find.text('This phone is ready for Vizor Vault'), findsOneWidget);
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
            credentialClient: appCredentialClient(),
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(),
            controller: signer,
            vaultService: MemoryVaultService(),
            recoveryService: recovery,
          ),
        );
        await _reachProtection(tester);
        expect(find.byType(ChoiceChip), findsNothing);
        expect(
          find.text('This phone is ready for Vizor Vault'),
          findsOneWidget,
        );
        expect(find.text('Secure chip'), findsNothing);
        expect(
          signer.capability!.recoveryProfiles.first,
          tee ? RecoveryProfile.androidTee : RecoveryProfile.androidStrongBox,
        );
        expect(
          vaultControl(VaultSemanticIds.setupProtectionDetails),
          findsNothing,
        );
        await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
        await continueSetupLockThroughUi(tester);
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
        credentialClient: appCredentialClient(),
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(),
        controller: controller,
        vaultService: MemoryVaultService(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
    await continueSetupLockThroughUi(tester);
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
            credentialClient: appCredentialClient(),
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(sessions: vault.sessions),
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
        await continueSetupLockThroughUi(tester);
        await tester.pumpAndSettle();
        expect(recovery.calls, hasLength(1));
        expect(
          find.byWidgetPredicate(
            (widget) => widget is SetupPreparationScreen && widget.checking,
          ),
          findsNothing,
        );
        expect(find.text('Create Wallet'), findsNothing);
        expect(find.text('Create wallet'), findsNothing);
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
          expect(
            find.byWidgetPredicate(
              (widget) => widget is SetupPreparationScreen && widget.checking,
            ),
            findsNothing,
          );
          expect(find.text('Create Wallet'), findsNothing);
          expect(find.text('Create wallet'), findsNothing);
          expect(find.byType(HomeScreen), findsNothing);
          entry.complete(VaultEntryOpened(await vault.inventory()));
        }
        await tester.pumpAndSettle();
        if (completed) {
          expect(find.text('Your Vault is Ready'), findsNothing);
          expect(find.text('Name your vault'), findsNothing);
          expect(
            vaultControl(VaultSemanticIds.screenAccountExport),
            findsNothing,
          );
        }
        expect(
          find.byType(HomeScreen),
          completed ? findsOneWidget : findsNothing,
        );
        expect(
          find.byWidgetPredicate(
            (widget) => widget is SetupPreparationScreen && widget.checking,
          ),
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
              credentialClient: appCredentialClient(),
              connectionStateService: ConnectionFake(),
              passphraseService: PassphraseFake(sessions: vault.sessions),
              controller: signer,
              vaultService: vault,

              recoveryService: recovery,
            ),
          );
          await _reachProtection(tester);
          await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
          await continueSetupLockThroughUi(tester);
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
          expect(
            find.byWidgetPredicate(
              (widget) => widget is SetupPreparationScreen && widget.checking,
            ),
            findsNothing,
          );
          final reads = vault.inspections;
          final entries = vault.authenticatedInspections;
          await tester.pump(const Duration(seconds: 1));
          expect(vault.inspections, reads);
          expect(vault.authenticatedInspections, entries);
          vault.onInventory = null;
          vault.onEntry = null;
          await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.screenAccountExport),
            findsNothing,
          );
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
            credentialClient: appCredentialClient(),
            connectionStateService: ConnectionFake(),
            passphraseService: PassphraseFake(sessions: vault.sessions),
            controller: signer,
            vaultService: vault,

            recoveryService: recovery,
          ),
        );
        await tester.pumpAndSettle();
        await _reachProtection(tester, restoring: true);
        expect(recovery.calls, isEmpty);
        await tester.tap(vaultControl(VaultSemanticIds.setupRestore));
        await continueSetupLockThroughUi(tester);
        await tester.pumpAndSettle();
        expect(
          vaultControl(VaultSemanticIds.screenAccountExport),
          findsNothing,
        );
        expect(native.probeCalls, 1);
        expect(recovery.calls, [(RecoveryMode.restore, profile)]);
        expect(find.text('Prepare this phone'), findsNothing);
        expect(
          vaultControl(VaultSemanticIds.setupCheckProtection),
          findsNothing,
        );
        expect(find.byType(ChoiceChip), findsNothing);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is SetupPreparationScreen && widget.checking,
          ),
          findsNothing,
        );
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(
          tester
              .widget<ProductShell>(find.byType(ProductShell))
              .controller
              .recoveryMessage,
          isNull,
        );
        final intro = find.byKey(const ValueKey('home-introduction-dismiss'));
        expect(intro, findsNothing);
        expect(
          vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
          findsOneWidget,
        );
        await tester.tapAt(
          tester
              .getRect(vaultControl(VaultSemanticIds.actionScanRequest))
              .center,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        final key = vaultControl(VaultSemanticIds.homeUnlock);
        // An unavailable host GPU opens the scanner directly. A rendered lock
        // first exposes its real accessibility unlock action.
        if (key.evaluate().isNotEmpty) {
          final semantics = tester.ensureSemantics();
          await tester.pump();
          final unlock = tester.getSemantics(key);
          tester.binding.performSemanticsAction(
            SemanticsActionEvent(
              nodeId: unlock.id,
              viewId: tester.view.viewId,
              type: SemanticsAction.tap,
            ),
          );
          semantics.dispose();
        }
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(intro, findsNothing);
        expect(find.text('Scan request'), findsOneWidget);
        expect(find.text('Testnet'), findsNothing);
        expect(find.textContaining('Zcash testnet ·'), findsNothing);
        expect(find.text('Create wallet'), findsNothing);
      },
    );
  }

  testWidgets('existing and failed bootstrap inventories bypass empty setup', (
    tester,
  ) async {
    optionalProfileUnavailable = true;
    final native = ProductNative();
    final signer = _controller(native);
    addTearDown(signer.dispose);
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    );
    await tester.pumpWidget(
      VaultApp(
        credentialClient: appCredentialClient(),
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(sessions: vault.sessions),
        key: const ValueKey('locked'),
        accountDisplayNameStore: EditorStore()
          ..stored = AccountDisplayName.fromLocalInput('Main'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.actionScanRequest))
          .properties
          .enabled,
      isTrue,
    );
    expect(
      find.text(
        'Show a signing request or receiving address from Vizor Wallet.',
      ),
      findsNothing,
    );
    expect(
      find.text('Testnet'),
      kSignerNetwork == 'testnet' ? findsOneWidget : findsNothing,
    );
    expect(find.text('Create Wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Security'), findsOneWidget);
    expect(find.text('Vault'), findsOneWidget);
    // The shell fixture does not supply an avatar read.
    expect(find.text(ShellCopy.imageUnavailableTapToRetry), findsOneWidget);
    expect(find.text('Secret passphrase'), findsNothing);
    expect(find.text('Connection'), findsNothing);
    expect(find.text('Privacy'), findsNothing);
    expect(vaultControl(VaultSemanticIds.settingsProtection), findsOneWidget);

    vault.profile = null;
    vault.state = VaultState.inconsistent;
    // Each app root owns the one credential renderer for its messenger.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      VaultApp(
        credentialClient: appCredentialClient(),
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(sessions: vault.sessions),
        key: const ValueKey('inconsistent'),
        controller: signer,
        vaultService: vault,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Wallet records do not match'), findsOneWidget);
    expect(find.text('Create Wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Create Wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    vault.state = VaultState.missing;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      VaultApp(
        credentialClient: appCredentialClient(),
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(sessions: vault.sessions),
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
    expect(find.text('Create Wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Create Wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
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
        passphraseService: PassphraseFake(sessions: vault.sessions),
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
      await tester.pumpAndSettle();
      final homeFinder = find.byType(HomeContent, skipOffstage: false);
      final originalHome = tester.state(homeFinder);
      final refresh = app.refreshInventory();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(HomeContent), findsOneWidget);
      expect(tester.state(homeFinder), same(originalHome));
      final busyHome = tester.widget<HomeContent>(homeFinder);
      expect(busyHome.scanBusy, isTrue);
      expect(busyHome.onScan, isNull);
      expect(busyHome.onSettings, isNull);
      expect(busyHome.onConnect, isNull);
      expect(busyHome.onAddress, isNull);
      expect(find.text('Preparing scanner…'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-scan-busy')), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionScanRequest), findsNothing);
      for (final id in [
        VaultSemanticIds.homeConnectWallet,
        VaultSemanticIds.homeShowMyAddress,
      ]) {
        expect(
          tester.widget<Semantics>(vaultControl(id)).properties.enabled,
          isFalse,
        );
      }
      expect(tester.takeException(), isNull);

      await app.openUnifiedScan();
      expect(app.stage, AppStage.shell);
      pendingInventory.complete(observed);
      await refresh;
      await tester.pumpAndSettle();
      expect(tester.state(homeFinder), same(originalHome));
      expect(tester.widget<HomeContent>(homeFinder).scanBusy, isFalse);
      expect(find.text('Preparing scanner…'), findsNothing);
      app
        ..recoveryMessage = AppMessage.recoveryInterrupted
        ..notifyListeners();
      await tester.pumpAndSettle();
      expect(tester.state(homeFinder), same(originalHome));
      expect(find.byType(HomeContent), findsOneWidget);
      final coveredHome = tester.widget<HomeContent>(homeFinder);
      expect(coveredHome.scanBusy, isFalse);
      expect(coveredHome.onScan, isNull);
      expect(coveredHome.onSettings, isNull);
      expect(
        find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
        findsOneWidget,
      );
      expect(find.text(ShellCopy.notice), findsOneWidget);
      expect(app.pendingHomeAttention, isNotNull);
      await tester.tap(
        vaultControl(VaultSemanticIds.actionClose).hitTestable(),
      );
      await tester.pumpAndSettle();
      expect(app.pendingHomeAttention, isNull);
      expect(tester.state(homeFinder), same(originalHome));
      expect(tester.widget<HomeContent>(homeFinder).onScan, isNotNull);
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
        credentialClient: appCredentialClient(),
        connectionStateService: ConnectionFake(),
        passphraseService: PassphraseFake(sessions: vault.sessions),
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
    expect(find.text('IOS-A04'), findsOneWidget);
    expect(find.text('Create Wallet'), findsNothing);
    expect(find.text('Create wallet'), findsNothing);
    expect(find.text('Scan request'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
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
      passphraseService: PassphraseFake(sessions: vault.sessions),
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

    await tester.pumpAndSettle();
    final home = find.byType(HomeContent, skipOffstage: false);
    final homeState = tester.state(home);
    await app.openUnifiedScan();
    await tester.pump(const Duration(milliseconds: 300));
    expect(app.stage, AppStage.unifiedScan);
    expect(tester.state(home), same(homeState));
    expect(tester.widget<HomeContent>(home).scanBusy, isFalse);
    expect(
      find.byKey(const ValueKey('home-scan-busy'), skipOffstage: false),
      findsNothing,
    );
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
              credentialClient: appCredentialClient(),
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
        final create = vaultControl(VaultSemanticIds.setupCreate);
        final handle = tester.ensureSemantics();
        expect(
          tester
              .getSemantics(create)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue,
        );
        handle.dispose();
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
              credentialClient: appCredentialClient(),
              connectionStateService: ConnectionFake(),
              passphraseService: PassphraseFake(sessions: vault.sessions),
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
          primaryControls: const ['Review recovery steps'],
        );
        expect(find.text('Check again'), findsNothing);
        expect(vault.inspections, 1);
        expect(advice, findsOneWidget);
        expect(find.text('Scan request'), findsNothing);
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.reviewSupportDetails),
        );
        await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
        await tester.pumpAndSettle();
        expect(find.text('APP-I03'), findsOneWidget);
        await tester.ensureVisible(find.text('APP-I03'));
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
          credentialClient: appCredentialClient(),
          connectionStateService: ConnectionFake(),
          passphraseService: PassphraseFake(sessions: vault.sessions),
          controller: signer,
          vaultService: vault,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Storage could not be checked'), findsOneWidget);
      expect(find.text('Enter this vault’s PIN or password'), findsNothing);
      expect(find.text('Unlock wallet'), findsNothing);
      expect(find.text('Vault setup could not be confirmed'), findsNothing);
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
        credentialClient: appCredentialClient(),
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
    expect(vaultControl(VaultSemanticIds.actionScanRequest), findsOneWidget);
    expect(find.byType(HomeScreen), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Scan request').hitTestable(),
      160,
    );
    await tester.pumpAndSettle();
    expect(find.text('Scan request').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    // This test deliberately scrolled down to the large caption. Return to
    // the page's header before opening Settings; initial visibility is pinned above.
    await tester.drag(
      find
          .descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(Scrollable),
          )
          .first,
      const Offset(0, 5000),
    );
    await tester.pumpAndSettle();
    expect(
      vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Security'), findsOneWidget);
    expect(find.text('Show secret passphrase'), findsNothing);
    expect(find.text('Passphrase account'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('About & update guide'), 180);
    expect(find.text('About'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings recovery rows retain decorative icons at large text', (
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
        credentialClient: appCredentialClient(),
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
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final title = find.text('Passphrase account');
    await tester.scrollUntilVisible(
      vaultControl(VaultSemanticIds.passphraseEntry),
      160,
    );
    expect(find.text('My recovery words may be exposed'), findsNothing);
    final row = vaultControl(VaultSemanticIds.passphraseEntry);
    final icon = find.descendant(
      of: row,
      matching: find.byIcon(VaultIcons.layers),
    );
    expect(icon, findsOneWidget);
    expect(tester.getSize(row).height, greaterThanOrEqualTo(52));
    expect(tester.widget<Icon>(icon).size, 24);
    final titleRect = tester.getRect(title);
    final chevron = tester.getRect(
      find.descendant(of: row, matching: find.byIcon(VaultIcons.chevronRight)),
    );
    expect(chevron.center.dy, closeTo(titleRect.center.dy, 1));
    expect(tester.takeException(), isNull);
  });

  group('Vizor Vault Home', () {
    Future<VaultController> pumpLockedHome(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1,
      Brightness brightness = Brightness.light,
      bool deferReceive = false,
      AccountDisplayNameClient? nameStore,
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
        credentialClient: appCredentialClient(),
        accountService: RecordingAccountService()
          ..onReceiveAddressReveal = deferReceive
              ? () async => throw const NativeFailure('vault_busy')
              : null,
        accountDisplayNameStore: nameStore,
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
      expect(find.text('Scan request'), findsOneWidget);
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
        await tester.pump(const Duration(milliseconds: 300));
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

    testWidgets('iOS edge back uses the account close action', (tester) async {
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
        expect(app.stage, AppStage.shell);
        expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
        expect(find.byType(HomeScreen), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    for (final brightness in Brightness.values) {
      for (final compact in [false, true]) {
        for (final origin in const ['created', 'restored']) {
          testWidgets(
            'draft Home replaces the introductory card and ring: ${brightness.name} $compact $origin',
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
              final tile = vaultControl(VaultSemanticIds.homeConnectWallet);
              app.connectionIntroductionPending = true;
              app.notifyListeners();
              await tester.pump();
              expect(tester.widget<Semantics>(tile).properties.enabled, isTrue);
              await tester.ensureVisible(tile);
              await tester.pumpAndSettle();
              final plate = tester.widget<AnimatedContainer>(
                find.descendant(
                  of: tile,
                  matching: find.byWidgetPredicate(
                    (widget) =>
                        widget is AnimatedContainer &&
                        widget.decoration is ShapeDecoration,
                  ),
                ),
              );
              final shape = (plate.decoration! as ShapeDecoration).shape;
              expect(shape, isA<RoundedSuperellipseBorder>());
              expect(
                (shape as RoundedSuperellipseBorder).side,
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
      'setup-completed copy stays off Home because Ready replaces it',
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
          find.text('Vault setup completed. Keep your secret passphrase safe.'),
          findsNothing,
        );

        app
          ..connectionIntroductionPending = false
          ..notifyListeners();
        await tester.pumpAndSettle();
        expect(
          find.text('Vault setup completed. Keep your secret passphrase safe.'),
          findsNothing,
        );

        expect(app.pendingHomeAttention, isNull);
        expect(app.recoveryMessage, AppMessage.setupCompleted);
      },
    );

    testWidgets(
      'additional-wallet explanation Back keeps Settings and existing guidance hidden',
      (tester) async {
        await pumpLockedHome(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        final guidance = AppCopy.message(AppMessage.recoveryInterrupted);
        app
          ..recoveryMessage = AppMessage.recoveryInterrupted
          ..notifyListeners();
        await tester.pumpAndSettle();
        expect(find.text(guidance), findsNothing);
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
        expect(
          vaultControl(VaultSemanticIds.settingsAddWallet).hitTestable(),
          findsOneWidget,
        );
        await tester.tap(vaultControl(VaultSemanticIds.settingsAddWallet));
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.welcome);
        expect(app.recoveryMessage, AppMessage.recoveryInterrupted);
        expect(find.text(guidance), findsNothing);
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.shell);
        expect(app.section, AppSection.settings);
        expect(app.recoveryMessage, AppMessage.recoveryInterrupted);
        expect(find.text(guidance), findsNothing);
      },
    );

    testWidgets('initial Welcome keeps its setup interruption notice', (
      tester,
    ) async {
      final signer = _controller(ProductNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          credentialClient: appCredentialClient(),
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
      'interrupted viewing notice remains without an introductory card',
      (tester) async {
        await pumpLockedHome(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        app
          ..connectionIntroductionPending = true
          ..recoveryMessage = AppMessage.recoveryInterrupted
          ..notifyListeners();
        await tester.pumpAndSettle();

        expect(
          find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
          findsOneWidget,
        );

        app
          ..connectionIntroductionPending = false
          ..notifyListeners();
        await tester.pumpAndSettle();
        expect(
          find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
          findsOneWidget,
        );
      },
    );

    testWidgets('presents the actual account above its signing hero', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      expect(vaultControl(VaultSemanticIds.settingsEntry), findsOneWidget);
      final account = vaultControl(VaultSemanticIds.homeWalletName);
      expect(
        tester.getRect(account).bottom,
        lessThan(
          tester.getRect(find.byKey(const ValueKey('home-lock-artwork'))).top,
        ),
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
            matching: find.byIcon(VaultIcons.qrCode),
          );
          final label = find.descendant(
            of: card,
            matching: find.text('Connect Vizor Wallet'),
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
          expect(iconBounds.size, const Size.square(24));
          expect(iconBounds.bottom, lessThan(labelBounds.top));
          expect(iconBounds.center.dx, greaterThan(labelBounds.center.dx));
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
      'Home receive and request actions reach both unified scan purposes',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          // A deferred receive stays on the existing empty page. Settled
          // reveal failures instead have a single Close, covered separately.
          await pumpLockedHome(tester, deferReceive: true);
          final app = tester
              .widget<ProductShell>(find.byType(ProductShell))
              .controller;
          final receive = vaultControl(VaultSemanticIds.homeShowMyAddress);
          await tester.ensureVisible(receive);
          await tester.pumpAndSettle();
          expect(receive.hitTestable(), findsOneWidget);
          await tester.tap(receive);
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.accountReveal);
          final check = vaultControl(VaultSemanticIds.homeCheckReceiveAddress);
          expect(check.hitTestable(), findsOneWidget);
          await tester.tap(check);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 451));
          expect(app.stage, AppStage.unifiedScan);
          expect(app.unified.purpose, UnifiedScanPurpose.address);
          await app.closeUnifiedScan();
          await tester.pumpAndSettle();

          // Returning from address verification mounts a new Home owner.
          // Drive its actual action, never a callback retained from the old one.
          final scan = vaultControl(VaultSemanticIds.actionScanRequest);
          await tester.ensureVisible(scan);
          await tester.pumpAndSettle();
          expect(scan.hitTestable(), findsOneWidget);
          await tester.tap(scan);
          await _pumpLookingScanEntry(tester);
          expect(app.stage, AppStage.unifiedScan);
          expect(app.unified.purpose, UnifiedScanPurpose.any);
          expect(find.byType(ScanPermissionPage), findsOneWidget);
          expect(find.byType(HomeScreen), findsNothing);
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
      expect(
        vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
        findsOneWidget,
      );
      final account = tester.getRect(
        vaultControl(VaultSemanticIds.homeWalletName),
      );
      final hero = tester.getRect(
        find.byKey(const ValueKey('home-lock-artwork')),
      );
      expect(account.bottom, lessThanOrEqualTo(hero.top));
      expect(
        find.text('Testnet'),
        kSignerNetwork == 'testnet' ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'keeps the receive address reachable by scrolling at large text',
      (tester) async {
        await pumpLockedHome(tester, size: const Size(320, 620), textScale: 2);
        expect(homeScroll(tester).pixels, 0);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('home-lock-artwork')))
              .height,
          160,
        );
        final connect = tester.getRect(
          vaultControl(VaultSemanticIds.homeConnectWallet),
        );
        final receive = tester.getRect(
          vaultControl(VaultSemanticIds.homeShowMyAddress),
        );
        expect(receive.top, connect.bottom + 11);
        expect(receive.left, connect.left);
        expect(receive.width, connect.width);
        expect(receive.height, greaterThanOrEqualTo(48));
        expect(
          vaultControl(VaultSemanticIds.actionScanRequest),
          findsOneWidget,
        );
        expect(receive.bottom, greaterThan(620));
        await tester.scrollUntilVisible(
          vaultControl(VaultSemanticIds.homeShowMyAddress),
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
              .getRect(vaultControl(VaultSemanticIds.homeShowMyAddress))
              .bottom,
          lessThanOrEqualTo(620),
        );
        expect(find.byType(Scrollbar), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    for (final brightness in Brightness.values) {
      testWidgets(
        'keeps the flat lock and two shortcuts in ${brightness.name}',
        (tester) async {
          await pumpLockedHome(tester, brightness: brightness);
          final dial = vaultControl(VaultSemanticIds.actionScanRequest);
          expect(tester.getSize(dial).width, 243);
          expect(
            tester.getCenter(dial).dx,
            closeTo(
              tester
                  .getRect(find.byKey(const ValueKey('home-lock-artwork')))
                  .center
                  .dx,
              .01,
            ),
          );
          expect(tester.getRect(dial).top, greaterThan(200));
          final panel = tester.getRect(
            vaultControl(VaultSemanticIds.homeConnectWallet),
          );
          expect(panel.top, greaterThan(tester.getRect(dial).bottom));
          expect(panel.height, 134);
          expect(tester.takeException(), isNull);
        },
      );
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
      expect(find.byKey(const ValueKey('home-lock-artwork')), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Settings has no appearance override or image picker', (
      tester,
    ) async {
      await pumpLockedHome(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(vaultControl(VaultSemanticIds.settingsName), findsOneWidget);
    });

    testWidgets('Settings group titles are headings for screen readers', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpLockedHome(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        for (final title in [
          'Vault',
          'Security',
          'Display',
          'Experimental',
          'About',
        ]) {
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
          tester
              .getSemantics(vaultControl(VaultSemanticIds.settingsName))
              .flagsCollection
              .isHeader,
          isFalse,
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('keeps merged Settings facts and removal reachable', (
      tester,
    ) async {
      optionalProfileUnavailable = true;
      await pumpLockedHome(
        tester,
        nameStore: EditorStore()
          ..stored = AccountDisplayName.fromLocalInput('Main'),
      );
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final profile = vaultControl(VaultSemanticIds.settingsName);
      final about = vaultControl(VaultSemanticIds.settingsOfflineUpdate);
      final experimental = vaultControl(
        VaultSemanticIds.settingsOneTimeAddressVerification,
      );
      expect(profile.hitTestable(), findsOneWidget);
      expect(
        find.descendant(
          of: profile,
          matching: find.text(ShellCopy.imageUnavailableTapToRetry),
        ),
        findsOneWidget,
      );
      expect(find.text('Network'), findsNothing);
      expect(find.text('Mainnet'), findsNothing);
      expect(vaultControl(VaultSemanticIds.settingsTestnet), findsOneWidget);
      expect(
        tester.getRect(profile).bottom,
        lessThan(tester.getRect(about).top),
      );
      await tester.ensureVisible(experimental);
      expect(
        tester.widget<Semantics>(experimental).properties.toggled,
        isFalse,
      );
      expect(
        tester.widget<Semantics>(experimental).properties.label,
        'One-time address signing',
      );
      final remove = vaultControl(VaultSemanticIds.retirementEntry);
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      expect(remove.hitTestable(), findsOneWidget);
      expect(tester.getSize(remove).height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'experimental toggle is disabled while native read is pending',
      (tester) async {
        await pumpLockedHome(tester);
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final read = Completer<Object?>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          return switch (call.method) {
            'oneTimeAddressVerificationRead' => read.future,
            'appVersion' => {
              'version': 1,
              'name': 'host test',
              'build': 'd9',
              'supportedNetworkUpgrade': 'public upgrade',
            },
            _ =>
              accountDisplayNativeReply(call) ??
                  (throw MissingPluginException(call.method)),
          };
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        await tester.scrollUntilVisible(
          vaultControl(VaultSemanticIds.settingsOneTimeAddressVerification),
          200,
          scrollable: find.descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pump(const Duration(milliseconds: 220));
        final toggle = tester
            .widget<Semantics>(
              vaultControl(VaultSemanticIds.settingsOneTimeAddressVerification),
            )
            .properties;
        expect(toggle.toggled, isFalse);
        expect(toggle.onTap, isNull);

        read.complete({'version': 1, 'enabled': false});
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    for (final (method, fault, identifier, retryKey) in [
      (
        'oneTimeAddressVerification',
        'one_time_address_verification_setting_unavailable',
        VaultSemanticIds.settingsOneTimeAddressVerification,
        'one-time-address-verification-recheck',
      ),
    ]) {
      testWidgets('experimental $method recovers only on explicit recheck', (
        tester,
      ) async {
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var pending = true;
        var failEnable = true;
        final writes = <(String, bool)>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == '${method}Read' && pending) {
            throw PlatformException(code: fault);
          }
          switch (call.method) {
            case 'oneTimeAddressVerificationRead':
              return {'version': 1, 'enabled': false};
            case 'oneTimeAddressVerificationSet':
              final enabled = (call.arguments as Map)['enabled'] as bool;
              writes.add((call.method, enabled));
              pending = enabled && failEnable;
              if (pending) {
                failEnable = false;
                throw PlatformException(code: fault);
              }
              return {'version': 1, 'enabled': enabled};
          }
          return accountDisplayNativeReply(call) ??
              (throw MissingPluginException(call.method));
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await pumpLockedHome(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pumpAndSettle();

        final toggle = vaultControl(identifier);
        final retry = find.byKey(ValueKey(retryKey));
        final expected = <(String, bool)>[];
        // First repair a pending marker at launch, then a failed enable whose
        // recovery read still reports the native fault.
        for (final shouldEnable in [false, true]) {
          await Scrollable.ensureVisible(tester.element(retry), alignment: .5);
          await tester.pumpAndSettle();
          expect(writes, expected);
          expect(tester.widget<Semantics>(toggle).properties.onTap, isNull);
          await tester.tap(retry);
          await tester.pumpAndSettle();
          expected.add(('${method}Set', false));
          expect(writes, expected);
          expect(retry, findsNothing);
          expect(tester.widget<Semantics>(toggle).properties.toggled, isFalse);
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expected.add(('${method}Set', true));
          expect(writes, expected);
          expect(
            tester.widget<Semantics>(toggle).properties.toggled,
            shouldEnable,
          );
        }
        expect(retry, findsNothing);
      });
    }

    testWidgets(
      'experimental toggle stays closed after a failed read and offers a recheck',
      (tester) async {
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var reads = 0, writes = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'oneTimeAddressVerificationRead':
              // Busy, a malformed reply and a generic native failure are
              // all inconclusive. Rechecking them must never write OFF.
              return switch (++reads) {
                1 => throw PlatformException(code: 'vault_busy'),
                2 => {'version': 1, 'enabled': 0},
                3 => throw PlatformException(code: 'vault_unavailable'),
                _ => {'version': 1, 'enabled': true},
              };
            case 'oneTimeAddressVerificationSet':
              writes++;
              return {'version': 1, 'enabled': true};
            case 'appVersion':
              return {
                'version': 1,
                'name': 'host test',
                'build': 'd9',
                'supportedNetworkUpgrade': 'public upgrade',
              };
          }
          return accountDisplayNativeReply(call) ??
              (throw MissingPluginException(call.method));
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await pumpLockedHome(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        final key = vaultControl(
          VaultSemanticIds.settingsOneTimeAddressVerification,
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
          tester.widget<Semantics>(key).properties.onTap,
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
        for (final count in [2, 3, 4]) {
          await tester.tap(recheck);
          await tester.pumpAndSettle();
          expect(reads, count);
          expect(writes, 0);
        }
        expect(recheck, findsNothing);
        expect(tester.widget<Semantics>(key).properties.toggled, isTrue);
        expect(tester.widget<Semantics>(key).properties.onTap, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );
  });
  group('connection-state advisory', () {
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
            credentialClient: appCredentialClient(),
            controller: signer,
            connectionStateService: service,
            vaultService: vault,

            passphraseService: PassphraseFake(sessions: vault.sessions),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return vault;
    }

    void expectCompleteRadioLabels(WidgetTester tester) {
      for (final row in [
        ...tester.widgetList<StatusRow>(find.byType(StatusRow)),
        ...tester.widgetList<ConfirmRow>(find.byType(ConfirmRow)),
      ]) {
        expect(
          tester.getSize(find.byWidget(row)).height,
          greaterThanOrEqualTo(50),
        );
      }
    }

    testWidgets(
      'connection advice cannot hide the interrupted viewing notice',
      (tester) async {
        final warning = ConnectionObservation.fromNative({
          'version': 2,
          'locationServices': 'off',
          'support': 'observed',
          'airplaneMode': 'off',
          'wifi': 'on',
          'bluetooth': 'off',
          'usbDebugging': 'unknown',
        });
        await mount(tester, ConnectionFake()..result = warning);
        await _openHomeConnectionAdvice(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        final ignore = vaultControl(
          VaultSemanticIds.homeIgnoreConnectionWarning,
        );
        await tester.ensureVisible(ignore);
        await tester.pumpAndSettle();
        final oldIgnore = tester
            .widget<VaultTextAction>(
              vaultControlAncestor<VaultTextAction>(
                VaultSemanticIds.homeIgnoreConnectionWarning,
              ),
            )
            .onPressed!;
        final oldClose = tester
            .widget<VaultSheetContents>(find.byType(VaultSheetContents))
            .onClose!;
        expect(app.homeConnectionBlocked, isTrue);
        app
          ..recoveryMessage = AppMessage.recoveryInterrupted
          ..notifyListeners();
        await tester.pumpAndSettle();

        // The retired connection sheet cannot admit risk or pop its successor.
        oldIgnore();
        oldClose();
        await tester.pumpAndSettle();
        expect(app.homeConnectionBlocked, isTrue);
        expect(app.pendingHomeAttention, isNotNull);
        expect(ignore, findsNothing);
        expect(find.text(warning.warning!), findsNothing);
        expect(
          find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Android preparation opens individual settings without gating setup',
      (tester) async {
        final service = ConnectionFake()
          ..result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.on,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.unknown,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
        await mount(tester, service, locked: false, scale: 2);
        await _reachPreparation(tester);
        expectCompleteRadioLabels(tester);
        expectSetupObservationRows(
          tester,
          service.result,
          preparing: true,
          phonePasscodeKnown: false,
        );
        expect(
          vaultControl(VaultSemanticIds.setupConfirmBluetooth),
          findsOneWidget,
        );
        expect(
          vaultControl(VaultSemanticIds.setupConfirmLocation),
          findsOneWidget,
        );
        final settings = vaultControl('vault.connection.setting.wifi');
        await tester.ensureVisible(settings);
        await tester.pumpAndSettle();
        await tester.tap(settings);
        await tester.pumpAndSettle();
        expect(service.targets, [ConnectionSettingsTarget.wifi]);
        await _confirmAndCheck(tester);
        expect(find.text('Continue anyway'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
    for (final brightness in Brightness.values) {
      for (final observation in [
        quietConnections,
        const ConnectionObservation.unknown(ConnectionSupport.observed),
        ConnectionObservation.fromNative({
          'version': 2,
          'locationServices': 'off',
          'support': 'observed',
          'airplaneMode': 'off',
          'wifi': 'on',
          'bluetooth': 'on',
          'usbDebugging': 'on',
        }),
      ]) {
        testWidgets(
          'preparation distinguishes observed and unknown ${brightness.name}/${observation.airplaneMode.name}',
          (tester) async {
            final semantics = tester.ensureSemantics();
            try {
              await mount(
                tester,
                ConnectionFake()..result = observation,
                locked: false,
                brightness: brightness,
              );
              await _reachPreparation(tester);
              expectCompleteRadioLabels(tester);
              expectSetupObservationRows(
                tester,
                observation,
                preparing: true,
                phonePasscodeKnown: false,
              );
              expect(
                find.text('Turn off USB debugging before signing.'),
                findsNothing,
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
      'iOS preparation makes no observed radio claim and offers Control Center advice',
      (tester) async {
        final service = ConnectionFake()
          ..support = ConnectionSupport.staticOnly;
        await mount(tester, service, locked: false);
        await _reachPreparation(tester);
        expectCompleteRadioLabels(tester);
        expect(find.text('On'), findsNothing);
        expect(find.text('Off'), findsNothing);
        expect(find.byType(StatusRow), findsNothing);
        for (final id in [
          VaultSemanticIds.setupConfirmPhonePasscode,
          VaultSemanticIds.setupConfirmAirplane,
          VaultSemanticIds.setupConfirmWifi,
          VaultSemanticIds.setupConfirmBluetooth,
          VaultSemanticIds.setupConfirmLocation,
          VaultSemanticIds.setupConfirmUpdate,
          VaultSemanticIds.setupConfirmPaper,
        ]) {
          expect(vaultControl(id), findsOneWidget);
        }
        expect(vaultControl(VaultSemanticIds.actionOpenSettings), findsNothing);
        expect(service.opens, 0);
        expect(service.reads, 0);
        expect(tester.takeException(), isNull);
      },
    );
    for (final brightness in Brightness.values) {
      for (final size in [const Size(390, 844), const Size(375, 667)]) {
        testWidgets(
          'preparation keeps draft spacing and a fixed dock $size/$brightness',
          (tester) async {
            tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
            tester.view.viewPadding = const FakeViewPadding(
              top: 47,
              bottom: 34,
            );
            addTearDown(tester.view.resetPadding);
            addTearDown(tester.view.resetViewPadding);
            await mount(
              tester,
              ConnectionFake()..result = quietConnections,
              locked: false,
              size: size,
              brightness: brightness,
            );
            await _reachPreparation(tester);
            final action = vaultControl(VaultSemanticIds.setupCheckProtection);
            final before = tester.getRect(action);
            expect(before.height, greaterThanOrEqualTo(50));
            expectCompleteRadioLabels(tester);
            final scroll = find.byType(Scrollable).first;
            final heading = tester.getRect(find.text('Prepare this phone'));
            final firstLabel = find.text('Set a phone passcode');
            final firstSemantics = find.bySemanticsLabel(
              'Set a phone passcode',
            );
            expect(firstSemantics, findsOneWidget);
            expect(
              tester.getSemantics(firstSemantics).label,
              'Set a phone passcode',
            );
            expect(
              tester.getRect(firstLabel).top,
              greaterThan(heading.bottom + 24),
            );
            final paper = find.text('Have pen and paper');
            await tester.scrollUntilVisible(paper, 200, scrollable: scroll);
            await tester.pumpAndSettle();
            expect(paper.hitTestable(), findsOneWidget);
            expect(tester.getRect(action), before);
            expect(tester.takeException(), isNull);
          },
        );
      }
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
          findsNothing,
        );
        pending.complete(quietConnections);
        await tester.pumpAndSettle();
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
              'version': 2,
              'locationServices': 'off',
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
            await continueSetupLockThroughUi(tester);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Continue'));
            await tester.pumpAndSettle();
          }
          final action = home ? 'Scan request' : 'Check this phone';
          if (home) {
            await _openHomeConnectionAdvice(tester);
            final app = tester
                .widget<ProductShell>(find.byType(ProductShell))
                .controller;
            expect(app.homeConnectionBlocked, isTrue);
            expect(
              vaultControl(VaultSemanticIds.actionScanRequest),
              findsNothing,
            );
            final ignore = vaultControl(
              VaultSemanticIds.homeIgnoreConnectionWarning,
            );
            await tester.ensureVisible(ignore);
            await tester.pumpAndSettle();
            expect(ignore.hitTestable(), findsOneWidget);
            await tester.tap(ignore);
            await tester.pumpAndSettle();
            expect(app.homeConnectionBlocked, isFalse);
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
                find.bySemanticsLabel('Wi-Fi').hitTestable(),
                180,
              );
              await tester.pumpAndSettle();
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: '$scenario-settings',
                viewport: viewport,
                primaryControls: [action],
              );
            }
          }
        });
      }
    }
  });
}

Future<void> _pumpLookingScanEntry(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  // Looking brackets intentionally keep breathing after the local entry.
  await tester.pump(const Duration(milliseconds: 801));
  await tester.pump();
}

void _expectOpaqueHome(WidgetTester tester) {
  final target = vaultControl(VaultSemanticIds.actionScanRequest);
  expect(find.byType(HomeScreen), findsOneWidget);
  for (final element
      in find.ancestor(of: target, matching: find.byType(Opacity)).evaluate()) {
    expect((element.widget as Opacity).opacity, 1);
  }
  for (final element
      in find
          .ancestor(of: target, matching: find.byType(FadeTransition))
          .evaluate()) {
    expect((element.widget as FadeTransition).opacity.value, 1);
  }
}

void _homeEntryRouteTests() {
  group('Home private entry motion', () {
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
      bool deferReceive = false,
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
      final service = RecordingUnifiedScanService();
      final mounts = <String>[];
      await tester.pumpWidget(
        VaultApp(
          credentialClient: appCredentialClient(),
          controller: signer,
          accountService: RecordingAccountService()
            ..onReceiveAddressReveal = deferReceive
                ? () async => throw const NativeFailure('vault_busy')
                : null,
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
      VaultSemanticIds.homeShowMyAddress,
    ]) {
      testWidgets(
        '$action delays camera only until the scan card entry finishes',
        (tester) async {
          final fixture = await mount(
            tester,
            deferReceive: action == VaultSemanticIds.homeShowMyAddress,
          );
          final control = vaultControl(action);
          await tester.ensureVisible(control);
          await tester.pumpAndSettle();
          await tester.tap(control);
          if (action == VaultSemanticIds.homeShowMyAddress) {
            await tester.pumpAndSettle();
            await tester.tap(
              vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
            );
          }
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
          expect(tester.getTopLeft(frame), initial);
          expect(tester.getRect(find.byType(UnifiedScanScreen)), page);
          expect(fixture.mounts, isEmpty);
          fixture.app.notifyListeners();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 110));
          expect(tester.getTopLeft(frame), initial);
          expect(fixture.mounts, hasLength(1));
          expect(
            find.byKey(const ValueKey('mounted-test-camera')),
            findsOneWidget,
          );
          final opacity = tester.widget<FadeTransition>(
            find
                .ancestor(
                  of: find.byKey(const ValueKey('mounted-test-camera')),
                  matching: find.byKey(const ValueKey("scan-card-opacity")),
                )
                .first,
          );
          expect(opacity.opacity.value, 1);
          final closing = fixture.app.closeUnifiedScan();
          await tester.pump();
          await tester.pump();
          await closing;
          await tester.pump();
          expect(fixture.app.stage, AppStage.shell);
          _expectOpaqueHome(tester);
          expect(fixture.service.cancellations, hasLength(1));
        },
      );
    }

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets(
        'only unobscured Android Home backgrounds on Back $platform',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final messenger = tester.binding.defaultBinaryMessenger;
          const channel = PlatformHomePresentationClient.channel;
          final requests = <Object?>[];
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'backgroundHome') {
              requests.add(call.arguments);
            }
            return {
              'version': 1,
              if (call.method == 'prepare') 'gyroscope': false,
            };
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          final fixture = await mount(tester);
          tester.view.viewInsets = const FakeViewPadding(bottom: 240);
          addTearDown(tester.view.resetViewInsets);
          await tester.pumpAndSettle();
          await tester.binding.handlePopRoute();
          await tester.pump();
          expect(requests, isEmpty);
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
          unawaited(
            showDialog<void>(
              context: tester.element(find.byType(HomeContent)),
              builder: (_) => const AlertDialog(title: Text('Modal')),
            ),
          );
          await tester.pumpAndSettle();
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.text('Modal'), findsNothing);
          expect(requests, isEmpty);
          await tester.binding.handlePopRoute();
          await tester.pump();
          await tester.pumpAndSettle();
          expect(requests, [
            if (platform == TargetPlatform.android) {'version': 1},
          ]);
          if (platform == TargetPlatform.android) {
            await messenger.handlePlatformMessage(
              SystemChannels.backGesture.name,
              const StandardMethodCodec().encodeMethodCall(
                const MethodCall('commitBackGesture'),
              ),
              null,
            );
            await tester.pump();
            await tester.pumpAndSettle();
            expect(requests, hasLength(2));
          }
          expect(fixture.app.stage, AppStage.shell);
        },
      );
    }

    for (final input in [
      'close',
      'iOS edge',
      'Android Back',
      'Android predictive',
    ]) {
      testWidgets(
        '$input respects platform scan cancellation and closes exactly once',
        (tester) async {
          debugDefaultTargetPlatformOverride = input == 'iOS edge'
              ? TargetPlatform.iOS
              : TargetPlatform.android;
          try {
            final fixture = await mount(tester);
            await fixture.app.openUnifiedScan();
            await _pumpLookingScanEntry(tester);
            expect(fixture.service.starts, hasLength(1));
            expect(fixture.mounts, hasLength(1));
            switch (input) {
              case 'close':
                await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
              case 'iOS edge':
                await tester.dragFrom(
                  const Offset(6, 300),
                  const Offset(180, 0),
                );
              case 'Android Back':
                await tester.binding.handlePopRoute();
              case 'Android predictive':
                await tester.binding.defaultBinaryMessenger
                    .handlePlatformMessage(
                      SystemChannels.backGesture.name,
                      const StandardMethodCodec().encodeMethodCall(
                        const MethodCall('commitBackGesture'),
                      ),
                      null,
                    );
            }
            if (input == 'iOS edge') {
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 300));
              expect(fixture.app.stage, AppStage.unifiedScan);
              expect(fixture.service.cancellations, isEmpty);
              expect(fixture.mounts, hasLength(1));
              await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
            }
            for (var tick = 0; tick < 8; tick++) {
              await tester.pump();
            }
            await tester.pump(const Duration(milliseconds: 201));
            for (var tick = 0; tick < 4; tick++) {
              await tester.pump();
            }
            expect(fixture.service.cancellations, hasLength(1));
            expect(fixture.app.stage, AppStage.shell);
            expect(find.byType(UnifiedScanScreen), findsNothing);
            _expectOpaqueHome(tester);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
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
      final target = vaultControl(VaultSemanticIds.accountExportApprove);
      final start = tester.getTopLeft(target);
      expect(find.byType(QrFramePlayer), findsNothing);
      expect(fixture.app.accountDisplay, isNull);
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.getTopLeft(target), start);
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.getTopLeft(target), start);
      expect(fixture.mounts, isEmpty);
    });

    testWidgets(
      'quick X before 220 ms closes the admitted owner without mounting a camera',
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
      'camera permission already showing replaces My address only once',
      (tester) async {
        final permission = Completer<bool>();
        final camera = RequestCamera()..onPermission = () => permission.future;
        final fixture = await mount(tester, camera: camera, deferReceive: true);
        fixture.app.openReceiveAddress();
        await tester.pumpAndSettle();
        await tester.tap(
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ScanPermissionPage), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);
        permission.complete(true);
        await tester.pump();
        await tester.pump();
        expect(fixture.app.stage, AppStage.unifiedScan);
        expect(fixture.mounts, hasLength(1));
        expect(
          vaultControl(VaultSemanticIds.screenReceiveAddress),
          findsNothing,
        );
        expect(
          tester
              .widget<FadeTransition>(
                find.byKey(const ValueKey('scan-card-opacity')),
              )
              .opacity
              .value,
          1,
        );
        final closing = fixture.app.closeUnifiedScan();
        await tester.pumpAndSettle();
        await closing;
      },
    );

    testWidgets(
      'pending permission keeps one fullscreen form and cancels without a camera view',
      (tester) async {
        final permission = Completer<bool>();
        final camera = RequestCamera()..onPermission = () => permission.future;
        final fixture = await mount(tester, camera: camera);
        final opening = fixture.app.openUnifiedScan();
        await tester.pump();
        final form = find.byType(ScanPermissionPage);
        expect(form, findsOneWidget);
        final rect = tester.getRect(form);
        expect(
          find.byKey(const ValueKey('scan-entry-camera-placeholder')),
          findsNothing,
        );
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.getRect(form), rect);
        expect(camera.permissions, 1);
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(fixture.app.unified.phase, UnifiedScanPhase.permission);
        expect(form, findsOneWidget);
        expect(fixture.service.starts, isEmpty);
        await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
        await tester.pump();
        permission.complete(true);
        await opening;
        await tester.pumpAndSettle();
        expect(fixture.app.stage, AppStage.shell);
        expect(fixture.service.starts, isEmpty);
        expect(fixture.mounts, isEmpty);
      },
    );

    testWidgets(
      'reduced motion mounts once on an immediately opaque stationary card',
      (tester) async {
        final fixture = await mount(tester, reduced: true);
        await fixture.app.openUnifiedScan();
        await tester.pump();
        await tester.pump();
        final card = find.byKey(const ValueKey('scan-modal-card'));
        final rectangle = tester.getRect(card);
        expect(fixture.mounts, hasLength(1));
        expect(
          find.byKey(const ValueKey('scan-entry-camera-placeholder')),
          findsNothing,
        );
        expect(
          tester
              .widget<FadeTransition>(
                find.byKey(const ValueKey('scan-card-opacity')),
              )
              .opacity
              .value,
          1,
        );
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.getRect(card), rectangle);
        expect(fixture.mounts, hasLength(1));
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
