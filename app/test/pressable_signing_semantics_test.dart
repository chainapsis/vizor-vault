import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultInlineDetails;
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/review/payment_collection_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'support/button_semantics_audit.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/material_symbols_test_font.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}

  @override
  Future<void> end(String id) async {}
}

void _action() {}

Future<void> _frames(WidgetTester tester, {int count = 40}) async {
  for (var frame = 0; frame < count; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _mount(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    MaterialApp(theme: buildAppTheme(Brightness.light), home: page),
  );
  await _frames(tester);
}

Map<String, dynamic> _publicRound() => jsonDecode(
  File('../fixtures/app/signing_round_schema2_review.json').readAsStringSync(),
) as Map<String, dynamic>;

Future<SharedRequestController> _review(
  WidgetTester tester, {
  bool continuation = false,
  bool collection = false,
  String? special,
}) async {
  late RecordingSharedSpendService service;
  service = RecordingSharedSpendService(
    canonicalRound: true,
    autoClose: false,
    roundReviewBuilder: (id) {
      if (special == 'voting') return service.votingRoundReview(id);
      final source = service.defaultRoundReview(id);
      if (special == 'shielding') return shieldingRoundForDisplay(source);
      final result = collection
          ? repeatIndependentRoundMembers(source, count: 2)
          : source;
      return {
        ...result,
        'roundCount': continuation ? 2 : 1,
        'final_round': !continuation,
      };
    },
  )..installChannel();
  final display = jsonDecode(
    File('../fixtures/native-vault/response-display.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  service.presentationFrame =
      (display['frames'] as List).single as Map<String, dynamic>;
  final controller = SharedRequestController(
    service,
    camera: _AllowedCamera(),
    waitForHiddenFrame: () async {},
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    if (controller.hasOwner) await controller.close(terminal: true);
    controller.dispose();
    await service.dispose();
  });
  await controller.start();
  await _mount(
    tester,
    SharedRequestScreen(
      controller: controller,
      onExit: controller.close,
      cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
      presentationService: _Presentation(),
    ),
  );
  service.emitScanReady(controller.operationId!, remainingMs: 300000);
  await _frames(tester);
  expect(controller.phase, RequestPhase.reviewing);
  return controller;
}

Future<void> _revealControl(WidgetTester tester, Finder control) async {
  expect(control, findsOneWidget);
  await tester.ensureVisible(control);
  await _frames(tester, count: 8);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });

  // Exercise both production refusal presentations, including the inline Home
  // action. These are public display fixtures, not native admission claims.
  for (final inline in [false, true]) {
    for (final code in [
      ControllerMessageCode.requestAccountMismatch,
      ControllerMessageCode.oneTimeAddressVerificationDisabled,
      ControllerMessageCode.unsupportedRequestVersion,
      ControllerMessageCode.requestMalformed,
      ControllerMessageCode.requestResourceLimit,
    ]) {
      testWidgets('signing refusal ${code.name} inline=$inline controls', (
        tester,
      ) async {
        final presentation = requestRefusalPresentation(
          ControllerMessage(code),
          ios: false,
        )!;
        final page = RequestRefusalPage(
          presentation: presentation,
          detail: presentation.detail,
          close: _action,
          closeIdentifier: 'test.refusal.close',
          homeIdentifier: 'test.refusal.home',
          onPrimary: _action,
        );
        await _mount(tester, inline ? VaultInlineDetails(child: page) : page);
        await _revealControl(
          tester,
          find.text(
            inline || presentation.homeActions
                ? ScreenCopy.backToHome
                : ScreenCopy.close,
          ),
        );
        await expectIndependentControls(
          tester,
          screen: 'signing refusal ${code.name} inline=$inline',
        );
      });
    }
  }

  testWidgets('signing refusal support sheet Close is independent', (
    tester,
  ) async {
    final presentation = requestRefusalPresentation(
      const ControllerMessage(ControllerMessageCode.signingNetworkUnverified),
      ios: false,
    )!;
    await _mount(
      tester,
      RequestRefusalPage(
        presentation: presentation,
        detail: presentation.detail,
        close: _action,
        closeIdentifier: 'test.refusal.close',
        homeIdentifier: 'test.refusal.home',
        support: const Text('Code: public synthetic fixture'),
      ),
    );
    final support = vaultControl(VaultSemanticIds.reviewSupportDetails);
    await _revealControl(tester, support);
    await tester.tap(support);
    await _frames(tester);
    expect(find.text('Code: public synthetic fixture'), findsOneWidget);
    await expectIndependentControls(tester, screen: 'signing support sheet');
  });

  testWidgets('payment details Back control is independent', (tester) async {
    await _mount(
      tester,
      PaymentDetailsScreen(
        review: spendReviewFixture('ordinary'),
        account: 'Public test vault',
        moreDetails: const SizedBox.shrink(),
        onBack: _action,
      ),
    );
    await _revealControl(tester, find.text('Back to review'));
    await expectIndependentControls(tester, screen: 'payment details');
  });

  for (final fromSummary in [false, true]) {
    testWidgets('round details Back fromSummary=$fromSummary controls', (
      tester,
    ) async {
      final source = repeatIndependentRoundMembers(_publicRound(), count: 2);
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      await _mount(
        tester,
        RoundDetailsScreen(
          round: round,
          walletName: 'Public test vault',
          fromBatchSummary: fromSummary,
          technicalDetails: const SizedBox.shrink(),
          onBack: _action,
        ),
      );
      await _revealControl(
        tester,
        find.text(fromSummary ? 'Back to summary' : 'Back to review'),
      );
      await expectIndependentControls(
        tester,
        screen: 'round details $fromSummary',
      );
    });
  }

  for (final scene in [
    'review',
    'payment details',
    'collection',
    'collection item',
  ]) {
    testWidgets('real signing $scene controls', (tester) async {
      await _review(tester, collection: scene.startsWith('collection'));
      if (scene == 'payment details') {
        final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
        await _revealControl(tester, details);
        await tester.tap(details);
        await _frames(tester);
        expect(find.byType(PaymentDetailsScreen), findsOneWidget);
        await _revealControl(tester, find.text('Back to review'));
      } else if (scene == 'collection item') {
        final recipient = vaultControl(VaultSemanticIds.reviewOutputSummary(0));
        await _revealControl(tester, recipient);
        await tester.tap(recipient);
        await _frames(tester);
        await _revealControl(tester, find.text('Back to summary'));
      } else {
        if (scene == 'collection') {
          expect(find.byType(PaymentCollectionReview), findsOneWidget);
        }
        await _revealControl(
          tester,
          vaultControl(VaultSemanticIds.reviewTransactionDetails),
        );
      }
      await expectIndependentControls(tester, screen: 'real signing $scene');
    });
  }

  for (final continuation in [false, true]) {
    testWidgets('signing response Done and next=$continuation controls', (
      tester,
    ) async {
      final controller = await _review(tester, continuation: continuation);
      await controller.approve();
      await _frames(tester);
      expect(controller.phase, RequestPhase.responded);
      expect(find.text(ScreenCopy.done), findsOneWidget);
      expect(
        find.text(ScreenCopy.scanNextRequest),
        continuation ? findsOneWidget : findsNothing,
      );
      await _revealControl(tester, find.text(ScreenCopy.done));
      await expectIndependentControls(
        tester,
        screen: 'signing response continuation=$continuation',
      );
    });
  }

  for (final kind in ['voting', 'shielding']) {
    testWidgets('real $kind review controls', (tester) async {
      final controller = await _review(tester, special: kind);
      expect(controller.review, isNotNull);
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      if (details.evaluate().isNotEmpty) await _revealControl(tester, details);
      await expectIndependentControls(tester, screen: '$kind review');
    });
  }

  for (final state in ['permission waiting', 'permission denied', 'scanning']) {
    testWidgets('scan presentation $state controls', (tester) async {
      await _mount(
        tester,
        SharedScanPresentation(
          camera: const ColoredBox(color: Colors.black),
          message: state == 'permission denied'
              ? ScreenCopy.allowCameraAccess
              : 'Point your camera at the request',
          requestViewfinder: true,
          permissionPending: state == 'permission waiting',
          permissionRequired: state == 'permission denied',
          cameraDenied: state == 'permission denied',
          bottomNavigationBar: state == 'permission denied'
              ? ScanPermissionAction(
                  label: ScreenCopy.openSettings,
                  identifier: VaultSemanticIds.actionOpenSettings,
                  onPressed: _action,
                )
              : null,
          onCancel: () async {},
        ),
      );
      if (state == 'permission waiting') {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pump();
          final nodes = <SemanticsNode>[];
          void collect(SemanticsNode node) {
            nodes.add(node);
            node.visitChildren((child) {
              collect(child);
              return true;
            });
          }

          collect(
            tester
                .binding
                .renderViews
                .single
                .owner!
                .semanticsOwner!
                .rootSemanticsNode!,
          );
          debugPrint(
            'SCAN_PERMISSION_SEMANTICS ${jsonEncode(nodes.map((node) => {'label': node.getSemanticsData().label, 'identifier': node.getSemanticsData().identifier, 'button': node.getSemanticsData().flagsCollection.isButton, 'role': node.getSemanticsData().role.toString(), 'tap': node.getSemanticsData().hasAction(SemanticsAction.tap)}).toList())}',
          );
          // The permission header uses a Material IconButton, not Pressable.
          // Preserve its localized action; native naming is a separate witness.
          final close = nodes
              .where(
                (node) =>
                    node.getSemanticsData().flagsCollection.isButton &&
                    node.getSemanticsData().hasAction(SemanticsAction.tap),
              )
              .toList();
          expect(close, hasLength(1));
          expect(
            close.single.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );
          expect(close.single.rect.height, lessThanOrEqualTo(48));
        } finally {
          semantics.dispose();
        }
      } else {
        await expectIndependentControls(
          tester,
          screen: 'scan presentation $state',
        );
      }
    });
  }

  testWidgets('response exit paints Done without exporting an action', (
    tester,
  ) async {
    await _mount(tester, const ResponseExitSurface(plateBounds: null));
    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      expect(find.text(ScreenCopy.done), findsOneWidget);
      expect(find.bySemanticsLabel(ScreenCopy.done), findsNothing);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.responseDone),
        findsNothing,
      );
    } finally {
      semantics.dispose();
    }
  });
}
