import 'support/independent_adapter_fixtures.dart';
import 'support/account_display_native_fake.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/settings/native/experimental_setting_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';

import 'account_service_test.dart' show fixture;

import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/independent_native_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

final _base = firstPaymentMember('ordinary-send-review.json');

typedef _View = ({
  String field,
  Size size,
  double scale,
  Brightness brightness,
});
const _views = <_View>[
  (
    field: 'light',
    size: Size(390, 844),
    scale: 1,
    brightness: Brightness.light,
  ),
  (field: 'dark', size: Size(390, 844), scale: 1, brightness: Brightness.dark),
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
];

class _Camera implements CameraPermissionClient {
  _Camera(this.permission);
  final Future<bool> permission;
  @override
  Future<bool> requestPermission() => permission;
}

class _Presentation implements QrPresentationClient {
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
    (members[i] as Map<String, dynamic>)['ordinal'] = i;
  }
  result['member_count'] = members.length;
  return result;
}

final class _PublicVerificationPreference implements ExperimentalSettingClient {
  @override
  Future<ExperimentalPreference> read() async =>
      const ExperimentalPreference(enabled: false);
  @override
  Future<ExperimentalPreference> set({required bool enabled}) async =>
      throw StateError('Capture does not change preferences');
}

class _Rig {
  _Rig(this.scenario) {
    service = RecordingSharedSpendService(
      review: scenario.id == 'shielding'
          ? jsonDecode(
              File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
            ) as Map<String, dynamic>
          : scenario.fixture == null
          ? _base
          : _nativeReview(scenario.fixture!),
      canonicalRound: scenario.canonical,
      roundReviewBuilder: scenario.canonical
          ? (id) => _round(
              scenario.voting
                  ? service.votingRoundReview(
                      id,
                      memberCount: scenario.id == 'voting-single' ? 1 : 2,
                    )
                  : scenario.id == 'shielding'
                  ? shieldingRoundForDisplay(service.defaultRoundReview(id))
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
        ..onReveal = (() async => AccountDisplay.fromNative(fixture())),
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

  Future<void> mount(WidgetTester tester, _View view) async {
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
    installDefaultAccountDisplayNativeFake();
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
                    accountName: app.accountDisplayName,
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
    final opening = app.openRequestReview();
    await _pump(tester);
    expect(app.requests.phase, RequestPhase.permission);
    permission.complete(true);
    await _pump(tester);
    expect(app.requests.phase, RequestPhase.authenticating);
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
      await service.emitReview(app.requests.operationId!);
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

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

String _wireName(Enum value) => value.name.replaceAllMapped(
  RegExp('[A-Z]'),
  (match) => '_${match[0]!.toLowerCase()}',
);

void _expectCaptureFacts(
  IndependentNativeReviewFixture capture,
  NativeSigningRoundReview decoded,
) {
  final raw = capture.review;
  final content = raw['content'] as Map;
  final member = ((content['members'] as List).single as Map)['review'] as Map;
  final actual = decoded.members.single.review;
  expect(decoded.operationId, capture.ownerId);
  expect(decoded.requestDigest, raw['request_digest']);
  expect(decoded.reviewBinding, capture.binding);
  expect(decoded.network.name, capture.network);
  expect(decoded.accountCommitmentHex, raw['account_commitment']);
  expect(decoded.memberCount, 1);
  expect(decoded.members.single.ordinal, 0);
  expect(decoded.intermediates, isEmpty);
  expect(actual.review.scope, isA<SingleSpendScope>());
  expect(_hex(actual.identity.requestId), member['request_id']);
  expect(_hex(actual.identity.requestDigest), member['request_digest']);
  expect(_hex(actual.identity.accountCommitment), member['account_commitment']);
  expect(_hex(actual.identity.reviewHash), member['review_hash']);
  expect(_hex(actual.identity.effectHash), member['effect_hash']);
  expect(_hex(actual.identity.shieldedSighash), member['shielded_sighash']);
  expect(decoded.feeZat, content['fee_zat']);
  expect(decoded.totalLeavingZat, content['total_leaving_zat']);
  final geometry = raw['projected_response_geometry'] as Map;
  expect(decoded.projectedResponseBytes, geometry['canonical_bytes']);
  expect(decoded.projectedResponseFragments, geometry['fragment_count']);
  expect(
    actual.review.inputs
        .map(
          (input) => [
            input.pool.name,
            input.valueZat,
            _wireName(input.authorization),
            _wireName(input.addressSource),
          ],
        )
        .toList(),
    (member['inputs'] as List)
        .cast<Map>()
        .map(
          (input) => [
            input['pool'],
            input['value_zat'],
            input['authorization'],
            input['address_source'],
          ],
        )
        .toList(),
  );
  expect(
    actual.review.transparentInputs
        .map((input) => [input.scope.name, input.valueZat, input.childIndex])
        .toList(),
    (member['transparent_inputs'] as List)
        .cast<Map>()
        .map(
          (input) => [input['scope'], input['value_zat'], input['child_index']],
        )
        .toList(),
  );
  expect(
    actual.review.outputs
        .map(
          (output) => [
            output.pool.name,
            _wireName(output.role),
            output.addressKind.name,
            output.amountZat,
          ],
        )
        .toList(),
    (member['outputs'] as List)
        .cast<Map>()
        .map(
          (output) => [
            output['pool'],
            output['role'],
            output['address_kind'],
            output['amount_zat'],
          ],
        )
        .toList(),
  );
  if (capture.path.startsWith('payments/') ||
      capture.path.startsWith('sapling-')) {
    expect(capture.network, 'testnet');
    expect(
      actual.review.inputs.any(
        (input) =>
            input.pool == SpendPool.sapling &&
            input.authorization == SpendInputAuthorization.required,
      ),
      isTrue,
    );
  }
  if (capture.path == 'mixed.json') {
    expect(actual.review.inputs.map((input) => input.addressSource), [
      SpendInputAddressSource.refund,
      SpendInputAddressSource.oneTime,
      SpendInputAddressSource.standard,
    ]);
  } else if (capture.path == 'plain-t-mainnet.json' ||
      capture.path == 'owned-transparent.json') {
    expect(capture.network, 'mainnet');
    expect(
      actual.review.transparentInputs.single.scope,
      capture.path == 'plain-t-mainnet.json'
          ? SpendTransparentInputScope.external
          : SpendTransparentInputScope.ephemeral,
    );
    expect(
      actual.review.paymentDestinations.single.addressKind,
      capture.path == 'plain-t-mainnet.json'
          ? SpendAddressKind.transparent
          : SpendAddressKind.tex,
    );
  }
  capture.verifyUnchanged();
}

Future<void> _selectCaptureNetwork(String network) async {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    expect(call.method, 'networkState');
    expect(call.arguments, isNull);
    return {
      'version': 1,
      'network': network == 'mainnet' ? 1 : 2,
      'epoch': signerNetworkState.epoch + 1,
    };
  });
  try {
    await verifyNativeSignerNetwork();
    expect(signerNetworkState.name, network);
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
  }
}

// Direct captured-model/controller/widget proof. AppController route transfer,
// native QR intake and signing are deliberately not simulated by this rig.
final class _NativeCaptureRig {
  _NativeCaptureRig(this.capture) {
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) {
        expectSync(id == capture.ownerId, isTrue);
        capture.verifyUnchanged();
        return capture.review;
      },
    );
    service.onScanAcknowledge = (id) async {
      expectSync(id == capture.ownerId, isTrue);
      await verification.future;
    };
    service.transformReply = (method, value) {
      return method == 'terminateSigningOperation'
          ? termination.future.then((_) => value)
          : value;
    };
    controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _Camera(Future<bool>.value(true)),
    );
  }

