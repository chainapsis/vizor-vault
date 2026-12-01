import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart'
    as foundation;
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultCloseButton;
import 'package:vizor_vault/app/storage/vault_problem_details.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/retirement_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/passphrase_fakes.dart';

const _round4CaptureViewports = <CaptureViewport>[
  (
    name: '375x812-light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375x812-dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320x568-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320x568-200-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final class _AccountNameStore implements AccountDisplayNameClient {
  @override
  Future<AccountDisplayName?> load() async => null;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

final class _Camera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

final class _FailingApplicationSettings implements ApplicationSettingsClient {
  var calls = 0;

  @override
  Future<void> open() async {
    calls++;
    throw const NativeFailure('application_settings_unavailable');
  }
}

final class _CaptureNetwork implements SignerNetworkClient {
  @override
  Future<RuntimeNetworkState> refresh() async => RuntimeNetworkState(
    network: signerNetworkState.network,
    epoch: signerNetworkState.epoch + 1,
  );

  @override
  Future<RuntimeNetworkState> switchTo(int target, {String? session}) async =>
      throw const NativeFailure('vault_expired');
}

Map<String, dynamic> _migrationReview() {
  Object? nativeValue(Object? value) {
    if (value is List &&
        value.isNotEmpty &&
        value.every((item) => item is int)) {
      return value
          .cast<int>()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
    }
    if (value is List) return value.map(nativeValue).toList();
    if (value is Map) {
      return {
        for (final entry in value.entries)
          switch (entry.key) {
            'receiver' => 'receiver_hex',
            'memo' => 'memo_hex',
            final key => key,
          }: nativeValue(
            entry.value,
          ),
      };
    }
    return value;
  }

  return {
    for (final entry in spendReviewFields('migration').entries)
      entry.key: nativeValue(entry.value),
    'scope': {'kind': 'single'},
    'review_hash': List.filled(64, 'a').join(),
  };
}

void main() {
  setUpAll(loadCaptureFonts);

  for (final viewport in _round4CaptureViewports) {
    testWidgets('request recovery follow-ups ${viewport.name}', (tester) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final boundary = GlobalKey();
      final native = CustodyObservationNative();
      final signer = VaultController(native);
      final shared = RecordingSharedSpendService();
      shared.onStart = (_) async =>
          throw const NativeFailure('network_mismatch');
      shared.installChannel();
      final applicationSettings = _FailingApplicationSettings();
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        sharedSpendService: shared,
        requestCameraService: _Camera(),
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await shared.dispose();
      });
      await app.refreshInventory();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: ProductShell(
              controller: app,
              applicationSettingsService: applicationSettings,
              cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> capture(String scenario, List<String> controls) =>
          captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'ux-followup-$scenario',
            viewport: viewport,
            primaryControls: controls,
            devicePixelRatio: 3,
            evidence: const {
              'renderPath': 'ProductShell request recovery and Home feedback',
              'nativeUiClaimed': false,
            },
          );

      await app.openRequestReview();
      await tester.pumpAndSettle();
      expect(find.text('Wrong network'), findsOneWidget);
      expect(
        tester
            .widget<foundation.VaultButton>(
              vaultControlAncestor<foundation.VaultButton>(
                VaultSemanticIds.settingsEntry,
              ),
            )
            .kind,
        foundation.VaultButtonKind.primary,
      );
      expect(
        tester
            .widget<foundation.VaultButton>(
              vaultControlAncestor<foundation.VaultButton>(
                VaultSemanticIds.actionCloseRequest,
              ),
            )
            .kind,
        foundation.VaultButtonKind.plain,
      );
      await capture('request-wrong-network', [
        ScreenCopy.refusalOpenSettings,
        ScreenCopy.backToHome,
      ]);
      await tester.tap(vaultControl(VaultSemanticIds.actionCloseRequest));
      await tester.pumpAndSettle();

      shared.onStart = (_) async =>
          throw const NativeFailure('camera_permission');
      await app.openRequestReview();
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.allowCameraToScan), findsOneWidget);
      await capture('request-camera-permission', [
        'Open Settings',
        'Back to home',
      ]);
      final support = vaultControl(VaultSemanticIds.reviewSupportDetails);
      expect(support, findsOneWidget);
      expect(
        find.text(ScreenCopy.failureCode('camera_permission')),
        findsNothing,
      );
      await tester.ensureVisible(support);
      await tester.tap(support);
      await tester.pumpAndSettle();
      expect(
        find.text(ScreenCopy.failureCode('camera_permission')),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      final settings = vaultControl(VaultSemanticIds.actionOpenSettings);
      await tester.ensureVisible(settings);
      expect(settings.hitTestable(), findsOneWidget);
      await tester.tap(settings);
      await tester.pumpAndSettle();

      expect(applicationSettings.calls, 1);
      expect(app.stage, AppStage.shell);
      expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
      expect(
        find.text(
          AppCopy.message(AppController.applicationSettingsFailureMessage),
        ),
        findsOneWidget,
      );
      await capture('application-settings-failed-home', ['Scan request']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Vault UX follow-ups ${viewport.name}', (tester) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final boundary = GlobalKey();
      final native = CustodyObservationNative();
      final signer = VaultController(native);
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final retirement = RecordingRetirementService();
      final shared = RecordingSharedSpendService(review: _migrationReview())
        ..installChannel();
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        vaultService: vault,
        retirementService: retirement,
        networkService: _CaptureNetwork(),
        sharedSpendService: shared,
        requestCameraService: _Camera(),
        waitForHiddenFrame: () async {},
        accountDisplayNameStore: _AccountNameStore(),
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await shared.dispose();
      });
      await app.refreshInventory();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: ListenableBuilder(
              listenable: app,
              builder: (_, _) => ProductShell(controller: app),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> capture(String name, List<String> controls) async {
        await tester.pump();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'ux-followup-$name',
          viewport: viewport,
          primaryControls: controls,
          devicePixelRatio: 3,
        );
      }

      // Exercise an Immediate response through the production decoder/controller.
      await app.requests.start();
      final id = shared.starts.single;
      shared.emitScanReady(id, remainingMs: 120000);
      await tester.pump();
      await shared.emitReview(id, remainingMs: 120000);
      await tester.pump();
      expect(app.requests.phase, RequestPhase.reviewing);
      await tester.runAsync(app.requests.approve);
      await tester.runAsync(app.requests.close);
      await tester.pumpAndSettle();
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      expect(
        controllerMessageText(
          SharedRequestController.unconfirmedResponseMessage,
        ),
        'Check your wallet app before signing this transaction again.',
      );
      expect(
        find.text(
          'Check your wallet app before signing this transaction again.',
        ),
        findsOneWidget,
      );
      expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
      final scan = vaultControl(VaultSemanticIds.actionScanRequest);
      expect(scan.hitTestable(), findsNothing);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.textContaining('this payment again'), findsNothing);
      await capture('migration-home', ['Close']);
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(app.pendingHomeAttention, isNull);
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      await tester.ensureVisible(scan);
      await tester.pumpAndSettle();
      expect(scan.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(scan).bottom,
        lessThanOrEqualTo(viewport.size.height),
      );

      app.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      await capture('settings', ['Name and picture']);
      final guide = vaultControl(VaultSemanticIds.settingsOfflineUpdate);
      await tester.ensureVisible(guide);
      await tester.pumpAndSettle();
      expect(guide.hitTestable(), findsOneWidget);
      expect(find.text('0.1.0 (build 1)'), findsNothing);
      await capture('settings-about', ['About & update guide']);
      final phrase = vaultControl(VaultSemanticIds.phraseEntry);
      await tester.ensureVisible(phrase);
      await tester.pumpAndSettle();
      expect(phrase.hitTestable(), findsOneWidget);
      expect(find.text('Secret passphrase'), findsNothing);
      final remove = vaultControl(VaultSemanticIds.retirementEntry);
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      expect(remove.hitTestable(), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.settingsProtection), findsOneWidget);
      final originalNetwork = signerNetworkState.network;
      final networkToggle = vaultControl(
        originalNetwork == 1
            ? VaultSemanticIds.settingsNetworkTestnetOption
            : VaultSemanticIds.settingsNetworkMainnet,
      );
      await tester.ensureVisible(networkToggle);
      await tester.pumpAndSettle();
      expect(networkToggle.hitTestable(), findsOneWidget);
      await tester.tap(networkToggle);
      await tester.pumpAndSettle();
      expect(app.networkFailure, isNotNull);
      await Scrollable.ensureVisible(
        tester.element(find.text('Details for support')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Details for support').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Network switch'), findsOneWidget);
      await capture('network-switch-details', ['Network switch']);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(signerNetworkState.network, originalNetwork);
      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await tester.pumpAndSettle();
      app.openRetirement();
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Keep vault'), findsOneWidget);
      await capture('removal-idle', ['Slide to remove']);
      final receipt = Completer<RetirementStatus>();
      retirement.onLaunch = (_) => receipt.future;
      retirement.onCancel = (_) async => RetirementStatus.absent;
      final attempt = app.launchRetirement();
      await tester.pump();
      expect(app.retirementBusy, isTrue);
      expect(find.text('Removing wallet…'), findsOneWidget);
      expect(find.text('Remove this vault?'), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
      expect(
        vaultControlAncestor<VaultCloseButton>(VaultSemanticIds.actionClose),
        findsOneWidget,
      );
      expect(find.text('Keep vault'), findsNothing);
      await capture('removal-busy', ['Close']);
      // No exact native receipt means deletion remains unconfirmed.
      receipt.completeError(const NativeFailure('retirement_unconfirmed'));
      await attempt;
      await tester.pumpAndSettle();
      expect(app.canCheckRetirement, isTrue);
      expect(find.text('Check wallet removal'), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
      final check = vaultControlAncestor<VaultButton>(
        VaultSemanticIds.retirementRecheck,
      );
      await tester.scrollUntilVisible(check, 180);
      await tester.ensureVisible(check);
      final button = tester.widget<VaultButton>(check);
      expect(button.onPressed, app.checkRetirementAgain);
      expect(
        button.kind,
        VaultButtonKind.secondary,
        reason: 'Use the shared neutral secondary style',
      );
      await capture('removal-unconfirmed', ['Close', 'Check removal again']);
      await app.checkRetirementAgain();
      await tester.pumpAndSettle();
      expect(app.canCheckRetirement, isTrue);
      expect(app.inventory?.state, VaultState.locked);
      expect(app.canLaunchRetirement, isFalse);
      expect(find.text('Keep vault'), findsNothing);
      retirement.onCancel = (_) =>
          Future.error(const NativeFailure('vault_storage'));
      await app.checkRetirementAgain();
      await tester.pumpAndSettle();
      expect(app.retirementBusy, isFalse);
      expect(app.canCheckRetirement, isFalse);
      expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
      expect(find.text('Keep vault'), findsNothing);
      await capture('removal-cleanup-uncertain', ['Close']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('storage support details ${viewport.name}', (tester) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final boundary = GlobalKey();
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService()
        ..onInventory = () async => VaultInventory.fromNative({
          'version': 1,
          'state': 'inconsistent',
          'recoveryEligible': false,
          'inspectionCode': 'IOS-A04',
        });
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
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: ListenableBuilder(
              listenable: app,
              builder: (_, _) => ProductShell(controller: app),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        app.storageProblem.inspectionCode,
        VaultInspectionCode.iosAccessibilityMismatch,
      );
      expect(app.storageProblem.description, isNot(contains('IOS-')));
      expect(find.textContaining('IOS-A04'), findsNothing);
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.reviewSupportDetails),
        180,
      );
      await Scrollable.ensureVisible(
        tester.element(vaultControl(VaultSemanticIds.reviewSupportDetails)),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'ux-followup-storage',
        viewport: viewport,
        primaryControls: ['Check again', 'Details for support'],
        devicePixelRatio: 3,
      );
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(find.text('Code: IOS-A04'), findsOneWidget);
      await tester.ensureVisible(find.text('Code: IOS-A04'));
      await tester.pumpAndSettle();
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'ux-followup-storage-support',
        viewport: viewport,
        primaryControls: ['Details for support'],
        devicePixelRatio: 3,
      );
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      app.openRecoveryGuide(topic: RecoveryTopic.deviceFault);
      await tester.pumpAndSettle();
      expect(find.textContaining('IOS-A04'), findsNothing);
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.reviewSupportDetails),
        220,
      );
      await Scrollable.ensureVisible(
        tester.element(vaultControl(VaultSemanticIds.reviewSupportDetails)),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        vaultControl(VaultSemanticIds.reviewSupportDetails).hitTestable(),
      );
      await tester.pumpAndSettle();
      expect(find.text('Code: IOS-A04'), findsOneWidget);
      await tester.ensureVisible(find.text('Code: IOS-A04'));
      await tester.pumpAndSettle();
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'ux-followup-recovery-support',
        viewport: viewport,
        primaryControls: ['Details for support'],
        devicePixelRatio: 3,
      );
      await app.closeRecoveryGuide();
    });
  }

  testWidgets('Home labels an unconfirmed voting response as a signature', (
    tester,
  ) async {
    final signer = VaultController(CustodyObservationNative());
    late final RecordingSharedSpendService shared;
    shared = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => shared.votingRoundReview(id),
    )..installChannel();
    final app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      sharedSpendService: shared,
      requestCameraService: _Camera(),
      waitForHiddenFrame: () async {},
      accountDisplayNameStore: _AccountNameStore(),
    );
    addTearDown(() async {
      app.dispose();
      signer.dispose();
      await shared.dispose();
    });

    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ListenableBuilder(
          listenable: app,
          builder: (_, _) => ProductShell(controller: app),
        ),
      ),
    );
    await app.requests.start();
    final id = shared.starts.single;
    shared.emitScanReady(id, remainingMs: 120000);
    await tester.pump();
    expect(app.requests.phase, RequestPhase.reviewing);

    await tester.runAsync(app.requests.approve);
    await tester.runAsync(app.requests.hideResponse);
    await tester.pumpAndSettle();

    expect(app.requests.hasUnconfirmedResponse, isTrue);
    expect(
      find.text(
        controllerMessageText(
          SharedRequestController.unconfirmedVotingSignatureMessage,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        controllerMessageText(
          SharedRequestController.unconfirmedResponseMessage,
        ),
      ),
      findsNothing,
    );
    await tester.runAsync(() => app.requests.close(terminal: true));
  });

  testWidgets('channel inspection codes are collapsed support details', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: VaultProblemDetails(
              problem: VaultProblem.observation(
                VaultProblemKind.unavailable,
                inspectionCode: VaultInspectionCode.channelBusy,
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('APP-I01'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Code:')), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(find.text('Code: APP-I01'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('full support details fit narrow large text and stay collapsed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final primary = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'protected-attributes',
      'reason': 'viewing-internal',
    });
    final downstream = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'protected-attributes',
      'reason': 'viewing-internal',
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VaultProblemDetails(
              problem: VaultProblem.observation(
                VaultProblemKind.unavailable,
                inspectionCode: VaultInspectionCode.channelUnavailable,
                primaryPhraseCode: 'vault_custody_corrupt',
                primaryPhraseDiagnostic: primary,
                inventoryDiagnostic: downstream,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('vault_custody_corrupt'), findsNothing);
    expect(find.textContaining('protected-attributes'), findsNothing);
    expect(find.textContaining('APP-I05'), findsNothing);

    await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
    await tester.pumpAndSettle();
    expect(find.text('Code: vault_custody_corrupt'), findsOneWidget);
    expect(
      find.text('Phrase diagnostic: protected-attributes / viewing-internal'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Storage inspection diagnostic: protected-attributes / '
        'viewing-internal',
      ),
      findsOneWidget,
    );
    expect(find.text('Code: APP-I05'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'authenticated entry diagnostic stays inside collapsed support details',
    (tester) async {
      final diagnostic = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'protected-read',
        'reason': 'auth-failed',
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VaultProblemDetails(
              problem: VaultProblem.observation(
                VaultProblemKind.unavailable,
                entryInspectionCode: 'vault_denied',
                entryInspectionDiagnostic: diagnostic,
              ),
            ),
          ),
        ),
      );
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.textContaining('vault_denied'), findsNothing);
      expect(find.textContaining('protected-read'), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(find.text('Code: vault_denied'), findsOneWidget);
      expect(
        find.text('Vault inspection diagnostic: protected-read / auth-failed'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'authenticated entry code alone enables collapsed support details',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: VaultProblemDetails(
              problem: VaultProblem.observation(
                VaultProblemKind.unavailable,
                entryInspectionCode: 'IOS-K03',
              ),
            ),
          ),
        ),
      );
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.textContaining('IOS-K03'), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(find.text('Code: IOS-K03'), findsOneWidget);
    },
  );

  testWidgets('empty preview Settings has no recovery-word action', (
    tester,
  ) async {
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: MemoryVaultService(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: SettingsScreen(controller: app)),
      ),
    );
    await tester.pumpAndSettle();
    expect(app.hasLockedVault, isFalse);
    for (final id in [
      VaultSemanticIds.settingsNetworkMainnet,
      VaultSemanticIds.settingsNetworkTestnetOption,
    ]) {
      expect(
        tester.widget<Semantics>(vaultControl(id)).properties.enabled,
        isFalse,
      );
    }
    expect(
      tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.phraseEntry))
          .properties
          .enabled,
      isFalse,
    );
    expect(find.text('Secret passphrase'), findsNothing);
    expect(find.text('View secret passphrase'), findsNothing);
    expect(find.text('My recovery words may be exposed'), findsNothing);
  });
}
