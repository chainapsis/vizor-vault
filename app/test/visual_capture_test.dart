import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_service.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/signing_response_display.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/hold_to_approve.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/request_screen.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'account_service_test.dart' show fixture;
import 'support/passphrase_fakes.dart';

typedef _ProductRig = ({
  AppController app,
  SealController signer,
  RecordingAccountService accounts,
  RecordingAddressService addresses,
});

Future<_ProductRig> _productRig(String scenario) async {
  final signer = SealController(CustodyObservationNative());
  final accounts = RecordingAccountService();
  final addresses = RecordingAddressService();
  accounts.onReveal = () async => AccountDisplay.fromNative(fixture());
  final empty = const {'protection', 'create', 'restore'}.contains(scenario);
  final vault = MemoryVaultService(
    state: scenario == 'storage-fault'
        ? VaultState.inconsistent
        : empty
        ? VaultState.empty
        : VaultState.locked,
    profile: empty || scenario == 'storage-fault'
        ? null
        : RecoveryProfile.androidStrongBox.wireId,
  );
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(),
    vaultService: vault,
    accountService: accounts,
    addressService: addresses,
    requestCameraService: RequestCamera(),
    addressCameraService: RequestCamera(),
    initialStage: scenario == 'storage-fault'
        ? AppStage.loading
        : empty
        ? AppStage.protection
        : AppStage.shell,
  );
  await app.refreshInventory();
  if (scenario != 'protection' && scenario != 'storage-fault') {
    await app.runCapabilityProbe();
  }
  switch (scenario) {
    case 'account-consent':
      app.openAccountReveal();
    case 'account-reveal':
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      await app.revealAccount();
    case 'receive-verified':
      app.openAddressCheck();
      await app.addresses.start();
      app.addresses.acceptCameraResult(
        app.addresses.operationId!,
        app.addresses.scanHandle!,
        {
          'ok': true,
          'handle': app.addresses.scanHandle!,
          'status': 'addressAccepted',
        },
      );
    case 'security':
      app.selectSection(AppSection.settings);
    case 'settings':
      app.selectSection(AppSection.settings);
    case 'removal':
      app.openRetirement();
  }
  return (app: app, signer: signer, accounts: accounts, addresses: addresses);
}

void _disposeProductRig(_ProductRig rig) {
  rig.app.dispose();
  rig.signer.dispose();
}

Widget _captureShell(
  GlobalKey boundary,
  CaptureViewport viewport,
  Widget child,
) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(viewport.brightness),
    builder: (context, content) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(viewport.textScale)),
      child: content!,
    ),
    home: child,
  ),
);

Finder _text(String value) => find.text(value, skipOffstage: false);

const _accountPublicAddressDisclosure =
    'Your wallet app can see payments, amounts and messages, and create and track public receiving addresses and refunds for this account. Signing keys stay on this phone.';

