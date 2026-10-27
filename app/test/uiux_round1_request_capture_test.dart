import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/review_route.dart' show ReviewMotion;
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/approval_caption_visibility.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart'
    show loadCaptureFonts, precacheVisibleImages;
import 'support/uiux_round1_capture.dart' show captureCatalogDetailsSheets;
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/transparent_operation_fixtures.dart';
import 'support/linked_tex_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';

const _captureEnabled = bool.fromEnvironment('UIUX_ROUND2_CAPTURE');
const _round4ShieldingDetailsOnly = bool.fromEnvironment(
  'UIUX_ROUND4_SHIELDING_DETAILS_ONLY',
);
const _source = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
final _out = Directory(
  const String.fromEnvironment(
    'VAULT_CAPTURE_DIRECTORY',
    defaultValue: '../artifacts/uiux-polish-round1-20261024/flutter/requests',
  ),
);
final _entries = <String, Map<String, Object?>>{};
final _base = _mainnetReview();

String _hex(List<dynamic> bytes) => bytes
    .cast<int>()
    .map((value) => value.toRadixString(16).padLeft(2, '0'))
    .join();

/// Lossless economic/address projection of the public Mainnet native review.
/// Opaque request bindings remain synthetic; this is not native admission.
Map<String, dynamic> _mainnetReview() {
  final value = jsonDecode(
    File('test/fixtures/spend_v2_review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final native = jsonDecode(
    File('../fixtures/native-vault-v2/mainnet/mainnet-review.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  value['network'] = native['network'];
  value['account_commitment'] = _hex(native['account_commitment'] as List);
  for (final key in [
    'transaction_version',
    'consensus_branch_id',
    'expiry_height',
    'fee_zat',
  ]) {
    value[key] = native[key];
  }
  final pool = native['pool'];
  final existingInputs = value['inputs'] as List;
  value['inputs'] = [
    for (final raw in native['inputs'] as List)
      {
        ...raw as Map,
        'pool': pool,
        'address_source': 'standard',
        'authorization': raw['value_zat'] == 0
            ? 'preauthorized_dummy'
            : 'required',
        'nullifier': _hex(raw['nullifier'] as List),
        'randomized_key': _hex(raw['randomized_key'] as List),
      },
    // The legacy public review lists only required inputs. Keep the synthetic
    // dummy-action presentation slot needed by the current schema-2 decoder.
    ...existingInputs.where(
      (input) => input['authorization'] == 'preauthorized_dummy',
    ),
  ];
  final templates = value['outputs'] as List;
  value['outputs'] = [
    for (var i = 0; i < 2; i++)
      {
          ...templates[i] as Map,
          ...native[i == 0 ? 'external' : 'change'] as Map,
          'pool': pool,
          'receiver_hex': _hex(
            (native[i == 0 ? 'external' : 'change'] as Map)['receiver'] as List,
          ),
          'memo_hex': _hex(
            (native[i == 0 ? 'external' : 'change'] as Map)['memo'] as List,
          ),
        }
        ..remove('receiver')
        ..remove('memo'),
  ];
  return value;
}

Map<String, dynamic> _mainnetProjection(Map<String, dynamic> source) {
  Object? visit(Object? value) {
    if (value is List) return value.map(visit).toList();
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key: entry.key == 'network' ? 'mainnet' : visit(entry.value),
      };
    }
    if (value is String && value.startsWith('utest1')) {
      return ((_base['outputs'] as List).first as Map)['address'];
    }
    if (value is String && value.startsWith('textest1')) {
      return 'tex1cvv5ctuqzq93drk7mdjstgttwz3usdukpcv90r';
    }
    return value;
  }

  return Map<String, dynamic>.from(visit(source)! as Map);
}

typedef _View = ({
  String field,
  Size size,
  double scale,
  Brightness brightness,
});
const _views = <_View>[
  (
    field: 'light',
    size: Size(375, 812),
    scale: 1,
    brightness: Brightness.light,
  ),
  (field: 'dark', size: Size(375, 812), scale: 1, brightness: Brightness.dark),
  (
    field: 'dense_light',
    size: Size(320, 568),
    scale: 2,
    brightness: Brightness.light,
  ),
  (
    field: 'dense_dark',
    size: Size(320, 568),
    scale: 2,
    brightness: Brightness.dark,
  ),
];
typedef _Case = ({
  String id,
  String flow,
  String? fixture,
  bool canonical,
  bool voting,
  bool linked,
  int round,
});
const _cases = <_Case>[
  (
    id: 'ordinary',
    flow: 'Ordinary send',
    fixture: null,
    canonical: false,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'multiple-recipient',
    flow: 'Batch and multiple recipients',
    fixture: 'many-recipients',
    canonical: false,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'batch',
    flow: 'Batch and multiple recipients',
    fixture: null,
    canonical: true,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'batch-forty',
    flow: 'Batch and multiple recipients',
    fixture: null,
    canonical: true,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'linked-tex',
    flow: 'Linked TEX',
    fixture: null,
    canonical: false,
    voting: false,
    linked: true,
    round: 0,
  ),
  (
    id: 'max-send',
    flow: 'Max send review',
    fixture: 'max-no-change',
    canonical: false,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'migration',
    flow: 'Migration, Immediate and Private',
    fixture: 'migration-full-precision',
    canonical: false,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'migration-private-round-1',
    flow: 'Migration, Immediate and Private',
    fixture: 'migration-multiple-outputs',
    canonical: true,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'migration-private-round-2',
    flow: 'Migration, Immediate and Private',
    fixture: 'migration-full-precision',
    canonical: true,
    voting: false,
    linked: false,
    round: 1,
  ),
  (
    id: 'shielding',
    flow: 'Shielding',
    fixture: null,
    canonical: false,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'shielding-multiple-inputs',
    flow: 'Shielding',
    fixture: null,
    canonical: false,
    voting: false,
    linked: false,
    round: 0,
  ),
  (
    id: 'voting',
    flow: 'Voting',
    fixture: null,
    canonical: true,
    voting: true,
    linked: false,
    round: 0,
  ),
  (
    id: 'voting-round-2',
    flow: 'Voting',
    fixture: null,
    canonical: true,
    voting: true,
    linked: false,
    round: 1,
  ),
];

extension on _Case {
  int get shieldingInputs => switch (id) {
    'shielding' => 1,
    'shielding-multiple-inputs' => 3,
    _ => 0,
  };
}

/// Keeps the shared recording fixture intact while varying the shielding input
/// count through the same production event decoder. Source addresses are not
/// part of this presentation contract; these are synthetic input-count cases.
class _ShieldingService implements SharedSpendService {
  _ShieldingService(this.delegate, this.inputCount);
  final RecordingSharedSpendService delegate;
  final int inputCount;

  @override
  Stream<SharedSpendEvent> get events => delegate.events.map((event) {
    if (event is SharedLinkedTexReviewReady) {
      final result = linkedTexReviewResult(handle: sharedSpendFixtureHandle);
      result['review'] = _mainnetProjection(
        result['review'] as Map<String, dynamic>,
      );
      result['lifetime'] = delegate.autoClose
          ? {'kind': 'timed', 'remainingMs': 120000}
          : {'kind': 'untimed'};
      return SharedSpendEvent.fromNative({
        'version': 1,
        'kind': 'sharedSpend',
        'id': event.id,
        'phase': 'review',
        'result': result,
      });
    }
    if (event is! SharedTransparentOperationReviewReady) return event;
    final result = transparentOperationReviewResult(
      presentation: 'shielding',
      handle: sharedSpendFixtureHandle,
    );
    final review = jsonDecode(
      File(
        '../fixtures/transparent-operations/shield-external-mainnet/review.json',
      ).readAsStringSync(),
    ) as Map<String, dynamic>;
    result['review'] = review;
    ((review['transactions'] as List).single
            as Map)['transparent_input_count'] =
        inputCount;
    result['lifetime'] = delegate.autoClose
        ? {'kind': 'timed', 'remainingMs': 120000}
        : {'kind': 'untimed'};
    return SharedSpendEvent.fromNative({
      'version': 1,
      'kind': 'sharedSpend',
      'id': event.id,
      'phase': 'review',
      'result': result,
    });
  });

  @override
  Future<SharedSpendScanSession> start(String id) => delegate.start(id);
  @override
  void prepareAdoptedSession(SharedSpendScanSession session) =>
      delegate.prepareAdoptedSession(session);
  @override
  Future<SharedRoundScanOutcome?> acknowledgeRoundScanHidden(
    String id,
    String handle,
  ) => delegate.acknowledgeRoundScanHidden(id, handle);
  @override
  Future<SharedSpendResponse> finish(String id, SharedRequestBinding binding) =>
      delegate.finish(id, binding);
  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) => delegate.responseFrame(id, response, index);
  @override
  Future<void> cancel(String id, {String? handle}) =>
      delegate.cancel(id, handle: handle);
  @override
  Future<void> acknowledgeHidden(String id, {String? displayId}) =>
      delegate.acknowledgeHidden(id, displayId: displayId);
  @override
  Future<void> concealResponse(String id, String displayId) =>
      delegate.concealResponse(id, displayId);
  @override
  Future<SharedSpendResponse> redisplayResponse(String id) =>
      delegate.redisplayResponse(id);
  @override
  Future<bool> cancelReview(String id, SharedRoundBinding binding) =>
      delegate.cancelReview(id, binding);
  @override
  Future<void> terminate(String id) => delegate.terminate(id);
}

