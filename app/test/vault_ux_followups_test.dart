import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/native_support_diagnostic.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_components.dart' show VaultCloseButton;
import 'package:vault/ui/vault_problem_details.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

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

final class _AccountNameStore implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async => null;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

final class _Camera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

final class _FailingApplicationSettings implements ApplicationSettingsService {
  var calls = 0;

  @override
  Future<void> open() async {
    calls++;
    throw const NativeFailure('application_settings_unavailable');
  }
}

final class _CaptureNetwork implements NetworkService {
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
            .widget<VaultButton>(
              vaultControlAncestor<VaultButton>(VaultSemanticIds.settingsEntry),
            )
            .kind,
        VaultButtonKind.primary,
      );
      expect(
        tester
            .widget<VaultButton>(
              vaultControlAncestor<VaultButton>(
                VaultSemanticIds.actionCloseRequest,
              ),
            )
            .kind,
        VaultButtonKind.secondary,
      );
      await capture('request-wrong-network', [
        'Open Vault Settings',
        'Close request',
      ]);
      await tester.tap(vaultControl(VaultSemanticIds.actionCloseRequest));
      await tester.pumpAndSettle();

      shared.onStart = (_) async =>
          throw const NativeFailure('camera_permission');
      await app.openRequestReview();
      await tester.pumpAndSettle();
      expect(find.text('Camera access needed'), findsOneWidget);
      await capture('request-camera-permission', [
        'Open Settings',
        'Close request',
      ]);
      await tester.tap(vaultControl(VaultSemanticIds.actionOpenSettings));
      await tester.pumpAndSettle();

      expect(applicationSettings.calls, 1);
      expect(app.stage, AppStage.shell);
      expect(find.text('Account 0'), findsOneWidget);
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
      Map<String, Object?>? protectionHitTarget;
      Future<void> capture(String name, List<String> controls) async {
        await tester.pump();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'ux-followup-$name',
          viewport: viewport,
          primaryControls: controls,
          devicePixelRatio: 3,
          evidence: {'protectionRowHitTarget': ?protectionHitTarget},
        );
      }

      // Exercise an Immediate response through the production decoder/controller.
      await app.requests.start();
      final id = shared.starts.single;
      shared.emitScanReady(id, remainingMs: 120000);
      await tester.pump();
      shared.emitReview(id, remainingMs: 120000);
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
      expect(find.text('Account 0'), findsOneWidget);
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.actionScanRequest),
      );
      await tester.pumpAndSettle();
      expect(find.text('Scan request').hitTestable(), findsOneWidget);
      expect(
        tester.getRect(vaultControl(VaultSemanticIds.actionScanRequest)).bottom,
        lessThanOrEqualTo(viewport.size.height),
      );
      expect(find.textContaining('this payment again'), findsNothing);
      await capture('migration-home', ['Scan request']);

      app.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      await capture('settings', ['Name']);
      await tester.scrollUntilVisible(find.text('Version'), 180);
      expect(find.text('Version'), findsOneWidget);
      expect(find.text('0.1.0 (build 1)'), findsNothing);
      await capture('settings-about', ['Version']);
      await tester.scrollUntilVisible(find.text('View recovery words'), -180);
      expect(find.text('Recovery backup'), findsNothing);
      expect(find.text('View recovery words'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Remove this wallet'), 180);
      expect(find.text('Remove this wallet'), findsOneWidget);
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.settingsProtection),
        -180,
      );
      await Scrollable.ensureVisible(
        tester.element(vaultControl(VaultSemanticIds.settingsProtection)),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      final protectionRow = vaultControlAncestor<VaultListRow>(
        VaultSemanticIds.settingsProtection,
      );
      expect(protectionRow.hitTestable(), findsOneWidget);
      final rowRect = tester.getRect(protectionRow);
      final headerBottom = tester.getBottomLeft(find.byType(AppBar)).dy;
      expect(rowRect.top, greaterThanOrEqualTo(headerBottom));
      expect(rowRect.bottom, lessThanOrEqualTo(viewport.size.height));
      protectionHitTarget = {
        'rowTop': rowRect.top,
        'rowBottom': rowRect.bottom,
        'appBarBottom': headerBottom,
        'viewportHeight': viewport.size.height,
        'hitTestable': true,
      };
      await tester.tap(protectionRow.hitTestable());
      await tester.pumpAndSettle();
      await capture('protection', ['Protection details']);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      final originalNetwork = signerNetworkState.network;
      final networkToggle = find.byKey(const ValueKey('network-row'));
      await tester.scrollUntilVisible(networkToggle, 160);
      await Scrollable.ensureVisible(
        tester.element(networkToggle),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      expect(networkToggle.hitTestable(), findsOneWidget);
      await tester.tap(networkToggle.hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ValueKey(
            originalNetwork == 1
                ? 'network-testnet-option'
                : 'network-mainnet-option',
          ),
        ),
      );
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
      expect(find.bySemanticsLabel('Keep wallet'), findsOneWidget);
      await capture('removal-idle', ['Slide to remove']);
      final receipt = Completer<RetirementStatus>();
      retirement.onLaunch = (_) => receipt.future;
      retirement.onCancel = (_) async => RetirementStatus.absent;
      final attempt = app.launchRetirement();
      await tester.pump();
      expect(app.retirementBusy, isTrue);
      expect(find.text('Removing wallet…'), findsOneWidget);
      expect(find.text('Remove this wallet?'), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
      expect(
        vaultControlAncestor<VaultCloseButton>(VaultSemanticIds.actionClose),
        findsOneWidget,
      );
      expect(find.text('Keep wallet'), findsNothing);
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
      expect(find.text('Keep wallet'), findsNothing);
      retirement.onCancel = (_) =>
          Future.error(const NativeFailure('vault_storage'));
      await app.checkRetirementAgain();
      await tester.pumpAndSettle();
      expect(app.retirementBusy, isFalse);
      expect(app.canCheckRetirement, isFalse);
      expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
      expect(find.text('Keep wallet'), findsNothing);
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
                VaultProblemKind.authenticationRequired,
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
                VaultProblemKind.authenticationRequired,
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
        home: Scaffold(body: SettingsScreen(controller: app)),
      ),
    );
    await tester.pumpAndSettle();
    expect(app.hasLockedVault, isFalse);
    final network = tester.widget<VaultListRow>(
      find.byKey(const ValueKey('network-row')),
    );
    expect(network.onTap, isNull);
    expect(find.text('Create or restore your wallet first.'), findsOneWidget);
    expect(find.text('Recovery backup'), findsNothing);
    expect(find.text('View recovery words'), findsNothing);
    expect(find.text('My recovery words may be exposed'), findsNothing);
  });
}