Future<void> _renderStableFrame(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _makeVisible(
  WidgetTester tester,
  String label, {
  double delta = 220,
}) async {
  final finder = _text(label);
  if (find.text(label).hitTestable().evaluate().isNotEmpty) {
    return;
  }
  for (var page = 0; page < 12 && finder.evaluate().isEmpty; page++) {
    final scrollable = find.byType(Scrollable);
    if (scrollable.evaluate().isEmpty) break;
    await tester.drag(scrollable.first, Offset(0, -300));
    await _renderStableFrame(tester);
  }
  if (finder.evaluate().isEmpty) return;
  final scrollable = find.ancestor(
    of: finder.first,
    matching: find.byType(Scrollable),
  );
  expect(
    scrollable,
    findsWidgets,
    reason: 'A hidden control must remain in flow',
  );
  await tester.scrollUntilVisible(
    finder.first,
    delta,
    scrollable: scrollable.first,
  );
  await _renderStableFrame(tester);
}

void _expectActionPlacement(WidgetTester tester, List<String> labels) {
  for (final label in labels) {
    final finder = _text(label);
    expect(finder, findsWidgets, reason: label);
    final dock = find.ancestor(
      of: finder.first,
      matching: find.byType(HazeActionDock),
    );
    expect(
      isInScrollableFlow(tester, finder.first),
      dock.evaluate().isEmpty,
      reason: label,
    );
    if (dock.evaluate().isNotEmpty) {
      expect(finder.first.hitTestable(), findsOneWidget, reason: label);
      expect(
        tester.getRect(finder.first).center.dy,
        greaterThan(tester.view.physicalSize.height * .7),
        reason: label,
      );
    }
  }
}

Map<String, String> _controlPlacements(
  WidgetTester tester,
  List<String> labels,
) => {
  for (final label in labels)
    label: _text(label).evaluate().isEmpty
        ? 'missing'
        : isInScrollableFlow(tester, _text(label).first)
        ? 'flow'
        : 'dock',
};

Future<void> _prepareRequest(
  WidgetTester tester,
  RequestController controller,
  RecordingReviewScanService service,
  String scenario,
) async {
  await controller.start();
  if (scenario == 'ordinary-scan') return;
  final id = controller.operationId!;
  final handle = controller.scanHandle!;
  controller.acceptCameraResult(id, handle, requestReviewFixture(handle));
  if (scenario.startsWith('ordinary-review') ||
      scenario == 'ordinary-authorizing') {
    return;
  }
  if (scenario == 'ordinary-auth-denied') {
    service.onApprove = (_, _) =>
        Future.error(const NativeFailure('vault_denied'));
    final approval = controller.approve();
    await tester.pump();
    await approval;
    return;
  }
  await controller.approve();
  if (scenario == 'ordinary-response') return;
  final acknowledgement = controller.acknowledgeResponse();
  await tester.pump();
  await acknowledgement;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  const requestScenarios = {
    'ordinary-scan': ['Cancel scan'],
    'ordinary-review': ['Hold to sign'],
    'ordinary-review-hold': ['Release to cancel'],
    'ordinary-authorizing': <String>[],
    'ordinary-auth-denied': ['Start scan'],
    'ordinary-response': ['My wallet scanned it', 'Discard response'],
    'ordinary-finished': ['Back to home'],
  };
  for (final viewport in captureViewports) {
    for (final entry in requestScenarios.entries) {
      if (entry.key == 'ordinary-review-hold' &&
          !const {'390-dark', '390-light'}.contains(viewport.name)) {
        continue;
      }
      if (entry.key == 'ordinary-authorizing' && viewport.name != '390-dark') {
        continue;
      }
      testWidgets('capture actual ${entry.key} at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final service = RecordingReviewScanService();
        final controller = RequestController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: Future<void>.value,
        );
        var controllerDisposed = false;
        addTearDown(() {
          if (!controllerDisposed) controller.dispose();
        });
        await _prepareRequest(tester, controller, service, entry.key);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          _captureShell(
            boundary,
            viewport,
            RequestScreen(
              controller: controller,
              onExit: Future<void>.value,
              cameraBuilder: (_, _) => const ColoredBox(
                key: ValueKey('capture-request-camera'),
                color: Colors.black,
                child: Center(
                  child: Icon(
                    Icons.qr_code_scanner,
                    color: Colors.white,
                    size: 72,
                  ),
                ),
              ),
            ),
          ),
        );
        await _renderStableFrame(tester);
        String? focusEvidence;
        TestGesture? heldApproval;
        Completer<SigningResponseDisplay>? pendingAuthorization;
        if (entry.key.startsWith('ordinary-review') ||
            entry.key == 'ordinary-authorizing') {
          await _makeVisible(tester, 'Hold to sign');
          if (viewport.textScale == 2) {
            await _makeVisible(tester, 'Total leaving Account\u00A00');
          }
          final decisionKey = ValueKey(
            viewport.textScale == 2
                ? 'ordinary-review-decision-flow'
                : 'ordinary-review-decision-dock',
          );
          final decision = find.byKey(decisionKey);
          expect(decision, findsOneWidget);
          if (viewport.textScale == 2) await tester.ensureVisible(decision);
          await _renderStableFrame(tester);
          expect(find.text('Total leaving Account\u00A00'), findsOneWidget);
          expect(
            find.text('Includes 0.00010000 ZEC network fee'),
            findsOneWidget,
          );
          expect(find.text('More below'), findsNothing);
          expect(find.text('End of payment details'), findsNothing);
          expect(find.text('Discard request'), findsNothing);
          expect(find.byTooltip('Close request'), findsOneWidget);
          if (entry.key == 'ordinary-review') {
            await tester.tap(find.text('Hold to sign'));
            await tester.pump();
            expect(service.approvals, isEmpty);
            final focusNode = Focus.of(
              tester.element(find.text('Hold to sign')),
            );
            expect(focusNode.hasFocus, isTrue);
            focusEvidence = 'hold-to-approve';
          } else {
            if (entry.key == 'ordinary-authorizing') {
              service.onApprove = (_, _) {
                pendingAuthorization = Completer<SigningResponseDisplay>();
                return pendingAuthorization!.future;
              };
            }
            heldApproval = await tester.startGesture(
              tester.getCenter(find.byType(HoldToApprove)),
            );
            await tester.pump();
            await tester.pump(
              Duration(
                milliseconds: entry.key == 'ordinary-review-hold' ? 600 : 1200,
              ),
            );
            if (entry.key == 'ordinary-review-hold') {
              expect(find.text('Release to cancel'), findsOneWidget);
              expect(service.approvals, isEmpty);
              focusEvidence = 'hold-to-approve-midpoint';
            } else {
              await heldApproval.up();
              heldApproval = null;
              await _renderStableFrame(tester);
              expect(controller.phase, RequestPhase.authorizing);
              expect(
                find.byKey(const ValueKey('authorizing-approval-summary')),
                findsOneWidget,
              );
              expect(
                find.text('Single payment · 1 transaction'),
                findsOneWidget,
              );
              expect(find.text('Total leaving Account\u00A00'), findsOneWidget);
              expect(
                find.text('Includes 0.00010000 ZEC network fee'),
                findsOneWidget,
              );
              focusEvidence = 'authorizing-approval-summary';
            }
          }
        } else if (entry.value.isNotEmpty) {
          await _makeVisible(tester, entry.value.first);
        }
        if (viewport.textScale == 2) {
          if (entry.key == 'ordinary-response') {
            // Discard response sits in the body at large text, after the
            // longer wallet-app guidance; build it before checking placement.
            for (final label in entry.value.skip(1)) {
              await _makeVisible(tester, label);
            }
          }
          _expectActionPlacement(tester, entry.value);
        }
        final controlPlacements = _controlPlacements(tester, entry.value);
        if (entry.key == 'ordinary-response' && viewport.textScale == 2) {
          final scrollable = find.byType(Scrollable).first;
          tester.state<ScrollableState>(scrollable).position.jumpTo(0);
          await _renderStableFrame(tester);
          await tester.ensureVisible(find.byType(QrFramePlayer));
          await _renderStableFrame(tester);
        }
        final manifest = jsonDecode(
          File('../fixtures/native-vault/manifest.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        final qr = find.descendant(
          of: find.byType(QrFramePlayer),
          matching: find.byType(CustomPaint),
        );
        final evidence = <String, Object?>{
          'fixture': '../fixtures/native-vault/manifest.json',
          'reviewHash': manifest['review_hash'],
          'requestDigest': manifest['request_digest'],
          'effectHash': manifest['effect_hash'],
          'primaryControlPlacement': controlPlacements,
        };
        if (entry.key == 'ordinary-review-hold') {
          final progressFinder = find.byKey(
            const ValueKey('hold-to-approve-progress'),
          );
          final controlFinder = find.byKey(
            const ValueKey('hold-to-approve-control'),
          );
          final holdProgress = tester
              .widget<FractionallySizedBox>(progressFinder)
              .widthFactor!;
          final progressSize = tester.getSize(progressFinder);
          final controlSize = tester.getSize(controlFinder);
          expect(holdProgress, closeTo(0.5, 0.05));
          expect(progressSize.height, closeTo(controlSize.height - 8, 0.01));
          expect(
            progressSize.width,
            closeTo((controlSize.width - 8) * holdProgress, 1),
          );
          evidence.addAll({
            'holdDurationMs': 1200,
            'capturedAtMs': 600,
            'holdProgress': holdProgress,
            'holdProgressPixels': {
              'width': progressSize.width,
              'height': progressSize.height,
            },
            'holdControlPixels': {
              'width': controlSize.width,
              'height': controlSize.height,
            },
            'approvalCallbacks': service.approvals.length,
          });
        }
        if (qr.evaluate().isNotEmpty) {
          final painter = tester.widget<CustomPaint>(qr.first).painter!;
          expect(painter, isA<QrMatrixPainter>());
          evidence.addAll({
            'qrModules': (painter as QrMatrixPainter).frame.size,
            'qrQuietZoneModules': 4,
            'qrInterpolation': false,
          });
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: entry.key,
          viewport: viewport,
          primaryControls: entry.value,
          focusEvidence: focusEvidence,
          evidence: evidence,
        );
        if (heldApproval != null) {
          await heldApproval.up();
          await tester.pump();
          expect(service.approvals, isEmpty);
        }
        if (pendingAuthorization != null) {
          pendingAuthorization!.completeError(
            const NativeFailure('vault_denied'),
          );
          await tester.pump();
          await tester.pump();
        }
        controller.dispose();
        controllerDisposed = true;
        expect(tester.takeException(), isNull);
      });
    }
  }

  const productScenarios = {
    'protection': ['Check device protection'],
    'create': ['Create wallet'],
    'restore': ['Restore wallet'],
    'locked-home': ['Scan request'],
    'account-consent': ['Slide to show QR'],
    'account-reveal': ['Hide account QR'],
    'receive-verified': ['Hide and return home'],
    'security': ['Protected by'],
    'settings': ['Name'],
    'storage-fault': ['Review recovery steps'],
    'removal': ['Slide to remove'],
  };
  for (final viewport in captureViewports) {
    for (final entry in productScenarios.entries) {
      testWidgets('capture actual ${entry.key} at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final rig = await _productRig(entry.key);
        var rigDisposed = false;
        addTearDown(() {
          if (!rigDisposed) _disposeProductRig(rig);
        });
        final boundary = GlobalKey();
        await tester.pumpWidget(
          _captureShell(
            boundary,
            viewport,
            entry.key == 'restore'
                ? ProtectionScreen(
                    controller: rig.app,
                    setupMode: RecoveryMode.restore,
                  )
                : ProductShell(controller: rig.app),
          ),
        );
        await _renderStableFrame(tester);
        if (entry.value.isNotEmpty) {
          await _makeVisible(tester, entry.value.first);
        } else if (entry.key == 'settings' && viewport.textScale == 2) {
          await _makeVisible(tester, 'Privacy');
        }
        if (entry.key == 'account-consent') {
          await _makeVisible(tester, _accountPublicAddressDisclosure);
          expect(
            _text(_accountPublicAddressDisclosure).hitTestable(),
            findsOneWidget,
          );
        }
        if (viewport.textScale == 2) {
          _expectActionPlacement(tester, entry.value);
        }
        final controlPlacements = _controlPlacements(tester, entry.value);
        String? focusEvidence;
        if (viewport.textScale == 2 &&
            const {'create', 'restore'}.contains(entry.key)) {
          final actionLabel = entry.value.first;
          await _makeVisible(tester, actionLabel);
          final action = find.text(actionLabel).hitTestable();
          expect(action, findsOneWidget);
          final focusNode = Focus.of(tester.element(action));
          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);
          final labelRect = tester.getRect(action);
          final viewportRect = Offset.zero & tester.view.physicalSize;
          expect(viewportRect.contains(labelRect.topLeft), isTrue);
          expect(viewportRect.contains(labelRect.bottomRight), isTrue);
          focusEvidence = 'Automatic protection: $actionLabel';
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: entry.key,
          viewport: viewport,
          primaryControls: entry.value,
          focusEvidence: focusEvidence,
          evidence: {
            'fixture': entry.key == 'account-reveal'
                ? 'test/fixtures/account-display.json'
                : entry.key == 'receive-verified'
                ? '../fixtures/native-vault/receive-addresses.json'
                : 'public synthetic custody inventory',
            'primaryControlPlacement': controlPlacements,
            if (entry.key == 'account-consent')
              'materialDisclosure': _accountPublicAddressDisclosure,
          },
        );
        _disposeProductRig(rig);
        rigDisposed = true;
        expect(tester.takeException(), isNull);
      });
    }
  }
}