class _Camera implements CameraService {
  _Camera(this.permission);
  final Future<bool> permission;
  @override
  Future<bool> requestPermission() => permission;
}

class _Presentation implements QrPresentationService {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

Map<String, dynamic> _nativeReview(String scenario) {
  Object? convert(Object? value) {
    if (value is List && value.every((byte) => byte is int)) {
      return value
          .cast<int>()
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
    }
    if (value is List) return value.map(convert).toList();
    if (value is Map) {
      return {
        for (final e in value.entries)
          switch (e.key) {
            'receiver' => 'receiver_hex',
            'memo' => 'memo_hex',
            final key => key,
          }: convert(
            e.value,
          ),
      };
    }
    return value;
  }

  return _mainnetProjection({
    for (final e in spendReviewFields(scenario).entries)
      e.key: convert(e.value),
    'scope': {'kind': 'single'},
    'review_hash': _base['review_hash'],
  });
}

Map<String, dynamic> _round(Map<String, dynamic> source, _Case scenario) {
  final result = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  final start = scenario.round * (scenario.voting ? 2 : 1);
  result['round_index'] = scenario.round;
  result['roundCount'] = (scenario.id == 'batch-forty')
      ? 1
      : (scenario.canonical ? 2 : 1);
  result['first_ordinal'] = start;
  result['expected_prefix_digest'] = scenario.round == 0 ? null : '56' * 32;
  final content = result['content'] as Map<String, dynamic>;
  if (!scenario.voting && scenario.id == 'batch-forty') {
    return repeatIndependentRoundMembers(result, count: 40);
  }
  if (!scenario.voting && scenario.id == 'batch') {
    final original = (content['members'] as List).single;
    content['members'] = [original, jsonDecode(jsonEncode(original))];
    content['fee_zat'] = (content['fee_zat'] as int) * 2;
    content['total_leaving_zat'] = (content['total_leaving_zat'] as int) * 2;
    for (final raw in content['pools'] as List) {
      final pool = raw as Map<String, dynamic>;
      for (final field in [
        'input_zat',
        'owned_output_zat',
        'external_output_zat',
      ]) {
        pool[field] = (pool[field] as int) * 2;
      }
      pool['net_zat'] = (int.parse(pool['net_zat'] as String) * 2).toString();
    }
  }
  final members = content['members'] as List;
  for (var i = 0; i < members.length; i++) {
    (members[i] as Map<String, dynamic>)['global_ordinal'] = start + i;
  }
  result['end_ordinal'] = start + members.length;
  result['final_round'] =
      scenario.round > 0 ||
      !(scenario.id.endsWith('round-1') ||
          scenario.id == 'batch' ||
          scenario.id == 'voting');
  return _mainnetProjection(result);
}

class _Rig {
  _Rig(this.scenario, {bool countdown = false}) {
    service = RecordingSharedSpendService(
      review: scenario.fixture == null
          ? _base
          : _nativeReview(scenario.fixture!),
      canonicalRound: scenario.canonical,
      autoClose: countdown,
      roundReviewBuilder: scenario.canonical
          ? (id) => _round(
              scenario.voting
                  ? service.votingRoundReview(id)
                  : service.defaultRoundReview(id),
              scenario,
            )
          : null,
    );
    final publicFrame = jsonDecode(
      File('../fixtures/native-vault/response-display.json').readAsStringSync(),
    ) as Map;
    service.presentationFrame = Map<String, dynamic>.from(
      (publicFrame['frames'] as List).single as Map,
    );
    service.onScanAcknowledge = (_) => verification.future;
    service.onStart = (id) async {
      await scanOwner.future;
      return service.session(id);
    };
    service.onFinish = (id, binding) async {
      await approval.future;
      return service.response(id, binding);
    };
    service.transformReply = (method, value) {
      if (method == 'acknowledgeSigningScanHidden' && scenario.canonical) {
        return verification.future.then((_) => value);
      }
      if (method == 'finishSharedSpend' && countdown) {
        return {
          ...value as Map,
          'lifetime': {'kind': 'timed', 'remainingMs': 59000},
        };
      }
      return value;
    };
    signer = VaultController(CustodyObservationNative());
    app = AppController(
      signer,
      initialStage: AppStage.shell,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      sharedSpendService: _ShieldingService(service, scenario.shieldingInputs),
      requestCameraService: _Camera(permission.future),
      waitForHiddenFrame: () async {},
    );
  }
  final _Case scenario;
  late final RecordingSharedSpendService service;
  late final VaultController signer;
  late final AppController app;
  final verification = Completer<void>();
  final permission = Completer<bool>();
  final scanOwner = Completer<void>();
  final approval = Completer<void>();
  final boundary = GlobalKey();
  final presentation = _Presentation();

