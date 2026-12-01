import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/settings/native/one_time_address_verification_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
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

final _base = Map<String, dynamic>.from(
  ((jsonDecode(
                File('../fixtures/app/signing_round_schema2_review.json')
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
    implements OneTimeAddressVerificationClient {
  @override
  Future<OneTimeAddressVerificationPreference> read() async =>
      const OneTimeAddressVerificationPreference(enabled: false);
  @override
  Future<OneTimeAddressVerificationPreference> set({
    required bool enabled,
  }) async => throw StateError('Capture does not change preferences');
}

class _Rig {
  _Rig(this.scenario) {
    service = RecordingSharedSpendService(
      review: scenario.id == 'shielding'
          ? jsonDecode(
              File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
            ) as Map<String, dynamic>
          : scenario.fixture == null || scenario.fixture!.startsWith('@')
          ? _base
          : _nativeReview(scenario.fixture!),
      canonicalRound: scenario.canonical,
      autoClose: false,
      roundReviewBuilder: scenario.canonical
          ? (id) => scenario.fixture?.startsWith('@') == true
                ? (jsonDecode(
                      File('../fixtures/app/${scenario.fixture!.substring(1)}')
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
