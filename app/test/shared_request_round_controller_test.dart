import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/core/qr/widgets/lazy_qr_frame_player.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/shared_spend_fixture_service.dart';

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

final class _AllowedPresentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}

  @override
  Future<void> end(String id) async {}
}

const _replacementOwnerId =
    'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final outcome in [
    'reviewed_foreign',
    'replaced_without_owner',
    'replay_without_owner',
  ]) {
    test('contradictory native ownership fails closed: $outcome', () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      service.transformReply = (method, value) {
        if (method != 'acknowledgeSigningScanHidden') return value;
        final reply = value as Map;
        if (outcome == 'replay_without_owner') {
          return {
            'version': 1,
            'id': reply['id'],
            'phase': 'response',
            'outcome': 'replay',
            'ownerId': reply['id'],
            'displayId': sharedSpendFixtureDisplayId,
            'frameCount': 2,
            'coarserFrameCounts': <int>[],
            'repairFrameCount': 0,
          };
        }
        return {
          ...reply,
          'ownerId': _replacementOwnerId,
          'outcome': outcome == 'reviewed_foreign' ? 'reviewed' : 'replaced',
        };
      };
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      service.emitScanReady(controller.operationId!);
      await _flush();
      expect(controller.phase, RequestPhase.idle);
      expect(controller.hasOwner, isFalse);
      expect(controller.review, isNull);
      expect(controller.response, isNull);
      expect(controller.protectedReadSerial, 0);
      expect(service.approvals, isEmpty);
      expect(service.frameRequests, isEmpty);
    });
  }

  for (final (scenario, actualFrames) in [
    ('frame_below', 1),
    ('frame_above', 3),
    ('piece_geometry', 2),
  ]) {
    test(
      // Keep the contract test ID stable. Rust owns the 600-byte geometry
      // and Dart compares the returned count with the bound review.
      'response publication requires captured projection and 600-byte geometry: $scenario',
      () async {
        late final RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) {
            final review = service.defaultRoundReview(id);
            // Rust rejects 1201 bytes in two frames before review. Inject
            // this geometry after export to catch duplicate Dart arithmetic.
            if (scenario == 'piece_geometry') {
              review['projected_response_geometry'] = {
                'canonical_bytes': 1201,
                'fragment_count': 2,
                'max_qr_side': null,
                'qr_payload_bytes': null,
              };
            }
            return review;
          },
        )..installChannel();
        service.transformReply = (method, value) =>
            method == 'finishSharedSpend'
            ? {...value as Map, 'frameCount': actualFrames}
            : value;
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        final id = controller.operationId!;
        service.emitScanReady(id);
        await _flush();
        expect(controller.phase, RequestPhase.reviewing);
        final ready = controller.review! as SharedRoundReviewReady;
        expect(ready.review.projectedResponseFragments, 2);
        expect(ready.review.reviewBinding, ready.binding.reviewBinding);
        if (scenario == 'piece_geometry') {
          expect(ready.review.projectedResponseBytes, 1201);
        }
        await controller.approve();
        if (scenario == 'piece_geometry') {
          expect(controller.phase, RequestPhase.responded);
          expect(controller.review, same(ready));
          expect(controller.response!.frameCount, 2);
          expect(controller.responseSource!.frameCount, 2);
        } else {
          expect(controller.phase, RequestPhase.idle);
          expect(controller.response, isNull);
          expect(controller.responseSource, isNull);
        }
        expect(service.approvals, [id]);
        expect(service.frameRequests, isEmpty);
      },
    );
  }

  test('replay cannot change the retained owner when replacementCandidate is false', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    final id = controller.operationId!;
    service.emitScanReady(id);
    await _flush();
    await controller.approve();
    final reads = controller.protectedReadSerial;
    await controller.hideResponse();
    service.transformReply = (method, value) {
      if (method == 'cancelSigningScan') {
        return {...value as Map, 'retained': true};
      }
      if (method != 'acknowledgeSigningScanHidden') return value;
      return {
        'version': 1,
        'id': id,
        'phase': 'response',
        'outcome': 'replay',
        'ownerId': _replacementOwnerId,
        'displayId': sharedSpendFixtureDisplayId,
        'frameCount': 2,
        'coarserFrameCounts': <int>[],
        'repairFrameCount': 0,
      };
    };
    await controller.start();
    service.emitScanReady(id);
    await _flush();
    expect(controller.phase, RequestPhase.idle);
    expect(controller.operationId, id);
    expect(controller.canRedisplayResponse, isTrue);
    expect(controller.response, isNull);
    expect(controller.protectedReadSerial, reads);
    expect(service.approvals, [id]);
    expect(service.frameRequests, isEmpty);
  });

  test('privacy revocation closes only the matching frozen review', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await controller.start();
    final id = controller.operationId!;
    service.emitScanReady(id);
    await _flush();
    service.emitRevoked(_replacementOwnerId);
    await _flush();
    expect(controller.review, isA<SharedRoundReviewReady>());
    service.emitRevoked(id);
    await _flush();
    expect(controller.review, isNull);
    expect(controller.hasOwner, isFalse);
    expect(controller.phase, RequestPhase.idle);
    expect(service.cancelledReviews.single.id, id);
    expect(service.approvals, isEmpty);
  });

  test('native revocation cannot leave a concealed owner available', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await controller.start();
    final id = controller.operationId!;
    service.emitScanReady(id);
    await _flush();
    await controller.approve();
    await controller.hideResponse(completedNormally: true);
    expect(controller.hasRetainedResponse, isTrue);
    service.emitRevoked(id);
    await _flush();
    expect(controller.hasOwner, isFalse);
    expect(controller.canRedisplayResponse, isFalse);
    expect(service.terminated, [id]);
  });

  test('canonical round review approves with app identifiers only', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close();
      controller.dispose();
      await service.dispose();
    });

    await controller.start();
    final id = controller.operationId!;
    service.emitScanReady(id);
    await _flush();

    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.review, isA<SharedRoundReviewReady>());
    await controller.approve();
    expect(controller.phase, RequestPhase.responded);
    expect(controller.approvalAttempt, 0);
    final finish = service.channelCalls.lastWhere(
      (call) => call.method == 'finishSharedSpend',
    );
    expect(
      (finish.arguments as Map)['operation'],
      matches(RegExp(r'^[0-9a-f]{64}$')),
    );
    expect(
      Map<Object?, Object?>.from(finish.arguments as Map)..remove('operation'),
      {
        'version': 1,
        'id': id,
        'reviewId': sharedSpendFixtureHandle,
        'binding': sharedSpendFixtureHandle,
      },
    );
  });

  test(
    'foreign finish during cleanup never adopts its display or response',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final heldFinish = Completer<SharedSpendResponse>();
      final hidden = Completer<void>();
      var hiddenCalls = 0;
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () =>
            ++hiddenCalls == 2 ? hidden.future : Future<void>.value(),
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await _flush();
      final round = controller.review! as SharedRoundReviewReady;
      final foreign = await service.response(
        _replacementOwnerId,
        round.binding,
      );
      service.onFinish = (_, _) => heldFinish.future;
      final approval = controller.approve();
      await _flush();
      final closing = controller.close(terminal: true);
      await _flush();
      expect(controller.phase, RequestPhase.closing);
      heldFinish.complete(foreign);
      await _flush();
      hidden.complete();
      await Future.wait([approval, closing]);
      expect(controller.phase, RequestPhase.idle);
      expect(controller.response, isNull);
      expect(controller.hasUnconfirmedResponse, isFalse);
      expect(service.terminated, [id]);
      expect(service.frameRequests, isEmpty);
    },
  );

  test(
    'foreign finish cannot publish under the current review owner',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await _flush();
      final round = controller.review! as SharedRoundReviewReady;
      final foreign = await service.response(
        _replacementOwnerId,
        round.binding,
      );
      service.onFinish = (_, _) async => foreign;
      await controller.approve();
      expect(controller.response, isNull);
      expect(controller.hasUnconfirmedResponse, isFalse);
      expect(service.frameRequests, isEmpty);
    },
  );

  // Complete repair groups fit after all cycles within the 512 slots.
  for (final (primaryCount, coarseCounts, repairFrames) in [
    (32, <int>[64, 128], 285),
    (32, <int>[128], 350),
    (ResponseLimits.maximumFrames, <int>[], 279),
  ]) {
    testWidgets(
      'round screen completes $primaryCount frames with one help step for $coarseCounts',
      (tester) async {
        final repairSlot = coarseCounts.fold(
          primaryCount,
          (slot, count) => slot + count,
        );
        late final RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) {
            final review = service.defaultRoundReview(id);
            review['projected_response_geometry'] = {
              ...review['projected_response_geometry'] as Map<String, dynamic>,
              'canonical_bytes': coarseCounts.isEmpty
                  ? ResponseLimits.maximumResponseBytes
                  : primaryCount * ResponseLimits.responseFragmentBytes,
              'fragment_count': primaryCount,
            };
            return review;
          },
        )..installChannel();
        service.transformReply = (method, reply) {
          final value = Map<Object?, Object?>.from(reply as Map);
          if (method == 'finishSharedSpend') {
            value['frameCount'] = primaryCount;
            value['coarserFrameCounts'] = coarseCounts;
            value['repairFrameCount'] = repairFrames;
          }
          if (method == 'sharedSpendResponseFrame') {
            final index = value['index'] as int;
            value['count'] = index < primaryCount || index >= repairSlot
                ? primaryCount
                : index < primaryCount + coarseCounts.first
                ? coarseCounts.first
                : coarseCounts.last;
          }
          return value;
        };
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await tester.pumpWidget(_screen(controller));
        await _reachRoundReviewWidget(tester, controller, service);
        await controller.approve();
        // Help can keep the same player. Observe both states before
        // the half-interval prefetch, then verify every subsequent slot.
        Future<void> pumpPresentation() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
          await tester.pump();
        }

        await pumpPresentation();
        expect(controller.phase, RequestPhase.responded);
        final player = tester.widget<LazyQrFramePlayer>(
          find.byType(LazyQrFramePlayer),
        );
        expect(ResponseLimits.maximumCycleFrames, 128);
        expect(player.maximumFrameCount, 219);
        expect(player.frameInterval, const Duration(milliseconds: 167));
        expect(player.source.frameCount, primaryCount);
        expect(service.frameRequests.single.index, 0);
        expect(find.textContaining('Part '), findsNothing);
        expect(find.byKey(const ValueKey('qr-frame-next')), findsNothing);

        Future<void> expectFullCycle(int count, int offset) async {
          final slots = [
            for (var index = 0; index < count; index++) offset + index,
            // The first cycle's playback continues after all of the cycles.
            if (offset == 0)
              for (var index = 0; index < repairFrames; index++)
                repairSlot + index,
          ];
          final start = service.frameRequests.length;
          for (var tick = 0; tick < slots.length; tick++) {
            await tester.pump(const Duration(milliseconds: 167));
            await tester.pump();
          }
          expect(
            service.frameRequests.skip(start).map((request) => request.index),
            [...slots.skip(1), slots.first],
          );
          expect(controller.phase, RequestPhase.responded);
        }

        await expectFullCycle(primaryCount, 0);
        final displayId = controller.response!.displayId;
        final fallback = find.text('Scan not working?');
        await tester.ensureVisible(fallback);
        await tester.tap(fallback);
        await pumpPresentation();
        final count = coarseCounts.isNotEmpty
            ? coarseCounts.first
            : primaryCount;
        final slot = coarseCounts.isNotEmpty ? primaryCount : 0;
        final helpedSource = controller.responseSource!;
        expect(
          tester
              .widget<LazyQrFramePlayer>(find.byType(LazyQrFramePlayer))
              .source
              .frameCount,
          count,
        );
        expect(find.text('Part 1 of $count'), findsOneWidget);
        expect(service.frameRequests.last.index, slot);
        await expectFullCycle(count, slot);
        // Help exposes one coarser cycle without truncating the native slot table.
        controller.advanceResponseQrDensity();
        expect(controller.responseSource, same(helpedSource));
        expect(controller.response!.coarserFrameCounts, coarseCounts);
        expect(controller.response!.displayId, displayId);
        expect(
          service.frameRequests.every(
            (request) => request.displayId == displayId,
          ),
          isTrue,
        );
        expect(fallback.hitTestable(), findsNothing);
        expect(service.approvals, hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
        final closing = controller.close(terminal: true);
        await _pumpWidgetFrames(tester);
        await closing;
      },
    );
  }

  testWidgets('response instruction and plate stay put when help opens', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.reset);

    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) {
        final review = service.defaultRoundReview(id);
        review['projected_response_geometry'] = {
          ...review['projected_response_geometry'] as Map<String, dynamic>,
          'canonical_bytes': ResponseLimits.responseFragmentBytes,
          'fragment_count': 1,
        };
        return review;
      },
    )..installChannel();
    service.transformReply = (method, reply) {
      final value = Map<Object?, Object?>.from(reply as Map);
      if (method == 'finishSharedSpend') {
        value['frameCount'] = 1;
        value['coarserFrameCounts'] = [2, 3];
        value['repairFrameCount'] = 0;
      }
      if (method == 'sharedSpendResponseFrame') {
        final index = value['index'] as int;
        value['count'] = index == 0
            ? 1
            : index < 3
            ? 2
            : 3;
      }
      return value;
    };
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await tester.pumpWidget(_screen(controller));
    await _reachRoundReviewWidget(tester, controller, service);
    await controller.approve();
    await _pumpWidgetFrames(tester);

    // The shared response layout keeps its geometry across density changes.
    final instruction = find.text(ScreenCopy.responseInstruction);
    final plate = find.byKey(const ValueKey('qr-plate-square'));
    final fallback = find.text(ScreenCopy.scanNotWorking);
    expect(find.text('Part 1 of 1').hitTestable(), findsNothing);
    final initialInstruction = tester.getRect(instruction);
    final initialPlate = tester.getRect(plate);
    final heading = find.text(ScreenCopy.signed);
    expect(find.text('Step 2 of 2'), findsNothing);
    final initialHeading = tester.getRect(heading);
    expect(initialHeading.bottom, lessThan(initialPlate.top));
    expect(initialInstruction.top, greaterThan(initialPlate.bottom));

    await tester.tap(fallback);
    await _pumpWidgetFrames(tester);
    expect(find.text('Part 1 of 2'), findsOneWidget);
    expect(tester.getRect(instruction), initialInstruction);
    expect(tester.getRect(plate), initialPlate);
    expect(tester.getRect(heading), initialHeading);
    final helpedSource = controller.responseSource!;
    controller.advanceResponseQrDensity();
    expect(controller.responseSource, same(helpedSource));
    expect(fallback.hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('canonical single round keeps the ordinary payment title', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close();
      controller.dispose();
      await service.dispose();
    });

    await _reachRoundReviewWidget(tester, controller, service);
    await tester.pumpWidget(_screen(controller));
    await tester.pump();

    expect(find.text('Review payment'), findsOneWidget);
    expect(find.text('Review transactions'), findsNothing);
    expect(find.text('Review shielding'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.close();
  });

  testWidgets('independent review and response omit cross-request progress', (
    tester,
  ) async {
    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {...service.defaultRoundReview(id)},
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await tester.pumpWidget(_screen(controller));
    await controller.start();
    await tester.pump();
    expect(find.textContaining('Request '), findsNothing);

    final id = controller.operationId!;
    service.emitScanReady(id);
    await _pumpWidgetFrames(tester);
    expect(find.text('Request 1 of 3'), findsNothing);

    await controller.approve();
    await _pumpWidgetFrames(tester);
    expect(controller.phase, RequestPhase.responded);
    expect(find.text('Signed 1 of 3'), findsNothing);
    expect(find.text('Request 1 of 3'), findsNothing);
    expect(find.text(ScreenCopy.signed), findsOneWidget);

    await controller.hideResponse(completedNormally: true);
    await controller.start();
    await tester.pump();
    expect(controller.phase, RequestPhase.scanning);
    expect(find.text('Request 2 of 3'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await controller.close(terminal: true);
  });

  testWidgets('canonical transparent-funded round keeps the shielding title', (
    tester,
  ) async {
    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) =>
          _shieldingRound(service.defaultRoundReview(id)),
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close();
      controller.dispose();
      await service.dispose();
    });

    await _reachRoundReviewWidget(tester, controller, service);
    await tester.pumpWidget(_screen(controller));
    await tester.pump();

    expect(find.text('Shield funds'), findsOneWidget);
    expect(find.text('Mixed'), findsOneWidget);
    expect(find.text('Ironwood'), findsOneWidget);
    expect(find.byKey(const ValueKey('review-pool-direction')), findsOneWidget);
    expect(find.text('Review payment'), findsNothing);
    expect(find.text('Review transactions'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.close();
  });

  test(
    'canonical voting response keeps signature-specific ambiguity copy',
    () async {
      late final RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => service.votingRoundReview(id),
      )..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });

      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await _flush();
      expect(controller.phase, RequestPhase.reviewing);
      await controller.approve();
      expect(controller.phase, RequestPhase.responded);
      await controller.hideResponse();
      expect(controller.hasUnconfirmedResponse, isTrue);
      expect(
        controller.unconfirmedResponseMessageForCurrent,
        SharedRequestController.unconfirmedVotingSignatureMessage,
      );
      await controller.close(terminal: true);
    },
  );

  test('in-flow concealment retains the logical id for next scan', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel()
      ..transformReply = _retainResponseOnScanCancel;
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close();
      controller.dispose();
      await service.dispose();
    });

    await controller.start();
    final id = controller.operationId!;
    service.emitScanReady(id);
    await _flush();
    await controller.approve();
    await controller.hideResponse(completedNormally: true);

    expect(controller.phase, RequestPhase.idle);
    expect(controller.hasOwner, isTrue);
    expect(controller.canStart, isTrue);
    expect(controller.hasUnconfirmedResponse, isFalse);
    expect(controller.canRedisplayResponse, isFalse);
    await controller.start();
    expect(controller.operationId, id);
    expect(service.starts, [id, id]);
    expect(
      service.concealedResponses.single.displayId,
      sharedSpendFixtureDisplayId,
    );

    await controller.close();
    expect(controller.hasOwner, isTrue);
    expect(service.terminated, isEmpty);
    await controller.close(terminal: true);
    expect(controller.hasOwner, isFalse);
    expect(service.terminated, [id]);
  });

  test('Done retires the independent request before a fresh scan', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    expect(controller.review, isNull);
    await controller.start();
    final first = controller.operationId!;
    service.emitScanReady(first);
    await _flush();
    expect((controller.review as SharedRoundReviewReady).review.memberCount, 1);
    await controller.approve();
    expect(controller.phase, RequestPhase.responded);
    await controller.finishResponsePresentation(completedNormally: true);
    expect(controller.hasOwner, isFalse);
    expect(controller.review, isNull);
    expect(controller.response, isNull);
    expect(service.terminated, [first]);
    await controller.start();
    expect(controller.operationId, isNot(first));
    expect(controller.phase, RequestPhase.scanning);
    service.emitScanReady(controller.operationId!);
    await _flush();
    expect(
      (controller.review as SharedRoundReviewReady)
          .review
          .members
          .single
          .ordinal,
      0,
    );
    expect(service.approvals, [first]);
  });

  test(
    'failed replacement keeps only the response confirmed retained by native',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await _flush();
      await controller.approve();
      await controller.hideResponse();
      service.transformReply = (method, value) => method == 'cancelSigningScan'
          ? {...value as Map, 'retained': true}
          : value;
      await controller.start();
      service.emitError(id, 'native');
      await _flush();
      expect(controller.phase, RequestPhase.idle);
      expect(controller.operationId, id);
      expect(controller.hasOwner, isTrue);
      expect(controller.canRedisplayResponse, isTrue);
      expect(service.approvals, [id]);
      expect(service.terminated, isEmpty);
    },
  );

  test(
    'rescanning a successor for a closed operation gives terminal guidance',
    () async {
      late final RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => {...service.defaultRoundReview(id)},
      )..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });

      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await _flush();
      await controller.approve();
      await controller.hideResponse(completedNormally: true);
      await controller.start();

      service.emitError(id, 'round_continuation_unavailable');
      await _flush();

      expect(controller.phase, RequestPhase.idle);
      expect(
        controller.message,
        const ControllerMessage(
          ControllerMessageCode.roundContinuationUnavailable,
        ),
      );
      expect(
        controller.message?.code,
        isNot(ControllerMessageCode.requestVerificationRetry),
      );
      expect(
        controller.message?.code,
        isNot(ControllerMessageCode.requestVerificationRescan),
      );
      expect(controller.responseFailureCode, 'round_continuation_unavailable');
    },
  );

  testWidgets('same-owner replay restores the signed response presentation', (
    tester,
  ) async {
    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      replayAfterFirstReview: true,
      roundReviewBuilder: (id) => {...service.defaultRoundReview(id)},
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(
          controller: controller,
          accountName: AccountDisplayName.defaultAccount0,
          onExit: () async {},
          onResponseDone: () =>
              controller.hideResponse(completedNormally: true),
          presentationService: _AllowedPresentation(),
        ),
      ),
    );
    await controller.start();
    final id = controller.operationId!;
    service.emitProgress(id, uniqueFragments: 8, expectedFragments: 9);
    await tester.pump();
    expect(controller.uniqueFragments, 8);
    expect(controller.expectedFragments, 9);
    service.emitScanReady(id);
    await tester.pump();
    await tester.pump();
    await controller.approve();
    await _pumpWidgetFrames(tester);

    expect(find.text('Show to Vizor Wallet'), findsOneWidget);
    expect(find.byType(LazyQrFramePlayer), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.actionScanNextRequest), findsNothing);
    expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);
    // Exercise retained-owner replay independently of the terminal Done action.
    await controller.hideResponse(completedNormally: true);
    await tester.pump();
    expect(controller.phase, RequestPhase.idle);

    await controller.start();
    expect(controller.uniqueFragments, 0);
    expect(controller.expectedFragments, 0);
    await tester.pump();
    expect(find.text('Request 2 of 3'), findsNothing);
    expect(
      find.byKey(const ValueKey('shared-scan-context-slot')),
      findsNothing,
    );
    expect(
      tester
          .widget<SharedScanViewport>(find.byType(SharedScanViewport))
          .semanticsMessage,
      ScreenCopy.pointCameraAtRequest,
    );
    service.emitProgress(id, uniqueFragments: 1, expectedFragments: 10);
    await tester.pump();
    expect(controller.phase, RequestPhase.scanning);
    expect(controller.uniqueFragments, 1);
    expect(controller.expectedFragments, 10);
    service.emitScanReady(id);
    await _pumpWidgetFrames(tester);

    expect(find.text('Show to Vizor Wallet'), findsOneWidget);
    expect(find.byType(LazyQrFramePlayer), findsOneWidget);
    expect(service.approvals, [id]);
    expect(
      service.channelCalls.where((call) => call.method == 'finishSharedSpend'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.close(terminal: true);
  });

  test(
    'terminal close retires a retained owner before cancelling its stage',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });

      await _startRetainedSuccessor(controller, service);
      final id = controller.operationId!;
      await controller.close(terminal: true);

      expect(service.cancellations, isEmpty);
      expect(service.terminated, [id]);
      expect(controller.hasOwner, isFalse);
    },
  );

  test('terminal close upgrades an in-flight successor cancellation', () async {
    const firstHandle = sharedSpendFixtureHandle;
    final successorHandle = 'c2' * 32;
    final returnedHandles = <String>[];
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel()
      ..transformReply = (method, reply) {
        if (method != 'startSigningScan') return reply;
        final handle = returnedHandles.isEmpty ? firstHandle : successorHandle;
        returnedHandles.add(handle);
        return {...reply as Map, 'handle': handle};
      };
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await _startRetainedSuccessor(controller, service);
    final id = controller.operationId!;
    expect(returnedHandles, [firstHandle, successorHandle]);
    final cancelStarted = Completer<void>();
    final releaseCancel = Completer<void>();
    service.onCancel = (_) async {
      cancelStarted.complete();
      await releaseCancel.future;
    };

    final cancelling = controller.close();
    await cancelStarted.future;
    final terminal = controller.close(terminal: true);
    final repeatedTerminal = controller.close(terminal: true);
    try {
      expect(controller.phase, RequestPhase.closing);
      expect(controller.hasOwner, isTrue);
      expect(service.cancellations, [id]);
      expect(service.cancelCalls, [(id: id, handle: successorHandle)]);
      expect(service.terminated, isEmpty);
    } finally {
      releaseCancel.complete();
      await Future.wait([cancelling, terminal, repeatedTerminal]);
    }

    expect(service.cancellations, [id]);
    expect(service.cancelCalls, [(id: id, handle: successorHandle)]);
    expect(service.terminated, [id]);
    expect(controller.hasOwner, isFalse);
    final terminalCall = service.channelCalls.singleWhere(
      (call) => call.method == 'terminateSigningOperation',
    );
    expect(terminalCall.arguments, {'version': 1, 'id': id});
  });

  test(
    'closing a failed successor keeps its retained owner until terminal exit',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel()
        ..transformReply = _retainResponseOnScanCancel;
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });

      await _startRetainedSuccessor(controller, service);
      final id = controller.operationId!;
      service.emitError(id, 'resource_limit');
      await _flush();

      expect(controller.phase, RequestPhase.idle);
      expect(controller.hasOwner, isTrue);
      expect(service.cancellations, [id]);
      expect(service.terminated, isEmpty);

      await controller.close();
      expect(controller.phase, RequestPhase.idle);
      expect(controller.hasOwner, isTrue);
      expect(service.cancellations, [id]);
      expect(service.terminated, isEmpty);
      expect(controller.canRedisplayResponse, isTrue);

      await controller.redisplayResponse();
      expect(controller.phase, RequestPhase.responded);
      expect(service.redisplays, hasLength(1));
      final frame = await controller.responseSource!.load(0);
      expect(frame.isClosed, isFalse);
      frame.close();
      await controller.hideResponse();

      await controller.close(terminal: true);
      expect(controller.hasOwner, isFalse);
      expect(service.terminated, [id]);
    },
  );

  test(
    'committed successor review retires the prior response descriptor',
    () async {
      late RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) {
          final review = service.defaultRoundReview(id);
          final content = review['content'] as Map;
          return {
            ...review,
            'content': {
              ...content,
              'members': [
                for (final member in content['members'] as List)
                  {...member as Map, 'ordinal': 0},
              ],
            },
          };
        },
      )..installChannel();
      service.transformReply = (method, value) =>
          method == 'cancelSharedSpendReview'
          ? {...value as Map, 'retained': true}
          : value;
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await _flush();
      await controller.approve();
      await controller.hideResponse();
      expect(controller.canRedisplayResponse, isTrue);
      await controller.start();
      service.emitScanReady(id);
      await _flush();
      expect(controller.phase, RequestPhase.reviewing);
      await controller.close();
      expect(controller.hasOwner, isTrue);
      expect(controller.canRedisplayResponse, isFalse);
      await controller.redisplayResponse();
      expect(service.redisplays, isEmpty);
    },
  );

  test('closing a round review cancels that exact review', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      controller.dispose();
      await service.dispose();
    });

    await controller.start();
    final id = controller.operationId!;
    service.emitScanReady(id);
    await _flush();
    await controller.close();

    expect(service.cancelledReviews, hasLength(1));
    expect(service.cancelledReviews.single.id, id);
    expect(
      service.cancelledReviews.single.binding.reviewId,
      sharedSpendFixtureHandle,
    );
    expect(service.terminated, isEmpty);
  });

  test('adopts a verified replacement owner before approval', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await controller.start();
    final previousId = controller.operationId!;
    service.emitScanReady(previousId);
    await _flush();
    expect(controller.operationId, previousId);
    await controller.approve();
    await controller.hideResponse();
    expect(controller.hasOwner, isTrue);

    final successorHandle = 'c3' * 32;
    service.transformReply = (method, value) {
      if (method == 'startSigningScan') {
        return {
          ...value as Map,
          'replacementCandidate': true,
          'handle': successorHandle,
        };
      }
      if (method == 'acknowledgeSigningScanHidden') {
        return {
          ...service.adoptedReviewReply(_replacementOwnerId),
          'id': previousId,
          'outcome': 'replaced',
        };
      }
      return value;
    };
    await controller.start();
    expect(controller.operationId, previousId);
    service.emitScanReady(previousId, handle: successorHandle);
    await _flush();

    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.operationId, _replacementOwnerId);
    await controller.approve();
    expect(service.approvals, [previousId, _replacementOwnerId]);
    final finish = service.channelCalls.lastWhere(
      (call) => call.method == 'finishSharedSpend',
    );
    expect((finish.arguments as Map)['id'], _replacementOwnerId);
  });

  for (final replay in [false, true]) {
    test(
      'final candidate selects ${replay ? 'replay' : 'replacement'} for the exact owner',
      () async {
        final service = RecordingSharedSpendService(canonicalRound: true)
          ..installChannel();
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        final id = controller.operationId!;
        service.emitScanReady(id);
        await _flush();
        await controller.approve();
        await controller.hideResponse();
        final successorHandle = 'c3' * 32;
        service.transformReply = (method, value) {
          final reply = Map<String, dynamic>.from(value! as Map);
          if (method == 'startSigningScan') {
            reply['replacementCandidate'] = true;
            reply['handle'] = successorHandle;
          } else if (method == 'acknowledgeSigningScanHidden') {
            if (replay) {
              return {
                'version': 1,
                'id': id,
                'outcome': 'replay',
                'ownerId': id,
                'phase': 'response',
                'displayId': sharedSpendFixtureDisplayId,
                'frameCount': 2,
                'coarserFrameCounts': <int>[],
                'repairFrameCount': 0,
              };
            }
            reply['outcome'] = 'replaced';
            reply['ownerId'] = _replacementOwnerId;
          }
          return reply;
        };
        await controller.start();
        expect(controller.phase, RequestPhase.scanning);
        service.emitScanReady(id, handle: successorHandle);
        await _flush();
        expect(
          controller.phase,
          replay ? RequestPhase.responded : RequestPhase.reviewing,
        );
        expect(controller.operationId, replay ? id : _replacementOwnerId);

        expect(service.approvals, [id]);
        final acknowledgements = service.channelCalls
            .where((call) => call.method == 'acknowledgeSigningScanHidden')
            .map((call) {
              final fields = call.arguments as Map;
              expect(fields['version'], 1);
              return (id: fields['id'], handle: fields['handle']);
            })
            .toList();
        expect(acknowledgements, [
          (id: id, handle: sharedSpendFixtureHandle),
          (id: id, handle: successorHandle),
        ]);
        final starts = service.channelCalls
            .where((call) => call.method == 'startSigningScan')
            .map((call) => call.arguments as Map)
            .toList();
        expect(starts, hasLength(2));
        for (final fields in starts) {
          expect(fields['version'], 1);
          expect(fields['id'], id);
        }
        final finish = service.channelCalls.singleWhere(
          (call) => call.method == 'finishSharedSpend',
        );
        expect((finish.arguments as Map)['id'], id);
        expect((finish.arguments as Map)['reviewId'], sharedSpendFixtureHandle);
        expect((finish.arguments as Map)['binding'], sharedSpendFixtureHandle);
        final hidden = service.channelCalls.singleWhere(
          (call) => call.method == 'concealSharedSpendResponse',
        );
        expect(hidden.arguments, {
          'version': 1,
          'id': id,
          'displayId': sharedSpendFixtureDisplayId,
        });
        if (!replay) {
          final currentReview = controller.review;
          service.emitScanReady(id);
          await _flush();
          expect(controller.review, same(currentReview));
          expect(controller.operationId, _replacementOwnerId);
        }
        final owner = replay ? id : _replacementOwnerId;
        await controller.close(terminal: true);
        expect(service.terminated, [owner]);
        expect(service.cancelCalls, isEmpty);
        final terminalCall = service.channelCalls.singleWhere(
          (call) => call.method == 'terminateSigningOperation',
        );
        expect(terminalCall.arguments, {'version': 1, 'id': owner});
        expect(service.approvals, [id]);
      },
    );
  }

  test(
    'final-candidate role cannot be injected into an initial scan',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      service.transformReply = (method, value) => method == 'startSigningScan'
          ? {
              ...Map<String, dynamic>.from(value! as Map),
              'replacementCandidate': true,
            }
          : value;
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      expect(controller.phase, RequestPhase.idle);
      expect(controller.review, isNull);
      expect(service.approvals, isEmpty);
    },
  );
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Future<void> _pumpWidgetFrames(WidgetTester tester) async {
  for (var index = 0; index < 6; ++index) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Object? _retainResponseOnScanCancel(String method, Object? reply) =>
    method == 'cancelSigningScan' ? {...reply as Map, 'retained': true} : reply;

Future<void> _startRetainedSuccessor(
  SharedRequestController controller,
  RecordingSharedSpendService service,
) async {
  await controller.start();
  final id = controller.operationId!;
  service.emitScanReady(id);
  await _flush();
  await controller.approve();
  await controller.hideResponse(completedNormally: true);
  await controller.start();
  expect(controller.operationId, id);
  expect(controller.phase, RequestPhase.scanning);
}

Future<void> _reachRoundReviewWidget(
  WidgetTester tester,
  SharedRequestController controller,
  RecordingSharedSpendService service,
) async {
  await controller.start();
  service.emitScanReady(controller.operationId!);
  await tester.pump();
  await tester.pump();
  expect(controller.phase, RequestPhase.reviewing);
}

Widget _screen(SharedRequestController controller) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: SharedRequestScreen(
    controller: controller,
    accountName: AccountDisplayName.defaultAccount0,
    onExit: () async {},
    presentationService: _AllowedPresentation(),
  ),
);

Map<String, dynamic> _shieldingRound(Map<String, dynamic> source) {
  final content = Map<String, dynamic>.from(source['content'] as Map);
  final member = Map<String, dynamic>.from(
    (content['members'] as List).single as Map,
  );
  final review = Map<String, dynamic>.from(member['review'] as Map);
  final inputs = (review['inputs'] as List)
      .map((value) => Map<String, dynamic>.from(value as Map))
      .toList();
  inputs.singleWhere(
    (input) => input['authorization'] == 'required',
  )['value_zat'] = 900000;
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
    ..['presentation'] = {
      'action': 'shielding',
      'headline_zat': 90000,
      'recipient_count': 0,
    }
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