  Future<void> mount(
    WidgetTester tester,
    _View view, {
    bool captureOpening = false,
  }) async {
    await app.refreshInventory();
    service.installChannel();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(view.brightness),
          home: ListenableBuilder(
            listenable: app,
            builder: (_, _) => app.stage == AppStage.requestReview
                ? SharedRequestScreen(
                    controller: app.requests,
                    accountName: app.accountDisplayName,
                    cameraBuilder: (_, _) =>
                        const ColoredBox(color: Colors.black),
                    presentationService: presentation,
                    onExit: app.closeRequestReview,
                    onResponseDone: app.completeRequestResponse,
                  )
                : ProductShell(controller: app),
          ),
        ),
      ),
    );
    final opening = app.openRequestReview();
    await _pump(tester);
    expect(app.requests.phase, RequestPhase.permission);
    if (captureOpening) {
      await _capture(
        tester,
        this,
        view,
        '${scenario.id}-permission-pending',
        'waiting for camera permission',
        note: 'Production Flutter permission-pending state. The operating-system permission sheet is deliberately outside host capture.',
      );
    }
    permission.complete(true);
    await _pump(tester);
    expect(app.requests.phase, RequestPhase.authenticating);
    if (captureOpening) {
      await _capture(
        tester,
        this,
        view,
        '${scenario.id}-opening',
        'opening the native scan owner',
        note: 'Production Flutter authenticating/opening state while the native scan-start call is pending; no native prompt or protected read is executed.',
      );
    }
    scanOwner.complete();
    await _pump(tester);
    await opening;
    await _pump(tester);
    expect(app.requests.phase, RequestPhase.scanning);
  }

  Future<void> review(WidgetTester tester) async {
    if (!verification.isCompleted) verification.complete();
    await _pump(tester);
    if (!scenario.canonical) {
      if (scenario.shieldingInputs > 0) {
        service.emitTransparentOperationReview(
          app.requests.operationId!,
          presentation: 'shielding',
        );
      } else if (scenario.linked) {
        service.emitLinkedTexReview(app.requests.operationId!);
      } else {
        service.emitReview(app.requests.operationId!, remainingMs: 120000);
      }
    }
    await _pump(tester);
    expect(app.requests.phase, RequestPhase.reviewing);
    if (scenario.shieldingInputs > 0) {
      final ready =
          app.requests.review! as SharedTransparentOperationReviewReady;
      expect(ready.review.transactions, hasLength(1));
      expect(
        ready.review.transactions.single.transparentInputCount,
        scenario.shieldingInputs,
      );
      expect(ready.review.recipient, isNull);
      expect(find.text('Review shielding'), findsOneWidget);
      final approvalLabel = find.byKey(
        const ValueKey('slide-to-approve-label'),
      );
      final textScale = MediaQuery.of(tester.element(approvalLabel)).textScaler
          .scale(1);
      expect(
        visibleApprovalCaption(tester.widget<Text>(approvalLabel)),
        textScale >= 2 ? 'Shield' : 'Slide to shield',
      );
      expect(find.bySemanticsLabel('Slide to shield'), findsOneWidget);
      expect(find.text('Becomes private'), findsOneWidget);
    }
  }

  Future<void> dispose(WidgetTester tester) async {
    if (!permission.isCompleted) permission.complete(true);
    if (!scanOwner.isCompleted) scanOwner.complete();
    if (!verification.isCompleted) verification.complete();
    if (!approval.isCompleted) approval.complete();
    await _pump(tester);
    if (app.stage == AppStage.requestReview) {
      final closing = app.closeRequestReview();
      await _pump(tester);
      await closing;
    }
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    signer.dispose();
    await service.dispose();
  }
}

