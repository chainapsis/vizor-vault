import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/action_dock.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final dense in [false, true]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'polish restart guidance ${dense ? 'dense' : 'normal'}-${brightness.name}',
        (tester) async {
          final size = dense ? const Size(320, 568) : const Size(375, 812);
          tester.view
            ..physicalSize = size * 3
            ..devicePixelRatio = 3
            ..padding = const FakeViewPadding(top: 141, bottom: 102)
            ..viewPadding = const FakeViewPadding(top: 141, bottom: 102);
          tester.platformDispatcher
            ..textScaleFactorTestValue = dense ? 2 : 1
            ..platformBrightnessTestValue = brightness;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final native = CustodyObservationNative();
          final signer = VaultController(native);
          final vault = MemoryVaultService()
            ..onInventory = () async =>
                throw const NativeFailure('vault_storage');
          final app = AppController(
            signer,
            vaultService: vault,
            passphraseService: PassphraseFake(),
          );
          await app.refreshInventory();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness),
                home: ProductShell(controller: app),
              ),
            ),
          );
          await _frames(tester);
          expect(find.text('Storage could not be checked'), findsOneWidget);
          expect(find.text('Check again'), findsNothing);
          expect(find.text('Remove wallet from this phone'), findsNothing);
          expect(find.byType(HazeActionDock), findsNothing);
          final name =
              'storage-restart-${dense ? 'dense' : 'normal'}-${brightness.name}';
          await _capture(
            tester,
            boundary,
            name,
            'guidance',
            renderPath: 'ProductShell storage inventory failure',
          );
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.reviewSupportDetails),
          );
          await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
          await tester.pumpAndSettle();
          expect(find.text('Code: APP-I03'), findsOneWidget);
          expect(vault.inspections, 1);
          expect(native.calls, isEmpty);
          await _capture(
            tester,
            boundary,
            name,
            'support',
            renderPath: 'ProductShell storage support disclosure',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          app.dispose();
          signer.dispose();
        },
      );
      for (final (code, title, retry) in [
        ('denied', 'Request not approved', true),
        ('cancelled', 'Request cancelled', true),
        ('network_mismatch', 'Wrong network', false),
        ('resource_limit', 'Request exceeds supported limits', false),
        ('unsupported_address', "This payment can't be signed here", false),
      ]) {
        testWidgets(
          'polish error $code ${dense ? 'dense' : 'normal'}-${brightness.name}',
          (tester) async {
            final size = dense ? const Size(320, 568) : const Size(375, 812);
            tester.view
              ..physicalSize = size * 3
              ..devicePixelRatio = 3
              ..padding = const FakeViewPadding(top: 141, bottom: 102)
              ..viewPadding = const FakeViewPadding(top: 141, bottom: 102);
            tester.platformDispatcher
              ..textScaleFactorTestValue = dense ? 2 : 1
              ..platformBrightnessTestValue = brightness;
            addTearDown(tester.view.reset);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            addTearDown(
              tester.platformDispatcher.clearPlatformBrightnessTestValue,
            );
            final service = RecordingSharedSpendService(canonicalRound: true)
              ..installChannel();
            service.onStart = (_) async => throw NativeFailure(code);
            final controller = SharedRequestController(
              service,
              camera: _AllowedCamera(),
              waitForHiddenFrame: () async {},
            );
            await controller.start();
            final boundary = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(brightness),
                  home: SharedRequestScreen(
                    controller: controller,
                    onExit: () async {},
                  ),
                ),
              ),
            );
            await _frames(tester);
            expect(find.text(title), findsOneWidget);
            expect(
              find.text('Try again'),
              retry ? findsOneWidget : findsNothing,
            );
            expect(find.text('Close request').hitTestable(), findsOneWidget);
            expect(
              find.text(
                'This request was stopped. Start a new scan when you are ready.',
              ),
              findsNothing,
            );
            await _capture(
              tester,
              boundary,
              'error-$code-${dense ? 'dense' : 'normal'}-${brightness.name}',
              'settled',
            );
            await tester.pumpWidget(const SizedBox.shrink());
            controller.dispose();
            await service.dispose();
          },
        );
      }
      testWidgets(
        'polish scan ${dense ? 'dense' : 'normal'}-${brightness.name}',
        (tester) async {
          final size = dense ? const Size(320, 568) : const Size(375, 812);
          tester.view
            ..physicalSize = size * 3
            ..devicePixelRatio = 3
            ..padding = const FakeViewPadding(top: 141, bottom: 102)
            ..viewPadding = const FakeViewPadding(top: 141, bottom: 102);
          tester.platformDispatcher
            ..textScaleFactorTestValue = dense ? 2 : 1
            ..platformBrightnessTestValue = brightness;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final service = RecordingSharedSpendService(canonicalRound: true)
            ..installChannel();
          final hidden = Completer<void>();
          final controller = SharedRequestController(
            service,
            camera: _AllowedCamera(),
            waitForHiddenFrame: () => hidden.future,
          );
          final boundary = GlobalKey();
          await controller.start();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness),
                home: SharedRequestScreen(
                  controller: controller,
                  cameraBuilder: (_, _) =>
                      const ColoredBox(color: Colors.black),
                  onExit: () async {},
                ),
              ),
            ),
          );
          await _frames(tester);
          final name = 'scan-${dense ? 'dense' : 'normal'}-${brightness.name}';
          final guidance = find.text('Point your camera at the request');
          final progress = find.byKey(const ValueKey('shared-scan-progress'));
          final camera = find.byKey(const ValueKey('scan-viewport-square'));
          final cancel = find.text('Cancel');
          expect(camera.hitTestable(), findsOneWidget);
          expect(cancel.hitTestable(), findsOneWidget);
          expect(guidance.hitTestable(), findsOneWidget);
          expect(tester.widget<LinearProgressIndicator>(progress).value, 0);
          expect(
            find.byKey(const ValueKey('scroll-bottom-fade')),
            findsNothing,
          );
          final viewport = tester.getRect(camera);
          final messageSlot = tester.getRect(
            find.byKey(const ValueKey('shared-scan-message-slot')),
          );
          final progressRect = tester.getRect(progress);
          final initialCancel = tester.getRect(cancel);
          expect(viewport.center.dy, lessThan(initialCancel.top));
          expect(viewport.bottom, lessThan(initialCancel.top));
          expect(
            tester.getRect(guidance).bottom,
            lessThanOrEqualTo(initialCancel.top),
          );
          expect(progressRect.bottom, lessThanOrEqualTo(initialCancel.top));
          expect(progress.hitTestable(), findsOneWidget);
          if (dense) expect(viewport.width, greaterThanOrEqualTo(100));
          await _capture(tester, boundary, name, 'empty');

          final scroll = tester.state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(SingleChildScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          expect(scroll.position.maxScrollExtent, 0);
          expect(scroll.position.pixels, 0);
          expect(tester.takeException(), isNull);

          service.emitProgress(controller.operationId!, remainingMs: 120000);
          await _frames(tester);
          expect(tester.getRect(camera), viewport);
          expect(
            tester.getRect(
              find.byKey(const ValueKey('shared-scan-message-slot')),
            ),
            messageSlot,
          );
          expect(tester.getRect(progress), progressRect);
          expect(tester.getRect(cancel), initialCancel);
          await _capture(tester, boundary, name, 'receiving');
          service.emitScanReady(controller.operationId!, remainingMs: 120000);
          await _frames(tester);
          expect(controller.phase, RequestPhase.verifying);
          expect(
            tester
                .widget<LinearProgressIndicator>(
                  find.byType(LinearProgressIndicator),
                )
                .value,
            1,
          );
          expect(tester.getRect(camera), viewport);
          expect(
            tester.getRect(
              find.byKey(const ValueKey('shared-scan-message-slot')),
            ),
            messageSlot,
          );
          expect(tester.getRect(progress), progressRect);
          expect(tester.getRect(cancel), initialCancel);
          expect(
            find.byType(CircularProgressIndicator).hitTestable(),
            findsOneWidget,
          );
          await _capture(tester, boundary, name, 'verifying');
          await tester.pumpWidget(const SizedBox.shrink());
          final closing = controller.close(terminal: true);
          hidden.complete();
          await _frames(tester);
          await closing;
          controller.dispose();
          await service.dispose();
        },
      );
      for (final scenario in ['single', 'shielding', 'forty', 'voting']) {
        final size = dense ? const Size(320, 568) : const Size(375, 812);
        final name =
            '$scenario-${dense ? 'dense' : 'normal'}-${brightness.name}';
        testWidgets('polish canonical approval $name', (tester) async {
          tester.view
            ..physicalSize = size * 3
            ..devicePixelRatio = 3
            ..padding = const FakeViewPadding(top: 141, bottom: 102)
            ..viewPadding = const FakeViewPadding(top: 141, bottom: 102);
          tester.platformDispatcher
            ..textScaleFactorTestValue = dense ? 2 : 1
            ..platformBrightnessTestValue = brightness;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          late final RecordingSharedSpendService service;
          service = RecordingSharedSpendService(
            canonicalRound: true,
            roundReviewBuilder: (id) {
              var review = service.defaultRoundReview(id);
              if (scenario == 'shielding') review = _shieldingRound(review);
              if (scenario == 'forty') {
                review = repeatIndependentRoundMembers(review, count: 40);
              }
              if (scenario == 'voting') review = service.votingRoundReview(id);
              return {...review, 'roundCount': 2, 'final_round': false};
            },
          )..installChannel();
          final finish = Completer<SharedSpendResponse>();
          service.onFinish = (_, _) => finish.future;
          final controller = SharedRequestController(
            service,
            camera: _AllowedCamera(),
            waitForHiddenFrame: () async {},
          );
          final boundary = GlobalKey();
          await controller.start();
          service.emitScanReady(controller.operationId!);
          await _frames(tester);
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(Brightness.light),
                darkTheme: buildAppTheme(Brightness.dark),
                home: SharedRequestScreen(
                  controller: controller,
                  onExit: () async {},
                ),
              ),
            ),
          );
          await _frames(tester);
          expect(controller.phase, RequestPhase.reviewing);
          final frozen = controller.review;
          final scope = tester.getRect(find.byType(HazeScopeLine).first);
          final request = tester.getRect(find.text('Request 1 of 2'));
          final dock = tester.getRect(find.byType(ReviewApprovalDock));
          if (dense) {
            expect(find.byType(AppBar), findsNothing);
            expect(tester.getSize(find.byType(SlideToApprove)).width, 224);
            expect(dock.height, lessThan(220));
          }
          await _capture(tester, boundary, name, 'review');
          final knob = tester.getRect(
            find.byKey(const ValueKey('slide-to-approve-knob')),
          );
          final track = tester.getRect(
            find.byKey(const ValueKey('slide-to-approve-control')),
          );
          final gesture = await tester.startGesture(knob.center);
          await gesture.moveBy(Offset((track.width - knob.width - 8) / 2, 0));
          await _frames(tester);
          expect(service.approvals, isEmpty);
          expect(
            tester
                .getSize(
                  find.byKey(const ValueKey('slide-to-approve-progress')),
                )
                .width,
            greaterThan(track.width / 2),
          );
          expect(
            tester
                .getSize(
                  find.byKey(const ValueKey('slide-to-approve-progress')),
                )
                .height,
            track.height,
            reason: 'The colored fill must paint the whole track, not a zero-height box.',
          );
          await _capture(tester, boundary, name, 'slide-half');
          await gesture.cancel();
          await tester.pumpAndSettle();
          expect(service.approvals, isEmpty);
          final approval = controller.approve();
          await _frames(tester);
          expect(controller.phase, RequestPhase.authorizing);
          expect(controller.review, same(frozen));
          expect(find.byType(SlideToApprove), findsNothing);
          expect(tester.getRect(find.byType(HazeScopeLine).first), scope);
          expect(tester.getRect(find.text('Request 1 of 2')), request);
          expect(tester.getRect(find.byType(ReviewApprovalDock)), dock);
          final instruction = switch (scenario) {
            'shielding' => 'Approve shielding',
            'forty' => 'Approve 40 transactions',
            'voting' => 'Approve voting delegation',
            _ => 'Approve payment',
          };
          expect(find.text(instruction).hitTestable(), findsOneWidget);
          await _capture(tester, boundary, name, 'approval');
          finish.completeError(const NativeFailure('authentication_cancelled'));
          await approval;
          await _frames(tester);
          expect(controller.review, same(frozen));
          expect(controller.phase, RequestPhase.reviewing);
          expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
          expect(service.approvals, hasLength(1));
          await tester.pumpWidget(const SizedBox.shrink());
          final closing = controller.close(terminal: true);
          await _frames(tester);
          await closing;
          controller.dispose();
          await service.dispose();
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey key,
  String name,
  String state, {
  String renderPath = 'SharedRequestScreen canonical round or scan',
}) async {
  expect(tester.takeException(), isNull);
  final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final directory = Directory(
      '../artifacts/polish-round1-flutter-20261024/dock',
    );
    directory.createSync(recursive: true);
    File('${directory.path}/$name-$state.png')
        .writeAsBytesSync(data!.buffer.asUint8List());
    File('${directory.path}/$name-$state.json').writeAsStringSync(
      jsonEncode({
        'scenario': name,
        'state': state,
        'devicePixelRatio': 3,
        'syntheticOnly': true,
        'nativeAuthenticationExecuted': false,
        'renderPath': renderPath,
        'logicalSize': [
          tester.view.physicalSize.width / 3,
          tester.view.physicalSize.height / 3,
        ],
        'textScale': tester.platformDispatcher.textScaleFactor,
        'safeArea': {'top': 47, 'bottom': 34},
      }),
    );
  });
}

