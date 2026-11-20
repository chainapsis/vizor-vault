import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/one_time_address_verification_service.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/task_components.dart';

import 'account_service_test.dart' show fixture;

import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/request_phase.dart';
import 'package:vault/ui/review_route.dart' show ReviewMotion;
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart'
    show loadCaptureFonts, precacheVisibleImages;
import 'support/uiux_round1_capture.dart' show captureCatalogDetailsSheets;
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';

const _captureEnabled = bool.fromEnvironment('UIUX_ROUND2_CAPTURE');
const _rulesCapture = bool.fromEnvironment('VAULT_CAPTURE_RULES');
const _canvasFinalCapture = bool.fromEnvironment('VAULT_CANVAS_FINAL_CAPTURE');
final _captureFilter =
    const String.fromEnvironment('UIUX_ROUND2_CAPTURE_FILTER')
        .split(',')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
const _source = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
const _productSourceRevision = String.fromEnvironment(
  'VAULT_PRODUCT_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
const _harnessSourceRevision = String.fromEnvironment(
  'VAULT_HARNESS_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
final _out = Directory(
  const String.fromEnvironment(
    'VAULT_CAPTURE_DIRECTORY',
    defaultValue: '../artifacts/uiux-polish-round1-20261024/flutter/requests',
  ),
);
final _entries = <String, Map<String, Object?>>{};
final _base = Map<String, dynamic>.from(
  ((jsonDecode(
                File('test/fixtures/signing_round_schema2_review.json')
                    .readAsStringSync(),
              ) as Map)['content']['members']
              as List)
          .first['review']
      as Map,
);

typedef _View = ({
  String field,
  Size size,
  double scale,
  Brightness brightness,
});
const _views = <_View>[
  (
    field: 'light',
    size: _rulesCapture ? Size(393, 852) : Size(390, 844),
    scale: 1,
    brightness: Brightness.light,
  ),
  (
    field: 'dark',
    size: _rulesCapture ? Size(393, 852) : Size(390, 844),
    scale: 1,
    brightness: Brightness.dark,
  ),
  (
    field: 'dense_light',
    size: Size(320, 740),
    scale: 2,
    brightness: Brightness.light,
  ),
  (
    field: 'dense_dark',
    size: Size(320, 740),
    scale: 2,
    brightness: Brightness.dark,
  ),
];
final _captureViews = <_View>[
  ..._views.take(_canvasFinalCapture && !_rulesCapture ? 2 : _views.length),
];
typedef _Case = ({
  String id,
  String flow,
  String? fixture,
  bool canonical,
  bool voting,
  int round,
});
const _cases = <_Case>[
  (
    id: 'ordinary',
    flow: 'Ordinary send',
    fixture: null,
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'max-send',
    flow: 'Max send review',
    fixture: 'max-no-change',
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'batch',
    flow: 'Batch and multiple recipients',
    fixture: null,
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'migration-private-round-2',
    flow: 'Migration, Immediate and Private',
    fixture: 'migration-full-precision',
    canonical: true,
    voting: false,
    round: 1,
  ),
  (
    id: 'plain-transparent',
    flow: 'Transparent payment',
    fixture: '@output-roles/plain-t-mainnet.native-review.json',
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'tex',
    flow: 'Linked TEX',
    fixture: '@signing_round_owned_transparent_review.json',
    canonical: true,
    voting: false,
    round: 1,
  ),
  (
    id: 'one-time-input',
    flow: 'One-time input',
    fixture: '@signing_round_one_time_mixed_review.json',
    canonical: true,
    voting: false,
    round: 0,
  ),
];

// The approved 2078 unit needs the actual request surface and its real sheet,
// including the review kinds previously illustrated only as body components.
const _reviewPolishCases = <_Case>[
  ..._cases,
  (
    id: 'multiple-recipients',
    flow: 'Multiple recipients',
    fixture: 'many-recipients',
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'migration-single',
    flow: 'Migration',
    fixture: '@output-roles/orchard-to-ironwood-mainnet.native-review.json',
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'internal-move',
    flow: 'Internal move',
    fixture: 'migration-orchard-output',
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'shielding',
    flow: 'Shielding',
    fixture: null,
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'owned-external',
    flow: 'Own external address',
    fixture: '@output-roles/self-mainnet.native-review.json',
    canonical: true,
    voting: false,
    round: 0,
  ),
  (
    id: 'voting-single',
    flow: 'Voting',
    fixture: null,
    canonical: true,
    voting: true,
    round: 0,
  ),
  (
    id: 'voting-multi',
    flow: 'Voting',
    fixture: null,
    canonical: true,
    voting: true,
    round: 0,
  ),
  (
    id: 'voting-next-round',
    flow: 'Voting',
    fixture: null,
    canonical: true,
    voting: true,
    round: 1,
  ),
];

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
    if (value is List &&
        value.isNotEmpty &&
        value.every((byte) => byte is int)) {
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

  return {
    for (final e in spendReviewFields(scenario).entries)
      e.key: convert(e.value),
    'scope': {'kind': 'single'},
    'review_hash': _base['review_hash'],
  };
}

Map<String, dynamic> _round(Map<String, dynamic> source, _Case scenario) {
  final result = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  final start = scenario.round * (scenario.voting ? 2 : 1);
  result['round_index'] = scenario.round;
  result['roundCount'] = (scenario.id == 'batch-forty')
      ? 1
      : (scenario.id == 'batch' || scenario.round > 0 ? 2 : 1);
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
  return result;
}

final class _PublicVerificationPreference
    implements OneTimeAddressVerificationService {
  @override
  Future<OneTimeAddressVerificationPreference> read() async =>
      const OneTimeAddressVerificationPreference(enabled: false);
  @override
  Future<OneTimeAddressVerificationPreference> set({
    required bool enabled,
  }) async => throw StateError('Capture does not change preferences');
}

class _Rig {
  _Rig(this.scenario, {bool countdown = false, this.displayAlias}) {
    service = RecordingSharedSpendService(
      review: scenario.id == 'shielding'
          ? jsonDecode(
              File('test/fixtures/spend_v2_review.json').readAsStringSync(),
            ) as Map<String, dynamic>
          : scenario.fixture == null || scenario.fixture!.startsWith('@')
          ? _base
          : _nativeReview(scenario.fixture!),
      canonicalRound: scenario.canonical,
      autoClose: countdown,
      roundReviewBuilder: scenario.canonical
          ? (id) => scenario.fixture?.startsWith('@') == true
                ? (jsonDecode(
                      File('test/fixtures/${scenario.fixture!.substring(1)}')
                          .readAsStringSync(),
                    ) as Map<String, dynamic>
                    ..['operation_id'] = id
                    ..['review_binding'] = sharedSpendFixtureHandle)
                : _round(
                    scenario.voting
                        ? service.votingRoundReview(
                            id,
                            memberCount: scenario.id == 'voting-single' ? 1 : 2,
                          )
                        : scenario.id == 'shielding'
                        ? shieldingRoundForDisplay(
                            service.defaultRoundReview(id),
                          )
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
      oneTimeAddressVerificationService: _PublicVerificationPreference(),
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      sharedSpendService: service,
      accountService: RecordingAccountService()
        ..onReveal = (() async => AccountDisplay.fromNative(
          fixture(),
          lifetime: const UntimedQrLifetime(),
        )),
      requestCameraService: _Camera(permission.future),
      waitForHiddenFrame: () async {},
    );
  }
  final _Case scenario;
  final AccountDisplayName? displayAlias;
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
    bool openScan = true,
  }) async {
    // The public examples include both networks. Select their actual native
    // environment; never rewrite network, addresses or verified review facts.
    final native = service.roundReview('00' * 32);
    final first = ((native['content'] as Map)['members'] as List).first as Map;
    final network = (first['review'] as Map)['network'] == 'mainnet' ? 1 : 2;
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'networkState');
      expect(call.arguments, isNull);
      return {
        'version': 1,
        'network': network,
        'epoch': signerNetworkState.epoch + 1,
      };
    });
    await verifyNativeSignerNetwork();
    messenger.setMockMethodCallHandler(channel, null);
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
            builder: (_, _) => app.stage == AppStage.accountReveal
                ? AccountScreen(
                    controller: app,
                    presentationService: presentation,
                  )
                : app.stage == AppStage.requestReview
                ? SharedRequestScreen(
                    controller: app.requests,
                    accountName: displayAlias ?? app.accountDisplayName,
                    cameraBuilder: (_, _) =>
                        const ColoredBox(color: Colors.black),
                    presentationService: presentation,
                    onExit: app.closeRequestReview,
                    onResponseDone: app.completeRequestResponse,
                    onOpenVaultSettings: () async {
                      await app.closeRequestReview();
                      if (app.stage == AppStage.shell) {
                        app.selectSection(AppSection.settings);
                      }
                    },
                  )
                : ProductShell(controller: app),
          ),
        ),
      ),
    );
    if (!openScan) return;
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
      await service.emitReview(app.requests.operationId!, remainingMs: 120000);
    }
    await _pump(tester);
    expect(
      app.requests.phase,
      RequestPhase.reviewing,
      reason:
          '${app.requests.message?.code.name}/'
          '${app.requests.responseFailureCode}/'
          '${app.requests.responseFailureBoundary?.name}/'
          '${app.requests.supportDiagnostic}',
    );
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
    'Share viewing access',
    'Show to your wallet app',
    'Ready to sign',
    'Scan Request',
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
  if (_captureFilter.isNotEmpty && !_captureFilter.contains(id)) return;
  final files = <String>[];
  final offsets = <double>[];
  final scrollFinder = find.byType(BottomSheet).evaluate().isEmpty
      ? find.byType(Scrollable)
      : find.descendant(
          of: find.byType(BottomSheet).last,
          matching: find.byType(Scrollable),
        );
  ScrollPosition? currentPosition() {
    final active = scrollFinder
        .evaluate()
        .map((e) => (e as StatefulElement).state)
        .whereType<ScrollableState>()
        .where((state) => state.position.maxScrollExtent > 0)
        .firstOrNull;
    return active?.position;
  }

  var position = currentPosition();
  if (whole && position != null) {
    position.jumpTo(0);
    await _pump(tester);
  }
  for (var segment = 1; segment <= 1024; segment++) {
    await precacheVisibleImages(tester);
    await _pump(tester);
    position = currentPosition();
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
          'product_source_revision': _productSourceRevision,
          'harness_source_revision': _harnessSourceRevision,
          'device_pixel_ratio': 3,
          'logical_width': view.size.width,
          'logical_height': view.size.height,
          'pixel_width': image.width,
          'pixel_height': image.height,
          'text_scale': view.scale,
          'theme': view.brightness.name,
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
          'response_player_positions': [
            for (final n in [1, 2])
              if (find
                  .bySemanticsIdentifier(VaultSemanticIds.qrResponseFrame(n))
                  .evaluate()
                  .isNotEmpty)
                n,
          ],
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
    position = currentPosition();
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
  final flow = id == 'home-single'
      ? 'Home'
      : id.startsWith('account-')
      ? 'Connect a wallet app'
      : rig.scenario.flow;
  final key = '$flow/$id';
  final entry = _entries.putIfAbsent(
    key,
    () => {
      'flow': flow,
      'step': _entries.length + 1,
      'screen_id': id,
      'state': state,
      'title': _title(tester),
      'note': note ?? 'Production SharedRequestScreen/controller with public synthetic fixtures; no native authentication executed.',
      'synthetic_only': true,
      'render_path': id.startsWith('account-')
          ? 'AccountScreen / AppController'
          : id == 'home-single' || state == 'Home after Done'
          ? 'ProductShell / AppController'
          : 'SharedRequestScreen / AppController',
      'source_revision': _source,
      'product_source_revision': _productSourceRevision,
      'harness_source_revision': _harnessSourceRevision,
      'rendering_dart_files': id.startsWith('account-')
          ? ['app/lib/ui/account_screen.dart', 'app/lib/ui/reveal_consent.dart']
          : (state == 'Home after Done' || id == 'home-single')
          ? ['app/lib/ui/product_shell.dart']
          : [
              'app/lib/ui/shared_request_screen.dart',
              'app/lib/ui/signing_intent_review.dart',
              'app/lib/ui/shared_scan_layout.dart',
              'app/lib/ui/spend_review_body.dart',
              'app/lib/ui/lazy_qr_frame_player.dart',
              'app/lib/ui/qr_frame_player.dart',
              'app/lib/ui/review_details_components.dart',
              'app/lib/ui/spend_review_details.dart',
              'app/lib/ui/verified_value_flow.dart',
              'app/lib/ui/task_components.dart',
            ],
      'device_pixel_ratio': 3,
      'fixture_provenance': {
        'kind': rig.scenario.id == 'batch-forty'
            ? 'synthetic_render_only_40_members'
            : 'public_render_only_fixture_with_opaque_test_session_bindings',
        'native_request_admission': 'not_run',
        'native_signing': 'not_run',
        'optical_or_capacity_measurement': 'not_run',
        'base_review': rig.scenario.voting
            ? 'test/support/shared_spend_fixture_service.dart#votingRoundReview'
            : rig.scenario.id == 'shielding'
            ? 'test/fixtures/spend_v2_review.json + existing shieldingRoundForDisplay projection'
            : rig.scenario.fixture == null
            ? 'test/fixtures/signing_round_schema2_review.json'
            : rig.scenario.fixture!.startsWith('@')
            ? 'test/fixtures/${rig.scenario.fixture!.substring(1)}'
            : 'test/support/spend_review_fixtures.dart#${rig.scenario.fixture}',
        'response_raster': '../fixtures/native-vault/response-display.json',
        'response_raster_scope': 'same frozen public raster reused by existing two-frame test player; no authentic multi-frame response transport or request-binding claim',
      },
    },
  );
  entry[view.field] = files.first;
  entry['${view.field}_segments'] = files;
  entry['${view.field}_scroll_offsets'] = offsets;
  entry['${view.field}_whole_extent'] = whole;
  if (_captureFilter.isNotEmpty) {
    _writeManifest();
    return;
  }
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
            'product_source_revision': _productSourceRevision,
            'harness_source_revision': _harnessSourceRevision,
            'device_pixel_ratio': 3,
            'logical_width': view.size.width,
            'logical_height': view.size.height,
            'pixel_width': image.width,
            'pixel_height': image.height,
            'text_scale': view.scale,
            'theme': view.brightness.name,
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
      'Public Mainnet/Testnet presentation fixtures, retaining their network/economic facts; synthetic binding/lifecycle service. Render-only: no native request admission, signing or capacity measurement.';
  File('${_out.path}/manifest.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'schema': 'vizor-vault.screen-catalog.v1',
      'generated': DateTime.now().toUtc().toIso8601String(),
      'source_revision': _source,
      'product_source_revision': _productSourceRevision,
      'harness_source_revision': _harnessSourceRevision,
      'synthetic_only': true,
      'part': 'Signing pilot; capture only, no findings',
      'viewports': [
        for (final v in _captureViews)
          {
            'field': v.field,
            'width': v.size.width,
            'height': v.size.height,
            'text_scale': v.scale,
            'theme': v.brightness.name,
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
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final scene in _cases.where(
    (scene) => const {
      'max-send',
      'migration-private-round-2',
      'one-time-input',
    }.contains(scene.id),
  )) {
    testWidgets('public capture fixture reaches review: ${scene.id}', (
      tester,
    ) async {
      _viewport(tester, _views.first);
      final rig = _Rig(scene);
      await rig.mount(tester, _views.first);
      rig.service.emitScanReady(rig.app.requests.operationId!);
      await _pump(tester);
      await rig.review(tester);
      expect(rig.app.requests.review, isNotNull);
      expect(rig.service.approvals, isEmpty);
      await rig.dispose(tester);
    });
  }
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
    final prior = File('${_out.path}/manifest.json');
    if (prior.existsSync()) {
      final previous = jsonDecode(prior.readAsStringSync()) as Map;
      if (previous['source_revision'] == _source) {
        for (final value in previous['entries'] as List) {
          final entry = Map<String, Object?>.from(value as Map);
          _entries['${entry['flow']}/${entry['screen_id']}'] = entry;
        }
      }
    }
    // Select the public fixture network without rewriting its review facts.
    // Testnet-only captures run separately from the default Mainnet captures.
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method != 'networkState' || call.arguments != null) {
        throw MissingPluginException();
      }
      return {
        'version': 1,
        'network': const int.fromEnvironment(
          'VAULT_CAPTURE_NETWORK',
          defaultValue: 1,
        ),
        'epoch': 3,
      };
    });
    await verifyNativeSignerNetwork();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });
  for (final view in _captureViews) {
    for (final scene in _reviewPolishCases) {
      testWidgets('2078 review and details ${scene.id} ${view.field}', (
        tester,
      ) async {
        _viewport(tester, view);
        final rig = _Rig(scene);
        await rig.mount(tester, view);
        rig.service.emitScanReady(rig.app.requests.operationId!);
        await _pump(tester);
        await rig.review(tester);
        // The bound immutable review is ready before the existing scan-success
        // hold completes. Capture the review, not that transient success frame.
        await tester.pump(const Duration(milliseconds: 450));
        await _pump(tester);
        expect(find.byKey(const ValueKey('intent-from-alias')), findsOneWidget);
        await _capture(
          tester,
          rig,
          view,
          '${scene.id}-review',
          'review',
          whole: false,
        );
        expect(rig.service.approvals, isEmpty);
        await rig.dispose(tester);
      });
    }
    testWidgets('targeted local alias ${view.field}', (tester) async {
      _viewport(tester, view);
      final rig = _Rig(
        _cases.first,
        displayAlias: AccountDisplayName.fromLocalInput(
          'Daily spending wallet kept offline for family',
        ),
      );
      await rig.mount(tester, view);
      rig.service.emitScanReady(rig.app.requests.operationId!);
      await _pump(tester);
      await rig.review(tester);
      await _capture(
        tester,
        rig,
        view,
        'ordinary-long-alias',
        'review',
        note: 'Additional approved local-alias rendering example; same frozen request, display-only public alias, no storage or identity claim. Full alias and Account 0 remain in the existing details sheet.',
      );
      await rig.dispose(tester);
    });

    testWidgets('pilot ordinary-signing ${view.field}', (tester) async {
      _viewport(tester, view);
      final rig = _Rig(_cases.first);
      await rig.mount(tester, view);
      rig.service.emitScanReady(rig.app.requests.operationId!);
      await _pump(tester);
      await rig.review(tester);
      final signing = rig.app.requests.approve();
      await _pump(tester);
      expect(rig.app.requests.phase, RequestPhase.authorizing);
      await _capture(
        tester,
        rig,
        view,
        'ordinary-signing',
        'authorizing / signing',
        note: 'Existing native-shaped finish RPC is pending; no OS credential UI or native execution.',
      );
      rig.approval.complete();
      await signing;
      await rig.dispose(tester);
    });

    for (final state in ['home-single', 'account-consent', 'account-display']) {
      testWidgets('pilot $state ${view.field}', (tester) async {
        _viewport(tester, view);
        final rig = _Rig(_cases.first);
        await rig.mount(tester, view, openScan: false);
        if (state != 'home-single') {
          rig.app.openAccountReveal();
          await _pump(tester);
          if (state == 'account-display') {
            rig.app.acknowledgeAccount(true);
            await rig.app.revealAccount();
            await _pump(tester);
          }
        }
        await _capture(
          tester,
          rig,
          view,
          state,
          state,
          note: 'Actual product widget and public synthetic account display fixture; no native OS authentication or private data.',
        );
        if (state != 'home-single') await rig.app.closeAccountReveal();
        await rig.dispose(tester);
      });
    }
    for (final state in ['experimental-off', 'cleanupUncertain']) {
      testWidgets('pilot $state ${view.field}', (tester) async {
        _viewport(tester, view);
        final rig = _Rig(_cases.first);
        await rig.mount(tester, view);
        if (state == 'experimental-off') {
          rig.service.emitError(
            rig.app.requests.operationId!,
            'one_time_address_verification_disabled',
          );
          await _pump(tester);
        } else {
          rig.service.onTerminate = (_) async =>
              throw const NativeFailure('native');
          await rig.app.closeRequestReview();
          await _pump(tester);
        }
        await _capture(
          tester,
          rig,
          view,
          state,
          'typed refusal',
          note: 'Actual controller failure/cleanup path using the existing test service.',
        );
        await rig.dispose(tester);
      });
    }
    if (_canvasFinalCapture) {
      testWidgets('catalog home-unconfirmed ${view.field}', (tester) async {
        _viewport(tester, view);
        final rig = _Rig(_cases.first);
        await rig.mount(tester, view);
        rig.service.emitScanReady(
          rig.app.requests.operationId!,
          remainingMs: 120000,
        );
        await _pump(tester);
        await rig.review(tester);
        final approval = rig.app.requests.approve();
        await _pump(tester);
        rig.approval.complete();
        await approval;
        expect(rig.app.requests.phase, RequestPhase.responded);
        await rig.app.hideRequestResponse(completedNormally: false);
        await _pump(tester);
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.requests.hasUnconfirmedResponse, isTrue);
        await _capture(
          tester,
          rig,
          view,
          'home-guidance-unconfirmed',
          'Home guidance / hidden unconfirmed response',
          note: 'Production Home guidance after hiding a public synthetic response without acknowledging it; no signing claim.',
        );
        await rig.dispose(tester);
      });
    }
    for (final scene in _cases) {
      testWidgets('catalog requests ${scene.id} ${view.field}', (tester) async {
        _viewport(tester, view);
        final rig = _Rig(scene);
        await rig.mount(tester, view, captureOpening: scene.id == 'ordinary');
        if (scene.id == 'ordinary') {
          await _capture(tester, rig, view, '${scene.id}-scan', 'scan ready');
        }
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
        if (scene.id == 'ordinary') {
          rig.service.emitProgress(
            rig.app.requests.operationId!,
            uniqueFragments: 16,
            expectedFragments: 17,
            remainingMs: 120000,
          );
          await _pump(tester);
          await _capture(
            tester,
            rig,
            view,
            'ordinary-nearly-complete',
            'nearly complete scan',
          );
        }
        rig.service.emitScanReady(
          rig.app.requests.operationId!,
          remainingMs: 120000,
        );
        await _pump(tester);
        expect(rig.app.requests.phase, RequestPhase.verifying);
        await _capture(tester, rig, view, '${scene.id}-verifying', 'verifying');
        if (_canvasFinalCapture && scene.id == 'ordinary') {
          await tester.pump(const Duration(milliseconds: 301));
          expect(find.text('Checking request'), findsOneWidget);
          await _capture(
            tester,
            rig,
            view,
            'ordinary-checking-request',
            'verifying / delayed checking overlay',
            note: 'Production 300ms verification overlay; the native-shaped public fixture remains pending and no success hold/check is added.',
          );
        }
        await rig.review(tester);
        await _capture(
          tester,
          rig,
          view,
          _reviewId(scene),
          'review',
          note: null,
        );
        if (scene.id != 'ordinary') {
          await rig.dispose(tester);
          return;
        }
        final paymentDetails = find.byType(VaultDetailsRow).first;
        await tester.ensureVisible(paymentDetails);
        await tester.tap(paymentDetails);
        await _pump(tester);
        final technical = find.byKey(
          const ValueKey('review-technical-details'),
        );
        await tester.ensureVisible(technical);
        await tester.tap(technical);
        await _pump(tester);
        await _capture(
          tester,
          rig,
          view,
          'ordinary-technical',
          'Technical expanded',
        );
        await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
        await _pump(tester);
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
        final pauseQr = vaultControl(VaultSemanticIds.qrPause);
        await tester.ensureVisible(pauseQr);
        await tester.tap(pauseQr);
        await _pump(tester);
        final frameOne = find.bySemanticsIdentifier(
          VaultSemanticIds.qrResponseFrame(1),
        );
        if (frameOne.evaluate().isEmpty) {
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.qrNextFrame),
          );
          await tester.tap(vaultControl(VaultSemanticIds.qrNextFrame));
          await _pump(tester);
        }
        expect(frameOne, findsOneWidget);
        await _capture(
          tester,
          rig,
          view,
          'ordinary-response-frame-1',
          'response QR player position 1 of 2',
          whole: false,
          note: 'Actual paused player position 1. Frozen public raster, not transport-fragment evidence.',
        );
        final frameTwo = find.bySemanticsIdentifier(
          VaultSemanticIds.qrResponseFrame(2),
        );
        for (var tick = 0; tick < 12 && frameTwo.evaluate().isEmpty; tick++) {
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.qrNextFrame),
          );
          await tester.tap(vaultControl(VaultSemanticIds.qrNextFrame));
          await _pump(tester);
        }
        expect(frameTwo, findsOneWidget);
        await _capture(
          tester,
          rig,
          view,
          'ordinary-response-frame-2',
          'response QR player position 2 of 2',
          whole: false,
          note: 'Actual player position 2. The existing service repeats the same frozen public raster; this is not an authentic second transport fragment.',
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
        expect(find.textContaining('Closes in'), findsOneWidget);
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
        if (!{
          'ordinary-wrong-network',
          'ordinary-verification-failed',
        }.contains(failure.id)) {
          return;
        }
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
        'Home',
        'home-multiple-accounts',
        'Not applicable at pinned main 0098d154: D27 multiple-account work is off main. The current ProductShell uses the single AppController.accountDisplayName (account 0). No invented account list. Dart: app/lib/ui/product_shell.dart, app/lib/ui/app_controller.dart, app/lib/data/account_display_name.dart.',
      ),
      (
        'Approval',
        'native-os-authentication',
        'Native-only. The headless widget renderer cannot display an operating-system credential prompt. The actual pending Flutter review is captured as ordinary-authorizing. Dart: app/lib/ui/shared_request_screen.dart; native UI is outside this renderer.',
      ),
      (
        'Response QR',
        'native-multi-frame-response',
        'No published authentic multi-frame raster fixture is used in this capture unit. The two-frame existing test player repeats one frozen public raster and is explicitly scoped as presentation evidence, not transport-fragment evidence. No new QR publication was generated.',
      ),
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