Future<void> _pump(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 5));
  }
}

void _viewport(WidgetTester tester, _View view) {
  tester.view
    ..physicalSize = view.size * 3
    ..devicePixelRatio = 3
    ..padding = const FakeViewPadding(top: 141, bottom: 102)
    ..viewPadding = const FakeViewPadding(top: 141, bottom: 102);
  tester.platformDispatcher
    ..platformBrightnessTestValue = view.brightness
    ..textScaleFactorTestValue = view.scale
    ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.view.resetPadding();
    tester.view.resetViewPadding();
    tester.platformDispatcher.clearAllTestValues();
  });
}

String _title(WidgetTester tester) {
  if (find.byType(BottomSheet).evaluate().isNotEmpty) {
    return 'Details for support';
  }
  for (final candidate in [
    'Could not open this request',
    'This payment can’t be signed here',
    'This payment can\'t be signed here',
    'Protected storage is missing',
    'Your wallet data didn\'t pass its check',
    'Show to your wallet app',
    'Delegate voting power',
    'Review transactions',
    'Review migration',
    'Review shielding',
    'Review payment',
    'Ready to sign',
    'Scan request',
  ]) {
    if (find.text(candidate).evaluate().isNotEmpty) return candidate;
  }
  return 'Vizor Vault';
}