Map<String, dynamic> _shieldingRound(Map<String, dynamic> source) {
  final content = Map<String, dynamic>.from(source['content'] as Map);
  final member = Map<String, dynamic>.from(
    (content['members'] as List).single as Map,
  );
  final review = Map<String, dynamic>.from(member['review'] as Map);
  final inputs = (review['inputs'] as List)
      .map((value) => Map<String, dynamic>.from(value as Map))
      .toList();
  inputs.first['value_zat'] = 900000;
  review
    ..['inputs'] = inputs
    ..['transparent_inputs'] = [
      {
        'action_index': 0,
        'prevout_txid': '01' * 32,
        'prevout_index': 0,
        'value_zat': 100000,
        'pubkey': '02' * 33,
        'scope': 'external',
        'child_index': 0,
        'sighash_type': 1,
        'sighash': '03' * 32,
      },
    ]
    ..['outputs'] = [
      Map<String, dynamic>.from((review['outputs'] as List).last as Map)
        ..['amount_zat'] = 990000,
    ]
    ..['external_payment_zat'] = 0
    ..['external_debit_zat'] = 10000
    ..['pool_balances'] = [
      for (final value in review['pool_balances'] as List)
        () {
          final balance = Map<String, dynamic>.from(value as Map);
          if (balance['pool'] == 'transparent') {
            balance
              ..['input_zat'] = 100000
              ..['net_zat'] = 100000;
          } else if (balance['pool'] == 'ironwood') {
            balance
              ..['input_zat'] = 900000
              ..['output_zat'] = 990000
              ..['net_zat'] = -90000;
          }
          return balance;
        }(),
    ]
    ..['required_signatures'] = [
      ...(review['required_signatures'] as List),
      {'pool': 'transparent', 'action_index': 0},
    ]
    ..['action_counts'] = [
      for (final value in review['action_counts'] as List)
        () {
          final count = Map<String, dynamic>.from(value as Map);
          if (count['pool'] == 'transparent') count['actions'] = 1;
          return count;
        }(),
    ];
  final resources = Map<String, dynamic>.from(review['resource_usage'] as Map)
    ..['total_actions'] = 3
    ..['required_signatures'] = 2;
  review['resource_usage'] = resources;
  member['review'] = review;
  content
    ..['fee_zat'] = 10000
    ..['total_leaving_zat'] = 10000
    ..['members'] = [member]
    ..['pools'] = [
      for (final value in content['pools'] as List)
        () {
          final pool = Map<String, dynamic>.from(value as Map);
          if (pool['pool'] == 'transparent') {
            pool
              ..['input_zat'] = 100000
              ..['net_zat'] = '100000';
          } else if (pool['pool'] == 'ironwood') {
            pool
              ..['input_zat'] = 900000
              ..['owned_output_zat'] = 990000
              ..['external_output_zat'] = 0
              ..['net_zat'] = '-90000';
          }
          return pool;
        }(),
    ];
  source['content'] = content;
  return source;
}
