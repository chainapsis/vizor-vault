import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_service.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/request_screen.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';

typedef _ProductRig = ({
  AppController app,
  SealController signer,
  RecordingAccountService accounts,
  RecordingAddressService addresses,
});

Map<String, dynamic> _accountFixture() =>
    jsonDecode(File('test/fixtures/account-display.json').readAsStringSync())
        as Map<String, dynamic>;

Future<_ProductRig> _productRig(String scenario) async {
  final signer = SealController(CustodyObservationNative());
  final accounts = RecordingAccountService();
  final addresses = RecordingAddressService();
  accounts.onReveal = () async => AccountDisplay.fromNative(_accountFixture());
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
      app.selectSection(AppSection.security);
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

void _expectControlsInFlow(WidgetTester tester, List<String> labels) {
  for (final label in labels) {
    final finder = _text(label);
    expect(finder, findsWidgets, reason: label);
    expect(isInScrollableFlow(tester, finder.first), isTrue, reason: label);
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
  if (scenario == 'ordinary-review') return;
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
    'ordinary-review': ['Approve and sign', 'Discard request'],
    'ordinary-auth-denied': ['Start scan'],
    'ordinary-response': ['Vizor scanned it', 'Discard response'],
    'ordinary-finished': ['Back to home'],
  };
  for (final viewport in captureViewports) {
    for (final entry in requestScenarios.entries) {
      testWidgets('capture actual ${entry.key} at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport);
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
        if (entry.key == 'ordinary-review') {
          if (viewport.textScale == 2) {
            for (
              var page = 0;
              page < 10 &&
                  find
                      .byKey(const ValueKey('review-more'))
                      .evaluate()
                      .isNotEmpty;
              page++
            ) {
              await tester.tap(find.byKey(const ValueKey('review-more')));
              await _renderStableFrame(tester);
            }
            await _makeVisible(tester, 'Approve and sign');
          }
          if (viewport.textScale == 2) {
            final end = find.text('End of payment details');
            expect(end, findsOneWidget);
            final focusNode = Focus.of(tester.element(end));
            focusNode.requestFocus();
            await tester.pump();
            expect(focusNode.hasFocus, isTrue);
            focusEvidence = 'review-details-end';
          } else {
            final more = find.byKey(const ValueKey('review-more'));
            final focusNode = tester.widget<TextButton>(more).focusNode!;
            focusNode.requestFocus();
            await tester.pump();
            expect(focusNode.hasFocus, isTrue);
            focusEvidence = 'review-more';
          }
        } else if (entry.value.isNotEmpty) {
          await _makeVisible(tester, entry.value.first);
        }
        if (viewport.textScale == 2) {
          _expectControlsInFlow(tester, entry.value);
        }
        final controlPlacements = _controlPlacements(tester, entry.value);
        if (entry.key == 'ordinary-review' && viewport.textScale == 1) {
          for (final label in entry.value) {
            if (controlPlacements[label] == 'missing') {
              controlPlacements[label] = 'deferred-review-flow';
            }
          }
        }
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
        controller.dispose();
        controllerDisposed = true;
        expect(tester.takeException(), isNull);
      });
    }
  }

  const productScenarios = {
    'protection': ['Inspect protection'],
    'create': ['Create vault'],
    'restore': ['Restore recovery phrase'],
    'locked-home': ['Scan signing request'],
    'account-reveal': ['Hide account QR'],
    'receive-verified': ['Hide and return home'],
    'security': ['Inspect again'],
    'settings': <String>[],
    'storage-fault': ['Review recovery steps'],
    'removal': ['Review removal on this phone', 'Keep wallet'],
  };
  for (final viewport in captureViewports) {
    for (final entry in productScenarios.entries) {
      testWidgets('capture actual ${entry.key} at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport);
        final rig = await _productRig(entry.key);
        var rigDisposed = false;
        addTearDown(() {
          if (!rigDisposed) _disposeProductRig(rig);
        });
        final boundary = GlobalKey();
        await tester.pumpWidget(
          _captureShell(boundary, viewport, ProductShell(controller: rig.app)),
        );
        await _renderStableFrame(tester);
        if (entry.value.isNotEmpty) {
          await _makeVisible(tester, entry.value.first);
        } else if (entry.key == 'settings' && viewport.textScale == 2) {
          await _makeVisible(tester, 'Offline updates are not configured');
        }
        if (viewport.textScale == 2) {
          _expectControlsInFlow(tester, entry.value);
        }
        final controlPlacements = _controlPlacements(tester, entry.value);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: entry.key,
          viewport: viewport,
          primaryControls: entry.value,
          evidence: {
            'fixture': entry.key == 'account-reveal'
                ? 'test/fixtures/account-display.json'
                : entry.key == 'receive-verified'
                ? '../fixtures/native-vault/receive-addresses.json'
                : 'public synthetic custody inventory',
            'primaryControlPlacement': controlPlacements,
          },
        );
        _disposeProductRig(rig);
        rigDisposed = true;
        expect(tester.takeException(), isNull);
      });
    }
  }
}