Future<void> _capture(
  WidgetTester tester,
  _Rig rig,
  _View view,
  String id,
  String state, {
  String? note,
  bool whole = true,
}) async {
  final files = <String>[];
  final offsets = <double>[];
  final scrollFinder = find.byType(BottomSheet).evaluate().isEmpty
      ? find.byType(Scrollable)
      : find.descendant(
          of: find.byType(BottomSheet).last,
          matching: find.byType(Scrollable),
        );
  final scrolls = scrollFinder
      .evaluate()
      .map((e) => (e as StatefulElement).state)
      .whereType<ScrollableState>()
      .toList();
  final position = scrolls
      .where((s) => s.position.maxScrollExtent > 0)
      .firstOrNull
      ?.position;
  if (whole && position != null) {
    position.jumpTo(0);
    await _pump(tester);
  }
  for (var segment = 1; segment <= 1024; segment++) {
    await precacheVisibleImages(tester);
    await _pump(tester);
    final exception = tester.takeException();
    expect(exception, isNull, reason: '$id / ${view.field} layout');
    if (segment == 1 && state.startsWith('response QR')) {
      expect(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is QrMatrixPainter,
        ),
        findsOneWidget,
      );
    }
    final file = '$id-${view.field}-s$segment.png';
    final media = MediaQuery.of(tester.element(find.byType(Scaffold).first));
    expect(media.padding.top, 47);
    expect(media.padding.bottom, 34);
    expect(media.viewPadding.top, 47);
    expect(media.viewPadding.bottom, 34);
    final render =
        rig.boundary.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await render.toImage(pixelRatio: 3);
      expect(image.width, view.size.width * 3);
      expect(image.height, view.size.height * 3);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      File('${_out.path}/$file').writeAsBytesSync(bytes.buffer.asUint8List());
      File('${_out.path}/$file.json').writeAsStringSync(
        jsonEncode({
          'synthetic_only': true,
          'source_revision': _source,
          'device_pixel_ratio': 3,
          'logical_width': view.size.width,
          'logical_height': view.size.height,
          'pixel_width': image.width,
          'pixel_height': image.height,
          'text_scale': view.scale,
          'safe_area': {
            'top': media.padding.top,
            'bottom': media.padding.bottom,
          },
          'scroll_offset': position?.pixels ?? 0,
          'scroll_max': position?.maxScrollExtent ?? 0,
          'scroll_extent_after': position?.extentAfter ?? 0,
          'screen_id': id,
          'segment': segment,
          'native_phase': rig.app.requests.phase.name,
          'approval_progress': find.byType(ReviewMotion).evaluate().isEmpty
              ? null
              : tester
                    .widget<ReviewMotion>(find.byType(ReviewMotion))
                    .progress
                    .value,
        }),
      );
      image.dispose();
    });
    files.add(file);
    offsets.add(position?.pixels ?? 0);
    if (!whole || position == null || position.extentAfter < .5) break;
    final next = (position.pixels + position.viewportDimension * .8).clamp(
      0.0,
      position.maxScrollExtent,
    );
    expect(
      next,
      greaterThan(position.pixels),
      reason: 'scroll coverage must advance',
    );
    position.jumpTo(next);
    await _pump(tester);
    if (segment == 1024) {
      fail('Whole-scroll capture exceeds 1024 ordered segments: $id');
    }
  }
  final key = '${rig.scenario.flow}/$id';
  final entry = _entries.putIfAbsent(
    key,
    () => {
      'flow': rig.scenario.flow,
      'step': _entries.length + 1,
      'screen_id': id,
      'state': state,
      'title': _title(tester),
      'note': note ?? 'Production SharedRequestScreen/controller with public synthetic fixtures; no native authentication executed.',
      'synthetic_only': true,
      'render_path': 'SharedRequestScreen / AppController',
      'device_pixel_ratio': 3,
      'fixture_provenance': {
        'kind': rig.scenario.id == 'batch-forty'
            ? 'synthetic_render_only_40_members'
            : rig.scenario.shieldingInputs > 0
            ? 'public_mainnet_shielding_review_with_test_only_lifecycle'
            : 'public_mainnet_economic_review_projection_with_synthetic_bindings',
        'native_request_admission': 'not_run',
        'native_signing': 'not_run',
        'optical_or_capacity_measurement': 'not_run',
        'base_review':
            '../fixtures/native-vault-v2/mainnet/mainnet-review.json',
        'response_raster': '../fixtures/native-vault/response-display.json',
        'response_raster_scope':
            'public stand-in for QR geometry; not this request response',
      },
    },
  );
  entry[view.field] = files.first;
  entry['${view.field}_segments'] = files;
  entry['${view.field}_scroll_offsets'] = offsets;
  entry['${view.field}_whole_extent'] = whole;
  final details = await captureCatalogDetailsSheets(
    tester,
    screenId: id,
    viewportSize: view.size,
    devicePixelRatio: 3,
    snapshot: (scenario) async {
      await precacheVisibleImages(tester);
      await _pump(tester);
      final media = MediaQuery.of(tester.element(find.byType(Scaffold).first));
      expect(media.padding.top, 47);
      expect(media.viewPadding.top, 47);
      expect(media.padding.bottom, anyOf(34, 48));
      expect(media.viewPadding.bottom, media.padding.bottom);
      final render =
          rig.boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final file = '$scenario-${view.field}.png';
      await tester.runAsync(() async {
        final image = await render.toImage(pixelRatio: 3);
        expect(image.width, view.size.width * 3);
        expect(image.height, view.size.height * 3);
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        File('${_out.path}/$file').writeAsBytesSync(bytes.buffer.asUint8List());
        File('${_out.path}/$file.json').writeAsStringSync(
          jsonEncode({
            'synthetic_only': true,
            'source_revision': _source,
            'device_pixel_ratio': 3,
            'logical_width': view.size.width,
            'logical_height': view.size.height,
            'pixel_width': image.width,
            'pixel_height': image.height,
            'text_scale': view.scale,
            'safe_area': {
              'top': media.padding.top,
              'bottom': media.padding.bottom,
            },
            'view_padding': {
              'top': media.viewPadding.top,
              'bottom': media.viewPadding.bottom,
            },
            'screen_id': id,
            'details_sheet_variant': true,
            'native_phase': rig.app.requests.phase.name,
          }),
        );
        image.dispose();
      });
      return file;
    },
  );
  if (details.isNotEmpty) {
    final detailsByViewport = entry['details_sheets'] is Map<String, Object?>
        ? entry['details_sheets']! as Map<String, Object?>
        : <String, Object?>{};
    detailsByViewport[view.field] = details;
    entry['details_sheets'] = detailsByViewport;
  }
  _writeManifest();
}