  final IndependentNativeReviewFixture capture;
  late final RecordingSharedSpendService service;
  late final SharedRequestController controller;
  final verification = Completer<void>();
  final presentation = Completer<void>();
  final termination = Completer<void>();
  var presentationCalls = 0;
  var disposed = false;

  Future<void> adopt(WidgetTester tester) async {
    await _selectCaptureNetwork(capture.network);
    service.installChannel();
    final session = SharedSpendScanSession.fromUnifiedReply({
      'version': 1,
      'id': capture.ownerId,
      'handle': sharedSpendFixtureHandle,
      'phase': 'scanning',
      'replacementCandidate': false,
      'signingRound': true,
    }, capture.ownerId);
    final adoption = controller.prepareUnifiedSelection(
      session,
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () {
        presentationCalls++;
        return presentation.future;
      },
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    await _pump(tester);
    expect(controller.phase, RequestPhase.verifying);
    expect(controller.review, isNull);
    expect(service.roundScanAcknowledgements, [capture.ownerId]);
    expect(controller.operationId, capture.ownerId);
    expect(controller.stableScanHandle, sharedSpendFixtureHandle);
    expect(service.starts, isEmpty);
  }

  Future<void> dispose(WidgetTester tester) async {
    if (disposed) return;
    if (!verification.isCompleted) verification.complete();
    if (!presentation.isCompleted) presentation.complete();
    if (!termination.isCompleted) termination.complete();
    if (controller.hasOwner) {
      final closing = controller.close(terminal: true);
      await _pump(tester);
      await closing;
    }
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await service.dispose();
    capture.verifyUnchanged();
    disposed = true;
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

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final path in independentNativeReviewPaths) {
    test('current native payment preserves immutable facts: $path', () {
      final capture = independentNativeReview(path);
      final decoded = NativeSigningRoundReview.fromNative(
        capture.review,
        expectedBinding: capture.binding,
      );
      _expectCaptureFacts(capture, decoded);
      final wrongBinding =
          '${capture.binding.startsWith('0') ? '1' : '0'}'
          '${capture.binding.substring(1)}';
      expect(
        () => NativeSigningRoundReview.fromNative(
          capture.review,
          expectedBinding: wrongBinding,
        ),
        throwsFormatException,
      );
      capture.verifyUnchanged();
    });
  }

  test('current native loader rejects unknown and basename-only keys', () {
    for (final path in ['../mixed.json', 'transparent.json', 'unknown.json']) {
      expect(() => independentNativeReview(path), throwsArgumentError);
    }
    final tex = independentNativeReview('owned-transparent.json');
    final sapling = independentNativeReview('payments/owned-transparent.json');
    expect(tex.network, 'mainnet');
    expect(sapling.network, 'testnet');
    expect(
      tex.review['request_digest'],
      isNot(sapling.review['request_digest']),
    );
    tex.verifyUnchanged();
    sapling.verifyUnchanged();
  });

  for (final (path, checksum) in const [
    (
      'output-roles/plain-t-mainnet.native-review.json',
      '69ee14f2a3048f24450378ed9a348c73c466f40fdafee8c6c26367a72d543f00',
    ),
    (
      'signing_round_owned_transparent_review.json',
      'dad743353839a469b22ddac1d114e99835265cfa1f08a92778db888952f5e238',
    ),
    (
      'signing_round_one_time_mixed_review.json',
      '5f6f1fa128fa942cd4862a815f880188c3bcc07f315052332b192b3574076656',
    ),
  ]) {
    test('historical native payment stays refused: $path', () {
      final file = File('../fixtures/app/$path');
      final source = file.readAsStringSync();
      final hash = Process.runSync('python3', [
        '-c',
        'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
        file.path,
      ]);
      expect(hash.exitCode, 0);
      expect((hash.stdout as String).trim(), checksum);
      final raw = jsonDecode(source) as Map<String, dynamic>;
      expect(raw['schema_version'], 2);
      expect(
        () => NativeSigningRoundReview.fromNative(
          raw,
          expectedBinding: raw['review_binding'] as String,
        ),
        throwsFormatException,
      );
      expect(file.readAsStringSync(), source);
    });
  }

  for (final path in [
    'plain-t-mainnet.json',
    'owned-transparent.json',
    'mixed.json',
  ]) {
    testWidgets('current native public review keeps owner and cleanup: $path', (
      tester,
    ) async {
      _viewport(tester, _views.first);
      final capture = independentNativeReview(path);
      final rig = _NativeCaptureRig(capture);
      addTearDown(() => rig.dispose(tester));
      await rig.adopt(tester);
      expect(rig.controller.protectedReadSerial, 0);
      expect(rig.service.approvals, isEmpty);
      rig.verification.complete();
      await _pump(tester);
      expect(rig.controller.phase, RequestPhase.reviewing);
      final ready = rig.controller.review! as SharedRoundReviewReady;
      expect(ready.id, capture.ownerId);
      expect(ready.binding.reviewBinding, capture.binding);
      _expectCaptureFacts(capture, ready.review);
      expect(rig.controller.presentationPending, isTrue);
      expect(rig.controller.canApprove, isFalse);
      await rig.controller.approve();
      expect(rig.service.approvals, isEmpty);
      expect(rig.controller.protectedReadSerial, 0);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(_views.first.brightness),
          home: SharedRequestScreen(
            controller: rig.controller,
            onExit: () => rig.controller.close(terminal: true),
            presentationService: _Presentation(),
          ),
        ),
      );
      await _pump(tester);
      expect(rig.presentationCalls, 1);
      expect(rig.controller.presentationPending, isTrue);
      rig.presentation.complete();
      await tester.pumpAndSettle();
      expect(rig.controller.presentationPending, isFalse);
      expect(rig.controller.canApprove, isTrue);
      expect(rig.controller.review, same(ready));
      const alias = 't1JEqX7n7BoFB9YXmjrJdYE6iEQsDG4iECM';
      if (path == 'owned-transparent.json') {
        expect(find.text(alias), findsOneWidget);
        expect(find.text(ScreenCopy.texAddress), findsOneWidget);
        expect(find.text(ScreenCopy.networkLabel), findsNothing);
      }
      final unit = capture.network == 'mainnet' ? 'ZEC' : 'TAZ';
      final amount = formatReviewZecAmount(
        ready.review.presentation.headlineZat,
      );
      expect(
        tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
        'Slide to send $amount $unit',
      );
      expect(vaultControl(VaultSemanticIds.reviewSource), findsOneWidget);
      expect(find.text('Request 1 of 2'), findsNothing);
      expect(find.text('Request 2 of 2'), findsNothing);
      expect(find.textContaining('Continues'), findsNothing);
      expect(
        vaultControl(VaultSemanticIds.actionScanNextRequest),
        findsNothing,
      );
      expect(
        find.textContaining(
          'Transparent addresses and amounts for this vault and 1 recipient',
        ),
        path == 'mixed.json' ? findsNothing : findsOneWidget,
      );

      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(
        find.text(
          capture.network == 'mainnet'
              ? ScreenCopy.zcashMainnet
              : ScreenCopy.zcashTestnet,
        ),
        findsWidgets,
      );
      expect(
        find.textContaining(
          path == 'mixed.json' ? 'Stays shielded' : 'Transparent addresses and amounts for this vault and 1 recipient',
        ),
        findsOneWidget,
      );
      expect(rig.controller.review, same(ready));
      if (path == 'owned-transparent.json') {
        expect(find.text(alias), findsOneWidget);
        expect(find.text(ScreenCopy.transparentAddress), findsOneWidget);
        expect(find.text(ScreenCopy.oneTimeAddress), findsNothing);
      }
      _expectCaptureFacts(capture, ready.review);
      final back = find.text('Back to review');
      await tester.ensureVisible(back);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(rig.service.approvals, isEmpty);
      expect(rig.controller.protectedReadSerial, 0);
      expect(rig.controller.response, isNull);
      expect(rig.service.frameRequests, isEmpty);

      final closing = rig.controller.close(terminal: true);
      await _pump(tester);
      expect(rig.controller.phase, RequestPhase.closing);
      expect(rig.controller.hasOwner, isTrue);
      expect(rig.service.terminated, [capture.ownerId]);
      final terminal = rig.service.channelCalls.singleWhere(
        (call) => call.method == 'terminateSigningOperation',
      );
      expect(terminal.arguments, {'version': 1, 'id': capture.ownerId});
      rig.termination.complete();
      await _pump(tester);
      await closing;
      expect(rig.controller.hasOwner, isFalse);
      expect(rig.controller.phase, RequestPhase.idle);
      expect(rig.service.roundScanAcknowledgements, [capture.ownerId]);
      expect(rig.service.cancelCalls, isEmpty);
      expect(tester.takeException(), isNull);
      await rig.dispose(tester);
    });
  }

  testWidgets('current native reviewed foreign owner fails closed', (
    tester,
  ) async {
    final capture = independentNativeReview('plain-t-mainnet.json');
    _expectCaptureFacts(
      capture,
      NativeSigningRoundReview.fromNative(
        capture.review,
        expectedBinding: capture.binding,
      ),
    );
    final rig = _NativeCaptureRig(capture);
    addTearDown(() => rig.dispose(tester));
    final original = rig.service.transformReply;
    rig.service.transformReply = (method, value) =>
        method == 'acknowledgeSigningScanHidden'
        ? {...value as Map, 'ownerId': 'cd' * 32}
        : original!(method, value);
    await rig.adopt(tester);
    rig.presentation.complete();
    rig.verification.complete();
    await _pump(tester);
    expect(rig.controller.phase, RequestPhase.idle);
    expect(rig.controller.responseFailureCode, 'invalid_shared_spend_event');
    expect(rig.controller.hasOwner, isFalse);
    expect(rig.controller.review, isNull);
    expect(rig.controller.response, isNull);
    expect(rig.controller.protectedReadSerial, 0);
    expect(rig.service.approvals, isEmpty);
    expect(rig.service.frameRequests, isEmpty);
    expect(rig.service.cancelCalls, [
      (id: capture.ownerId, handle: sharedSpendFixtureHandle),
    ]);
    expect(rig.service.terminated, isEmpty);
    capture.verifyUnchanged();
    await rig.dispose(tester);
  });

  for (final scene in _cases.where(
    (scene) =>
        const {'max-send', 'migration-private-round-2'}.contains(scene.id),
  )) {
    testWidgets(
      'public fixture reaches review without approving: ${scene.id}',
      (tester) async {
        _viewport(tester, _views.first);
        final rig = _Rig(scene);
        await rig.mount(tester, _views.first);
        rig.service.emitScanReady(rig.app.requests.operationId!);
        await _pump(tester);
        await rig.review(tester);
        expect(rig.app.requests.review, isNotNull);
        expect(rig.service.approvals, isEmpty);
        await rig.dispose(tester);
      },
    );
  }
}
