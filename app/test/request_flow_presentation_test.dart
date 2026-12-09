import 'package:vizor_vault/core/design/widgets/review_parts.dart'
    show AmountHero, PayeeCard;
import 'package:vizor_vault/core/qr/widgets/lazy_qr_frame_player.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart'
    show ReviewActionAmount;
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'package:vizor_vault/features/signing/review/current_review_parts.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_icon_finders.dart';
import 'support/vault_semantic_finders.dart';

const _capture = bool.fromEnvironment('POLISH3_FLOW_CAPTURE');
const _viewports = <CaptureViewport>[
  (
    name: '375-light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375-dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320-200-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final class _Camera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

final class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

// Only converts public display fixtures. This is not a transaction producer or
// native admission/signing evidence.
Object? _native(Object? value) {
  if (value is List && value.isNotEmpty && value.every((v) => v is int)) {
    return value
        .cast<int>()
        .map((v) => v.toRadixString(16).padLeft(2, '0'))
        .join();
  }
  if (value is List) return value.map(_native).toList();
  if (value is Map) {
    return {
      for (final e in value.entries)
        switch (e.key) {
          'receiver' => 'receiver_hex',
          'memo' => 'memo_hex',
          final k => k,
        }: _native(
          e.value,
        ),
    };
  }
  return value;
}

Map<String, dynamic> _round(
  RecordingSharedSpendService service,
  String id,
  String scenario,
) {
  if (scenario == 'voting-round-2-review') {
    final value = service.votingRoundReview(id);
    return {
      ...value,
      'round_index': 1,
      'roundCount': 2,
      'expected_prefix_digest': '56' * 32,
    };
  }
  final value = service.defaultRoundReview(id);
  if (scenario == 'ordinary-response') return value;
  final fields = spendReviewFields(
    scenario == 'multiple-recipient-review'
        ? 'many-recipients'
        : scenario == 'migration-immediate-single-review'
        ? 'migration-full-precision'
        : 'migration-ironwood-input',
  );
  if (scenario == 'multiple-recipient-review') {
    final outputs = fields['outputs'] as List;
    outputs.removeRange(4, 8);
    (outputs.last as Map)['amount_zat'] = 950000;
    fields['external_payment_zat'] = 40000;
    fields['external_debit_zat'] = 50000;
  }
  final member = Map<String, dynamic>.from(_native(fields) as Map)
    ..['schema_version'] = 3
    ..['transparent_inputs'] = <Object>[]
    ..['scope'] = {'kind': 'single'}
    ..['review_hash'] = sharedSpendFixtureHandle;
  final outputs = (member['outputs'] as List).cast<Map>();
  value['content'] = {
    'fee_zat': member['fee_zat'],
    'fee_above_standard': member['fee_above_standard'],
    'change_index_unusual': member['change_index_unusual'],
    'total_leaving_zat': member['external_debit_zat'],
    'pools': [
      for (final p in (member['pool_balances'] as List).cast<Map>())
        () {
          final external = outputs
              .where(
                (o) => o['pool'] == p['pool'] && o['role'] != 'owned_internal',
              )
              .fold<int>(0, (sum, o) => sum + (o['amount_zat'] as int));
          final owned = (p['output_zat'] as int) - external;
          return {
            'pool': p['pool'],
            'input_zat': p['input_zat'],
            'owned_output_zat': owned,
            'external_output_zat': external,
            'net_zat': ((p['input_zat'] as int) - owned).toString(),
          };
        }(),
    ],
    'members': [
      {
        'global_ordinal': 0,
        'change_index_unusual': member['change_index_unusual'],
        'review': member,
      },
    ],
    'verified_intermediates': <Object>[],
  };
  if (scenario == 'migration-private-round-1-review') {
    value['roundCount'] = 2;
    value['final_round'] = false;
  } else if (scenario == 'migration-private-round-2-review') {
    value['round_index'] = 1;
    value['roundCount'] = 2;
    value['expected_prefix_digest'] = '56' * 32;
    value['final_round'] = true;
  }
  return value;
}

Future<void> _captureAll(
  WidgetTester tester,
  GlobalKey key,
  CaptureViewport viewport,
  String scenario,
  String flow,
) async {
  if (!_capture) return;
  final scroll = tester
      .widget<SingleChildScrollView>(
        find.byKey(const ValueKey('shared-request-scroll')),
      )
      .controller!;
  var segment = 0;
  while (true) {
    await captureDesignSurface(
      tester,
      boundaryKey: key,
      scenario: '$scenario-s${++segment}',
      viewport: viewport,
      devicePixelRatio: 3,
      primaryControls: [
        if (find.byType(SlideToApprove).evaluate().isNotEmpty)
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
        if (find.text('Done').evaluate().isNotEmpty) 'Done',
        if (find.text('Scan next request').evaluate().isNotEmpty)
          'Scan next request',
      ],
      evidence: {
        'flow': flow,
        'screen_id': scenario,
        'segment': segment,
        'scrollOffset': scroll.offset,
        'maxScrollExtent': scroll.position.maxScrollExtent,
        'renderPath': 'SharedRequestScreen production widgets with public display fixtures',
        'nativeAdmissionOrAuthenticationExecuted': false,
        'qrSource': 'existing public response raster; not an operation-generated signature',
      },
    );
    if (scroll.offset >= scroll.position.maxScrollExtent - .5) break;
    scroll.jumpTo(
      (scroll.offset + scroll.position.viewportDimension * .8).clamp(
        0,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final viewport in _viewports) {
    testWidgets('checking status without a loader ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: SharedScanPresentation(
              camera: const ColoredBox(color: Colors.black),
              message: 'Checking this request…',
              verifying: true,
              onCancel: () async {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(findVaultIcon(VaultGlyph.hourglass), findsNothing);
      expect(find.text(ScreenCopy.checkingRequest), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shared-scan-verifying-indicator')),
        findsNothing,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      if (_capture) {
        await captureDesignSurface(
          tester,
          boundaryKey: key,
          scenario: 'ordinary-verifying-s1',
          viewport: viewport,
          devicePixelRatio: 3,
          primaryControls: const ['Cancel'],
          evidence: const {
            'flow': 'Ordinary send',
            'screen_id': 'ordinary-verifying',
            'segment': 1,
            'scrollOffset': 0,
            'maxScrollExtent': 0,
            'renderPath':
                'SharedScanPresentation production widget, reduced motion',
            'nativeAdmissionOrAuthenticationExecuted': false,
          },
        );
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final viewport in _viewports) {
    for (final (scenario, flow) in const [
      ('multiple-recipient-review', 'Batch and multiple recipients'),
      ('migration-immediate-single-review', 'Migration, Immediate and Private'),
      ('migration-private-round-1-review', 'Migration, Immediate and Private'),
      ('migration-private-round-2-review', 'Migration, Immediate and Private'),
      ('voting-round-2-review', 'Voting'),
      ('ordinary-response', 'Ordinary send'),
    ]) {
      testWidgets('polish3 $scenario ${viewport.name}', (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        late final RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) => _round(service, id, scenario),
        )..installChannel();
        final publicQr = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map;
        service.presentationFrame = Map<String, dynamic>.from(
          (publicQr['frames'] as List).single as Map,
        );
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _Camera(),
        );
        final key = GlobalKey();
        await controller.start();
        service.emitScanReady(controller.operationId!);
        await tester.pump();
        await tester.pump();
        expect(controller.phase, RequestPhase.reviewing);
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: SharedRequestScreen(
                controller: controller,
                onExit: () async {},
                presentationService: _Presentation(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final (fullIntent, compactCaption) = switch (scenario) {
          'multiple-recipient-review' => (
            'Slide to send 0.0004 TAZ',
            'Slide to send 0.0004 TAZ',
          ),
          'migration-immediate-single-review' => (
            'Slide to move 142.22500001 TAZ',
            'Move 142.22500001 TAZ',
          ),
          'migration-private-round-1-review' ||
          'migration-private-round-2-review' => (
            'Slide to move 0.0099 TAZ',
            'Move 0.0099 TAZ',
          ),
          'voting-round-2-review' => (
            'Slide to delegate 0.25 TAZ',
            'Delegate 0.25 TAZ',
          ),
          _ => ('Slide to send 0.002 TAZ', 'Slide to send 0.002 TAZ'),
        };
        final slide = tester.widget<SlideToApprove>(
          find.byType(SlideToApprove),
        );
        expect(slide.label, fullIntent);
        expect(slide.compactLabel, compactCaption);
        expect(find.bySemanticsLabel(fullIntent), findsOneWidget);
        final renderedCaption = find
            .descendant(
              of: find.byKey(const ValueKey('slide-to-approve-label')),
              matching: find.byType(RichText),
              matchRoot: true,
            )
            .evaluate()
            .map(
              (element) => (element.widget as RichText).text.toPlainText(
                includeSemanticsLabels: false,
              ),
            )
            .join();
        final amountMatch = RegExp(
          r'^Slide to (?:send|move|protect|delegate) ([0-9]+(?:\.[0-9]+)?) TAZ$',
        ).firstMatch(fullIntent);
        expect(amountMatch, isNotNull);
        final exactAmount = amountMatch!.group(1)!;
        final actionPrefix = fullIntent.substring(
          0,
          fullIntent.indexOf(exactAmount),
        );
        if (scenario.startsWith('migration-')) {
          expect(renderedCaption, ScreenCopy.slideToSign);
          expect(find.byType(CurrentAmountHero), findsNothing);
          final hero = tester.widget<AmountHero>(find.byType(AmountHero));
          expect(hero.amount, exactAmount);
          expect(hero.unit, 'TAZ');
        } else if (scenario == 'voting-round-2-review') {
          expect(renderedCaption, ScreenCopy.slideToSign);
          final hero = tester.widget<AmountHero>(find.byType(AmountHero));
          expect(hero.amount, exactAmount);
          expect(hero.unit, 'TAZ');
        } else if (scenario == 'ordinary-response' ||
            scenario == 'multiple-recipient-review') {
          expect(renderedCaption, ScreenCopy.slideToSign);
          final heroFinder = find.descendant(
            of: find.byKey(const ValueKey('review-headline-number')),
            matching: find.byType(AmountHero),
          );
          final hero = tester.widget<AmountHero>(heroFinder);
          expect(hero.amount, exactAmount);
          expect(hero.unit, 'TAZ');
          expect(
            find.descendant(of: heroFinder, matching: find.text(exactAmount)),
            findsOneWidget,
          );
          expect(
            find.descendant(of: heroFinder, matching: find.text('TAZ')),
            findsOneWidget,
          );
        } else {
          expect(renderedCaption, contains(actionPrefix));
          expect(renderedCaption, contains('TAZ'));
          expect(
            renderedCaption.replaceAll(RegExp(r'[^0-9.]'), ''),
            exactAmount,
          );
          final renderedAmountTokens = find
              .descendant(
                of: find.byKey(const ValueKey('slide-to-approve-label')),
                matching: find.byType(Text),
              )
              .evaluate()
              .map((element) => (element.widget as Text).data)
              .whereType<String>()
              .toList(growable: false);
          if (renderedAmountTokens.length == 2) {
            expect(renderedAmountTokens, [
              '${exactAmount.split('.').first}.',
              exactAmount.split('.').last,
            ]);
          } else {
            expect(renderedAmountTokens, contains(exactAmount));
          }
        }
        if (scenario == 'multiple-recipient-review') {
          expect(find.text('to 4 recipients'), findsOneWidget);
          for (var index = 0; index < 4; index++) {
            final row = vaultControl(
              VaultSemanticIds.reviewOutputSummary(index),
            );
            await tester.ensureVisible(row);
            await tester.pumpAndSettle();
            await tester.tap(row);
            await tester.pumpAndSettle();
            expect(
              vaultControl(VaultSemanticIds.reviewOutputAddress(index)),
              findsOneWidget,
            );
            expect(find.byType(VaultChunkedValue), findsOneWidget);
            await tester.tap(find.text('Back to summary'));
            await tester.pumpAndSettle();
          }
          if (viewport.textScale == 1) {
            final dock = tester.getRect(find.byType(SlideToApprove));
            await tester.ensureVisible(find.text('Tx fee'));
            await tester.pumpAndSettle();
            expect(tester.getRect(find.byType(SlideToApprove)), dock);
            expect(
              tester.getRect(find.text('Tx fee')).bottom,
              lessThan(dock.top),
            );
            await tester.ensureVisible(
              find.bySemanticsIdentifier(VaultSemanticIds.reviewTotalDebit),
            );
            await tester.pumpAndSettle();
            expect(tester.getRect(find.byType(SlideToApprove)), dock);
            expect(
              tester
                  .getRect(
                    find.bySemanticsIdentifier(
                      VaultSemanticIds.reviewTotalDebit,
                    ),
                  )
                  .bottom,
              lessThan(dock.top),
            );
          }
        } else if (scenario == 'migration-immediate-single-review') {
          expect(find.text('Move to Ironwood'), findsOneWidget);
          expect(find.text('Review transfer'), findsNothing);
          expect(find.text('Orchard'), findsOneWidget);
          expect(find.text('Ironwood'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('review-pool-direction')),
            findsOneWidget,
          );
          expect(find.text('Keep'), findsNothing);
        } else if (scenario == 'migration-private-round-1-review' ||
            scenario == 'migration-private-round-2-review') {
          expect(find.text('Review transfer'), findsOneWidget);
          expect(
            tester
                .widget<ReviewActionAmount>(find.byType(ReviewActionAmount))
                .action,
            ScreenCopy.youMove,
          );
          expect(find.text('Keep'), findsNothing);
          expect(
            find.text(
              scenario == 'migration-private-round-1-review'
                  ? 'Request 1 of 2'
                  : 'Request 2 of 2',
            ),
            findsOneWidget,
          );
          expect(findVaultIcon(VaultGlyph.arrowOutward), findsNothing);
          expect(find.text('Stays in'), findsOneWidget);
          expect(find.byType(PayeeCard), findsNothing);
          expect(
            find.byKey(const ValueKey('verified-value-source')),
            findsOneWidget,
          );
        } else if (scenario == 'voting-round-2-review') {
          expect(find.text('Sign vote'), findsOneWidget);
          expect(find.text('Voting power · Round 2 of 2'), findsOneWidget);
          expect(
            find.textContaining('Continues the same delegation'),
            findsNothing,
          );
          expect(find.text('Request 2 of 2'), findsNothing);
          expect(controller.visibleRoundIndex, 1);
          expect(find.text('No funds are sent'), findsOneWidget);
        }
        if (scenario == 'ordinary-response') {
          await controller.approve();
          await tester.pumpAndSettle();
          expect(controller.phase, RequestPhase.responded);
          expect(find.textContaining('Part '), findsNothing);
          expect(find.text(ScreenCopy.scanNotWorking), findsOneWidget);
          expect(find.byKey(const ValueKey('qr-frame-next')), findsNothing);
          expect(find.text(ScreenCopy.signed), findsOneWidget);
          expect(find.textContaining(' .... '), findsNothing);
          expect(find.text('Transaction details'), findsNothing);
        }
        await _captureAll(tester, key, viewport, scenario, flow);
        if (scenario == 'migration-immediate-single-review' ||
            scenario == 'migration-private-round-1-review' ||
            scenario == 'migration-private-round-2-review' ||
            scenario == 'voting-round-2-review') {
          if (scenario != 'voting-round-2-review') {
            final gate = Completer<void>();
            service.onFinish = (id, binding) async {
              await gate.future;
              service.onFinish = null;
              return service.finish(id, binding);
            };
            final signing = controller.approve();
            await tester.pump();
            await tester.pump();
            expect(controller.phase, RequestPhase.authorizing);
            expect(
              find.text(
                ScreenCopy.approvingAmount(
                  ScreenCopy.moveFundsVerb,
                  formatReviewZecAmount(
                    spendReviewFixture(
                          scenario == 'migration-immediate-single-review'
                              ? 'migration-full-precision'
                              : 'migration-ironwood-input',
                        ).internalOutputs
                        .fold<int>(0, (sum, output) => sum + output.amountZat),
                  ),
                ),
              ),
              findsOneWidget,
            );
            if (scenario == 'migration-immediate-single-review') {
              expect(find.text('Approve transfer'), findsNothing);
            }
            expect(find.text('Approve payment'), findsNothing);
            final scroll = tester
                .widget<SingleChildScrollView>(
                  find.byKey(const ValueKey('shared-request-scroll')),
                )
                .controller!;
            scroll.jumpTo(0);
            await tester.pump();
            await _captureAll(
              tester,
              key,
              viewport,
              scenario.replaceFirst('-review', '-authorizing'),
              flow,
            );
            gate.complete();
            await signing;
          } else {
            await controller.approve();
          }
          await tester.pumpAndSettle();
          expect(controller.phase, RequestPhase.responded);
          expect(find.text('Signing request'), findsNothing);
          expect(find.byType(LazyQrFramePlayer), findsOneWidget);
          expect(find.textContaining('Part '), findsNothing);
          expect(find.text(ScreenCopy.scanNotWorking), findsOneWidget);
          expect(find.byKey(const ValueKey('qr-frame-next')), findsNothing);
          final expected = switch (scenario) {
            'migration-immediate-single-review' => ScreenCopy.signed,
            'migration-private-round-2-review' => 'Signed 2 of 2',
            'voting-round-2-review' => ScreenCopy.voteResponseStep(2, 2),
            _ => 'Signed 1 of 2',
          };
          expect(find.text(expected), findsOneWidget);
          final scroll = tester
              .widget<SingleChildScrollView>(
                find.byKey(const ValueKey('shared-request-scroll')),
              )
              .controller!;
          scroll.jumpTo(0);
          await tester.pump();
          await _captureAll(
            tester,
            key,
            viewport,
            scenario.replaceFirst('-review', '-response'),
            flow,
          );
        }
        if (controller.phase == RequestPhase.responded) {
          final displayId = controller.response!.displayId;
          final help = find.text(ScreenCopy.scanNotWorking);
          await tester.ensureVisible(help);
          await tester.tap(help);
          await tester.pumpAndSettle();
          expect(
            find.textContaining(RegExp(r'^Part [12] of 2$')),
            viewport.textScale == 1 ? findsOneWidget : findsNothing,
          );
          expect(controller.responseSource!.frameCount, 2);
          expect(find.byKey(const ValueKey('qr-frame-next')), findsOneWidget);
          expect(controller.response!.displayId, displayId);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        final closing = controller
            .close(terminal: true)
            .whenComplete(() => closed = true);
        for (var tick = 0; tick < 30 && !closed; tick++) {
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(closed, isTrue);
        await closing;
        controller.dispose();
        await service.dispose();
      });
    }
  }
}