void _writeManifest() {
  const fixtureNote =
      'Mainnet public-fixture review projection; synthetic binding/lifecycle service. Render-only: no native request admission, signing or capacity measurement.';
  File('${_out.path}/manifest.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'schema': 'vizor-vault.screen-catalog.v1',
      'generated': DateTime.now().toUtc().toIso8601String(),
      'source_revision': _source,
      'synthetic_only': true,
      'part': 'B: request lifecycle, flows 7–12, and Shielding',
      'viewports': [
        for (final v in _views)
          {
            'field': v.field,
            'width': v.size.width,
            'height': v.size.height,
            'text_scale': v.scale,
            'device_pixel_ratio': 3,
          },
      ],
      'segment_contract': 'The base field selects segment 1; <field>_segments lists every viewport PNG in top-to-bottom order with overlap. Read all segments for complete scroll coverage.',
      'counts': {
        'entries': _entries.length,
        'rendered': _entries.values.where((e) => e.containsKey('light')).length,
        'missing': _entries.values
            .where((e) => e.containsKey('missing'))
            .length,
      },
      'entries': [
        for (final entry in _entries.values)
          {
            ...entry,
            'note':
                '${entry['note'] ?? 'No production screen was rendered.'} $fixtureNote',
          },
      ],
    }),
  );
}

String _reviewId(_Case scene) =>
    scene.id == 'ordinary' ? 'ordinary-send-review' : '${scene.id}-review';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (!_captureEnabled) {
    testWidgets(
      'captures the request lifecycle catalog (enable UIUX_ROUND2_CAPTURE)',
      (_) async {},
      skip: true,
    );
    return;
  }
  setUpAll(() async {
    _out.createSync(recursive: true);
    await loadCaptureFonts();
    // The general test bootstrap selects Testnet for older fixtures. This
    // catalogue explicitly restores the production Mainnet presentation state.
    const channel = MethodChannel('com.chainapsis.seal/native');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method != 'networkState' || call.arguments != null) {
        throw MissingPluginException();
      }
      return {'version': 1, 'network': 1, 'epoch': 3};
    });
    await verifyNativeSignerNetwork();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  if (_round4ShieldingDetailsOnly) {
    for (final view in _views) {
      for (final scene in _cases.where((scene) => scene.shieldingInputs > 0)) {
        testWidgets('round 4 shielding details ${scene.id} ${view.field}', (
          tester,
        ) async {
          _viewport(tester, view);
          final rig = _Rig(scene);
          await rig.mount(tester, view);
          rig.service.emitScanReady(
            rig.app.requests.operationId!,
            remainingMs: 120000,
          );
          await _pump(tester);
          await rig.review(tester);

          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.tap(details);
          await tester.pumpAndSettle();
          expect(find.text('Transparent inputs'), findsOneWidget);
          expect(find.text('${scene.shieldingInputs}'), findsOneWidget);
          expect(find.text('Shielded output'), findsOneWidget);
          await _capture(
            tester,
            rig,
            view,
            '${scene.id}-details',
            '${scene.shieldingInputs} transparent input(s) in one transaction / support details',
            note: 'Round 4 changed-label recapture of the production shielding support sheet. Both bottom-inset variants and the full sheet extent are included.',
          );
          await rig.dispose(tester);
        });
      }
    }
    return;
  }

  for (final view in _views) {
    for (final scene in _cases) {
      testWidgets('catalog requests ${scene.id} ${view.field}', (tester) async {
        _viewport(tester, view);
        final rig = _Rig(scene);
        await rig.mount(tester, view, captureOpening: true);
        await _capture(tester, rig, view, '${scene.id}-scan', 'scan ready');
        rig.service.emitProgress(
          rig.app.requests.operationId!,
          uniqueFragments: 3,
          expectedFragments: 17,
          remainingMs: 120000,
        );
        await _pump(tester);
        await _capture(
          tester,
          rig,
          view,
          '${scene.id}-progress',
          'frame progress',
        );
        rig.service.emitScanReady(
          rig.app.requests.operationId!,
          remainingMs: 120000,
        );
        await _pump(tester);
        expect(rig.app.requests.phase, RequestPhase.verifying);
        await _capture(tester, rig, view, '${scene.id}-verifying', 'verifying');
        await rig.review(tester);
        await _capture(
          tester,
          rig,
          view,
          _reviewId(scene),
          'review',
          note: scene.shieldingInputs == 0
              ? null
              : '${scene.shieldingInputs} transparent input(s), one transaction, own shielded output. The production contract exposes input counts, not individual source t-addresses; synthetic presentation evidence only.',
        );
        if (scene.shieldingInputs > 0) {
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.tap(details);
          await tester.pumpAndSettle();
          expect(find.text('Transparent inputs'), findsOneWidget);
          expect(find.text('${scene.shieldingInputs}'), findsOneWidget);
          expect(find.text('Shielded output'), findsOneWidget);
          await _capture(
            tester,
            rig,
            view,
            '${scene.id}-details',
            '${scene.shieldingInputs} transparent input(s) in one transaction / support details',
            note: 'Actual production shielding support sheet; input counts and the owned Shielded output are visible, individual source addresses are not disclosed by this model.',
          );
          await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsNothing);
        }
        if (scene.voting) {
          final details = vaultControl(
            VaultSemanticIds.reviewDelegationDetails,
          );
          await tester.ensureVisible(details);
          await tester.tap(details);
          await tester.pumpAndSettle();
          await _capture(
            tester,
            rig,
            view,
            scene.round == 0 ? 'voting-multi-bundle' : '${scene.id}-details',
            'expanded voting support facts and all bundle members',
          );
          await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsNothing);
        }
        final slide = find.byKey(const ValueKey('slide-to-approve-control'));
        await tester.ensureVisible(slide);
        await _pump(tester);
        final rect = tester.getRect(slide);
        final drag = await tester.startGesture(
          Offset(rect.left + 28, rect.center.dy),
        );
        await drag.moveBy(Offset(rect.width * .42, 0));
        await _pump(tester);
        expect(rig.app.requests.phase, RequestPhase.reviewing);
        expect(
          tester.widget<ReviewMotion>(find.byType(ReviewMotion)).progress.value,
          inExclusiveRange(.1, .9),
          reason: 'the actual approval knob must be mid-drag',
        );
        expect(rig.service.approvals, isEmpty);
        await _capture(
          tester,
          rig,
          view,
          '${scene.id}-slide',
          'mid-slide',
          whole: false,
        );
        await drag.up();
        await _pump(tester);
        final approval = rig.app.requests.approve();
        await _pump(tester);
        expect(rig.app.requests.phase, RequestPhase.authorizing);
        await _capture(
          tester,
          rig,
          view,
          '${scene.id}-signing',
          'authorizing / signing',
          note: 'Flutter has one pending signing state while the finish RPC waits for native approval and signing. The OS credential UI is not captured.',
        );
        rig.approval.complete();
        await _pump(tester);
        await approval;
        expect(rig.app.requests.phase, RequestPhase.responded);
        await _pump(tester);
        await _capture(
          tester,
          rig,
          view,
          '${scene.id}-response',
          'response QR',
          note: 'Actual response UI; non-blank frozen public native-vault QR illustrates geometry, not a generated response or successful native signature for this request. Auto-close off.',
        );
        final continues = rig.app.requests.responseHasNextRound;
        await tester.tap(
          vaultControl(
            continues
                ? VaultSemanticIds.actionScanNextRequest
                : VaultSemanticIds.responseDone,
          ),
        );
        await _pump(tester);
        expect(rig.app.requests.hasUnconfirmedResponse, isFalse);
        if (continues) {
          expect(rig.app.stage, AppStage.requestReview);
          expect(rig.app.requests.phase, RequestPhase.scanning);
          await _capture(
            tester,
            rig,
            view,
            '${scene.id}-next-round-scan',
            'next-round scan through the current Scan next request action',
            note: 'Actual completeRequestResponse callback retains the native operation and opens its successor scan. No Home transition is invented.',
          );
          await _capture(
            tester,
            rig,
            view,
            '${scene.id}-done',
            'continued to successor scan; final Home belongs to the final round',
            note: 'Historical screen_id retained. Current non-final rounds show Scan next request, not Done or Home.',
          );
        } else {
          expect(rig.app.stage, AppStage.shell);
          expect(find.byType(SharedRequestScreen), findsNothing);
          await _capture(
            tester,
            rig,
            view,
            '${scene.id}-done',
            'Home after Done',
            note: 'The real final-response callback returns to Home with no unconfirmed-response card.',
          );
        }
        await rig.dispose(tester);
      });

      testWidgets('catalog countdown ${scene.id} ${view.field}', (
        tester,
      ) async {
        _viewport(tester, view);
        final rig = _Rig(scene, countdown: true);
        await rig.mount(tester, view);
        rig.service.emitScanReady(
          rig.app.requests.operationId!,
          remainingMs: 120000,
        );
        await _pump(tester);
        await rig.review(tester);
        rig.approval.complete();
        final approval = rig.app.requests.approve();
        await _pump(tester);
        await approval;
        expect(find.textContaining('QR closes in'), findsOneWidget);
        await _capture(
          tester,
          rig,
          view,
          '${scene.id}-response-countdown',
          'response QR / auto-close on',
          note: 'Same production response with a timed 59-second native lifetime; no setting or timer behavior changed.',
        );
        await rig.dispose(tester);
      });
    }

    for (final failure
        in <({String id, NativeFailure? error, String? event, bool signing})>[
          (
            id: 'ordinary-closed',
            error: const NativeFailure('inactive'),
            event: 'revoked',
            signing: false,
          ),
          (
            id: 'ordinary-expired',
            error: const NativeFailure('expired'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-cancelled',
            error: const NativeFailure('cancelled'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-denied',
            error: const NativeFailure('denied'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-camera-permission',
            error: const NativeFailure('camera_permission'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-wrong-network',
            error: const NativeFailure('network_mismatch'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-over-limit',
            error: const NativeFailure('resource_limit'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-sapling-unsupported',
            error: const NativeFailure('unsupported_address'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-custody-access',
            error: const CustodyFault.missing(),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-verification-failed',
            error: const NativeFailure('native'),
            event: null,
            signing: false,
          ),
          (
            id: 'ordinary-signing-stopped',
            error: const NativeFailure('denied'),
            event: null,
            signing: true,
          ),
          (
            id: 'ordinary-response-unavailable',
            error: const NativeFailure('invalid_response'),
            event: null,
            signing: true,
          ),
        ]) {
      testWidgets('catalog ${failure.id} ${view.field}', (tester) async {
        _viewport(tester, view);
        final rig = _Rig(_cases.first);
        await rig.mount(tester, view);
        if (failure.signing) {
          rig.service.emitScanReady(
            rig.app.requests.operationId!,
            remainingMs: 120000,
          );
          await _pump(tester);
          await rig.review(tester);
          rig.service.onFinish = (_, _) async => throw failure.error!;
          final finishing = rig.app.requests.approve();
          await _pump(tester);
          await finishing;
        } else {
          if (failure.event == 'revoked') {
            rig.service.emitRevoked(rig.app.requests.operationId!);
          } else {
            rig.service.emitError(
              rig.app.requests.operationId!,
              failure.error is CustodyFault
                  ? 'custody_missing'
                  : failure.error!.code,
            );
          }
          await _pump(tester);
        }
        await _capture(
          tester,
          rig,
          view,
          failure.id,
          'typed refusal',
          note:
              'Exact production error title, body and next actions from ${failure.error!.code}; internal reference codes are not added to the screen.',
        );
        await rig.dispose(tester);
      });
    }
  }
  tearDownAll(() {
    for (final (flow, id, reason) in [
      (
        'Linked TEX',
        'linked-tex-recovery',
        'No distinct recovery review route exists. Retained and continuation requests use the ordinary Review payment route captured above; no invented phase-one/phase-two page.',
      ),
      (
        'Migration, Immediate and Private',
        'migration-timing',
        'No standalone completion-timing page exists: Vault does not schedule, prove or broadcast. Timing is a dependent-review fact, not a product destination.',
      ),
    ]) {
      _entries['$flow/$id'] = {
        'flow': flow,
        'step': _entries.length + 1,
        'screen_id': id,
        'state': 'not a standalone product screen',
        'title': 'Not a separate screen',
        'missing': reason,
      };
    }
    // Existing placeholders refer to these same production reviews, not extra pages.
    for (final (flow, id, source) in [
      (
        'Migration, Immediate and Private',
        'migration-rounds',
        'migration-private-round-2-review',
      ),
    ]) {
      final original = _entries['$flow/$source'];
      if (original != null) {
        _entries['$flow/$id'] = {
          ...original,
          'screen_id': id,
          'state': 'round/member review',
          'note': 'Current product review for ordered members/rounds; no standalone round-selection page exists.',
        };
      }
    }
    for (final scene in _cases) {
      final original = _entries['${scene.flow}/${scene.id}-signing'];
      if (original != null) {
        _entries['${scene.flow}/${scene.id}-authorizing'] = {
          ...original,
          'screen_id': '${scene.id}-authorizing',
          'state': 'waiting for native approval',
          'note': 'The production authorizing phase keeps the review visible during both credential approval and signing. This references that same Flutter surface; there is no invented standalone Signing page or OS prompt image.',
        };
      }
    }
    _writeManifest();
  });
}
