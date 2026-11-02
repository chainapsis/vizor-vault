import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/app_version_service.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/home_art_store.dart';
import 'package:vault/data/linked_tex_review.dart';
import 'package:vault/data/native_spend_review.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/data/unified_scan_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/address_controller.dart';
import 'package:vault/ui/address_screen.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/home_art_controller.dart';
import 'package:vault/ui/linked_tex_review_body.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/signing_intent_review.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/spend_review_body.dart';
import 'package:vault/ui/spend_review_details.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';
import 'package:vault/ui/vault_problem.dart' show RecoveryTopic;

import 'support/custody_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/independent_batch_fakes.dart';

import 'package:vault/ui/connection_state_controller.dart';

import 'support/address_fakes.dart';
import 'support/uiux_round1_capture.dart';
import 'support/linked_tex_fixtures.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/spend_review_fixtures.dart' as spend_fixtures;
import 'support/request_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/unified_scan_fakes.dart';
import 'account_service_test.dart' show fixture;

const _captureEnabled = bool.fromEnvironment('UIUX_ROUND2_CAPTURE');
const _canvasFinalCapture = bool.fromEnvironment('VAULT_CANVAS_FINAL_CAPTURE');
const _captureFilterValue = String.fromEnvironment(
  'UIUX_ROUND2_CAPTURE_FILTER',
);
const _captureTheme = String.fromEnvironment('VAULT_CANVAS_CAPTURE_THEME');
const _productSourceRevision = String.fromEnvironment(
  'VAULT_PRODUCT_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
const _harnessSourceRevision = String.fromEnvironment(
  'VAULT_HARNESS_SOURCE_REVISION',
  defaultValue: 'working-tree',
);

Map<String, dynamic> _mainnetMemberReview() {
  final round = jsonDecode(
    File('test/fixtures/signing_round_schema2_review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  return Map<String, dynamic>.from(
    ((round['content'] as Map)['members'] as List).first['review'] as Map,
  );
}

final _captureFilter = _captureFilterValue
    .split(',')
    .map((value) => value.trim())
    .where((value) => value.isNotEmpty)
    .toSet();

String _catalogDartFile(String id) {
  if (id.startsWith('home-art-picker-')) {
    return 'app/lib/ui/home_image_picker.dart';
  }
  if (id.startsWith('home-art-') || id.startsWith('targeted-2085-home-art-')) {
    return 'app/lib/ui/product_shell.dart';
  }
  if (id == 'address-purpose-request-refusal') {
    return 'app/lib/ui/unified_scan_screen.dart';
  }
  if (id.contains('request') || id.contains('scan')) {
    return 'app/lib/ui/shared_request_screen.dart';
  }
  return 'app/lib/ui/product_shell.dart';
}

const _phoneViewports = <CaptureViewport>[
  (
    name: '390x844-light',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '390x844-dark',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.dark,
  ),
];

const _denseViewports = <CaptureViewport>[
  (
    name: '320x740-200-light',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320x740-200-dark',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

List<CaptureViewport> _selectCatalogViewports() {
  if (_captureTheme != '' &&
      _captureTheme != 'light' &&
      _captureTheme != 'dark') {
    throw StateError(
      'VAULT_CANVAS_CAPTURE_THEME must be empty, light, or dark; '
      'got $_captureTheme',
    );
  }
  return <CaptureViewport>[
    for (final viewport in _phoneViewports)
      if (_captureTheme == '' || viewport.brightness.name == _captureTheme)
        viewport,
    if (!_canvasFinalCapture)
      for (final viewport in _denseViewports)
        if (_captureTheme == '' || viewport.brightness.name == _captureTheme)
          viewport,
  ];
}

final _catalogViewports = _selectCatalogViewports();

typedef _Rig = ({AppController app, VaultController signer});

var _catalogNetwork = 1;
var _catalogNetworkEpoch = 2;

Future<void> _selectCatalogNetwork(int network) async {
  _catalogNetwork = network;
  _catalogNetworkEpoch++;
  await verifyNativeSignerNetwork();
}

final class _Names implements AccountDisplayNameStore {
  AccountDisplayName? value;

  @override
  Future<AccountDisplayName?> load() async => value;

  @override
  Future<void> save(AccountDisplayName name) async {
    value = name;
  }

  @override
  Future<void> clear() async {
    value = null;
  }
}

final class _CatalogHomeArtStore implements HomeArtStore {
  _CatalogHomeArtStore(this.value);

  HomeArt value;

  @override
  Future<HomeArt> read() async => value;

  @override
  Future<void> write(HomeArt next) async => value = next;
}

final class _CatalogAppearanceStore implements AppAppearanceStore {
  _CatalogAppearanceStore(this.value);

  AppAppearance value;

  @override
  Future<AppAppearance> read() async => value;

  @override
  Future<void> write(AppAppearance next) async => value = next;
}

final class _CatalogAppearanceHost extends StatefulWidget {
  const _CatalogAppearanceHost({required this.brightness, required this.child});

  final Brightness brightness;
  final Widget child;

  @override
  State<_CatalogAppearanceHost> createState() => _CatalogAppearanceHostState();
}

final class _CatalogAppearanceHostState extends State<_CatalogAppearanceHost> {
  late final AppAppearanceController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AppAppearanceController(
      _CatalogAppearanceStore(
        widget.brightness == Brightness.dark
            ? AppAppearance.dark
            : AppAppearance.light,
      ),
    );
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AppAppearanceScope(controller: _controller, child: widget.child);
}

Future<Object?> _catalogMetadataCall(MethodCall call) async {
  if (call.method == 'appVersion') {
    return {
      'version': 1,
      'name': '0.1.0',
      'build': '2026102085',
      'supportedNetworkUpgrade': 'public upgrade',
    };
  }
  if (call.method == 'oneTimeAddressVerificationRead') {
    return {'version': 1, 'enabled': false};
  }
  if (call.method == 'qrAutoCloseRead') {
    return {
      'version': 1,
      'enabled': false,
      'revision': 1,
      'retryRequired': false,
    };
  }
  if (call.method == 'networkState' && call.arguments == null) {
    return {
      'version': 1,
      'network': _catalogNetwork,
      'epoch': _catalogNetworkEpoch,
    };
  }
  throw MissingPluginException();
}

final class _PresentationEffects implements QrPresentationService {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}

  @override
  Future<void> end(String id) async {}
}

final class _CatalogPresentation implements QrPresentationService {
  Completer<void>? pending;

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    await pending?.future;
  }

  @override
  Future<void> end(String id) async {}
}

final class _QrPreference implements QrAutoCloseService {
  _QrPreference(this.enabled, {this.outcome = QrAutoCloseOutcome.committed});
  bool enabled;
  final QrAutoCloseOutcome outcome;
  int revision = 0;

  @override
  Future<QrAutoClosePreference> read() async => QrAutoClosePreference(
    enabled: enabled,
    revision: revision,
    retryRequired: false,
  );

  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async {
    if (outcome == QrAutoCloseOutcome.committed) {
      this.enabled = enabled;
      revision++;
    }
    return QrAutoCloseResult(await read(), outcome);
  }

  @override
  Future<void> cancel(String id) async {}
}

AddressVerification _catalogAddressResult(
  String id,
  String handle,
  String name,
) {
  // Use the exact public Mainnet fixture; a rewritten Testnet prefix would
  // preserve neither the real address checksum nor meaningful review evidence.
  final source = jsonDecode(
    File('../fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  final item = (source['cases'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((entry) => entry['name'] == name);
  return AddressVerification.fromReply(
    {
      'version': 2,
      'id': id,
      'verification': {
        'handle': handle,
        'accountIndex': 0,
        'verdict': item['ownership'] == 'internal'
            ? 'ownedChange'
            : item['ownership'] == 'not_owned'
            ? 'foreign'
            : 'ownedReceive',
        'addressKind': 'UA',
        'activeNetwork': source['network'],
        'detectedNetwork': source['network'],
        'receiverMask': 1,
        'orchardState': item['ownership'] == 'internal'
            ? 'ownedChange'
            : item['ownership'] == 'not_owned'
            ? 'foreign'
            : 'ownedReceive',
        'transparentState': 'absent',
        'unsupportedMask': 0,
        'searchLimit': 0,
        'address': item['address'],
      },
    },
    id: id,
    handle: handle,
  );
}

Future<_Rig> _rig({bool empty = false}) async {
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(),
    accountDisplayNameStore: _Names(),
    vaultService: MemoryVaultService(
      state: empty ? VaultState.empty : VaultState.locked,
      profile: empty ? null : RecoveryProfile.androidStrongBox.wireId,
    ),
    initialStage: empty ? AppStage.protection : AppStage.shell,
  );
  await app.refreshInventory();
  await app.runCapabilityProbe();
  return (app: app, signer: signer);
}

Future<_Rig> _problemRig(VaultState state) async {
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(),
    vaultService: MemoryVaultService(state: state),
  );
  await app.refreshInventory();
  return (app: app, signer: signer);
}

Future<_Rig> _codedProblemRig(String inspectionCode) async {
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService()
    ..onInventory = () async => VaultInventory.fromNative({
      'version': 1,
      'state': 'unavailable',
      'recoveryEligible': false,
      'inspectionCode': inspectionCode,
    });
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(),
    vaultService: vault,
  );
  await app.refreshInventory();
  return (app: app, signer: signer);
}

Future<_Rig> _profileChangedRig() async {
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: RecoveryProfile.androidStrongBox.wireId,
  );
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(),
    vaultService: vault,
  );
  await app.refreshInventory();
  vault.profile = RecoveryProfile.androidTee.wireId;
  await app.refreshInventory();
  return (app: app, signer: signer);
}

Future<_Rig> _setupProblemRig({required bool cleanup}) async {
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService();
  final recovery = RecordingRecoveryService()
    ..onLaunch = cleanup
        ? () => Future.error(const NativeFailure('vault_storage'))
        : () async => RecoveryOutcome.completed;
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(),
    vaultService: vault,
    recoveryService: recovery,
  );
  await app.refreshInventory();
  app.begin();
  app.inspectProtection();
  await app.runCapabilityProbe();
  await app.launchRecovery(
    cleanup ? RecoveryMode.restore : RecoveryMode.create,
  );
  return (app: app, signer: signer);
}

Widget _frame(
  CaptureViewport viewport,
  GlobalKey boundary,
  Widget child, {
  TargetPlatform? platform,
}) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(viewport.brightness).copyWith(platform: platform),
    home: _CatalogAppearanceHost(brightness: viewport.brightness, child: child),
  ),
);

Widget _reviewFrame(
  CaptureViewport viewport,
  GlobalKey boundary, {
  required String title,
  required Widget body,
}) => _frame(
  viewport,
  boundary,
  Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: body),
  ),
);

Widget _longAmountDetailsFrame(CaptureViewport viewport, GlobalKey boundary) =>
    _reviewFrame(
      viewport,
      boundary,
      title: 'Review migration',
      body: HazeDetailsRow(
        label: 'Transaction details',
        semanticsIdentifier: VaultSemanticIds.reviewTransactionDetails,
        child: SpendReviewBody(
          review: spend_fixtures.spendReviewFixture('migration-full-precision'),
          accountName: AccountDisplayName.defaultAccount0,
        ),
      ),
    );

List<int> _identityHex(String value) => [
  for (var offset = 0; offset < value.length; offset += 2)
    int.parse(value.substring(offset, offset + 2), radix: 16),
];

Widget _opaqueZeroDetailsFrame(CaptureViewport viewport, GlobalKey boundary) {
  final source = File('test/fixtures/vault2084_opaque_native_review.json')
      .readAsStringSync();
  final raw = Map<String, dynamic>.from(jsonDecode(source) as Map);
  final native = NativeSpendReview.decodeJson(
    source,
    identity: NativeSpendReviewIdentity(
      requestId: _identityHex(raw['request_id'] as String),
      requestDigest: _identityHex(raw['request_digest'] as String),
      accountCommitment: _identityHex(raw['account_commitment'] as String),
      reviewHash: _identityHex(raw['review_hash'] as String),
      effectHash: _identityHex(raw['effect_hash'] as String),
      shieldedSighash: _identityHex(raw['shielded_sighash'] as String),
    ),
  );
  final review = native.review;
  return _reviewFrame(
    viewport,
    boundary,
    title: ScreenCopy.transactionDetails,
    body: SpendReviewDetails(
      review: review,
      outputs: verifiedSpendOutputs(review, AccountDisplayName.defaultAccount0),
      singleSendAccountLabel: AccountDisplayName.defaultAccount0.signingLabel,
    ),
  );
}

Map<String, Object?> _entry({
  required String flow,
  required int step,
  required String id,
  required String state,
  required String title,
  required String note,
  Object? light,
  Object? dark,
  Object? denseLight,
  Object? denseDark,
  String? missing,
}) {
  final value = <String, Object?>{
    'flow': flow,
    'step': step,
    'screen_id': id,
    'state': state,
    'title': title,
    'note': note,
  };
  if (light != null) value['light'] = light;
  if (dark != null) value['dark'] = dark;
  if (denseLight != null) value['dense_light'] = denseLight;
  if (denseDark != null) value['dense_dark'] = denseDark;
  if (missing != null) value['missing'] = missing;
  return value;
}

typedef _ExpectedCatalogState = ({
  String title,
  String reason,
  List<String> controls,
});

final _requestFailureStates = <String, _ExpectedCatalogState>{
  'request-error-expired': (
    title: 'Review expired',
    reason: controllerMessageText(SharedRequestController.expiredMessage),
    controls: ['Scan new request', 'Close request'],
  ),
  'request-error-cancelled': (
    title: 'Request cancelled',
    reason: 'This request was stopped. Start a new scan when you are ready.',
    controls: ['Try again', 'Close request'],
  ),
  'request-error-camera-permission': (
    title: 'Camera access needed',
    reason: 'Camera permission is required. Allow it in settings and retry.',
    controls: ['Open Settings', 'Close request'],
  ),
  'request-error-wrong-network': (
    title: 'Wrong network',
    reason: controllerMessageText(SharedRequestController.wrongNetworkMessage),
    controls: ['Open Vault settings', 'Close request'],
  ),
  'request-error-invalid-input': (
    title: ScreenCopy.requestMalformed,
    reason: ScreenCopy.retryUnreadableRequest,
    controls: [ScreenCopy.tryAgain, ScreenCopy.closeRequest],
  ),
  'request-error-account-mismatch': (
    title: ScreenCopy.requestAccountMismatch,
    reason: ScreenCopy.checkRequestAccount,
    controls: [ScreenCopy.closeRequest],
  ),
  'request-error-signing-failed': (
    title: ScreenCopy.requestSigningFailed,
    reason: ScreenCopy.prepareNewRequest,
    controls: [ScreenCopy.closeRequest],
  ),
  'request-error-resource-limit': (
    title: 'Request exceeds supported limits',
    reason: controllerMessageText(SharedRequestController.resourceLimitMessage),
    controls: ['Close request'],
  ),
  'request-error-sapling': (
    title: "This payment can't be signed here",
    reason: controllerMessageText(
      SharedRequestController.unsupportedAddressMessage,
    ),
    controls: ['Close request'],
  ),
  'request-error-verification': (
    title: "Couldn't verify this request",
    reason: 'The request could not be verified. Try scanning again.',
    controls: ['Try again', 'Close request'],
  ),
};

void _assertExpectedCatalogState(WidgetTester tester, String id) {
  if (id == '2084-opaque-zero-details') {
    expect(find.byType(SpendReviewDetails), findsOneWidget, reason: id);
    expect(
      find.byKey(const ValueKey('opaque-zero-output-orchard')),
      findsOneWidget,
      reason: id,
    );
    expect(
      find.byKey(const ValueKey('opaque-zero-output-ironwood')),
      findsOneWidget,
      reason: id,
    );
    expect(find.text(ScreenCopy.outputs), findsWidgets, reason: id);
    return;
  }
  if (id == 'recovery-expired' || id == 'vault-problem-network-mismatch') {
    expect(
      find.text(
        id == 'recovery-expired'
            ? 'Viewing stopped'
            : 'Signing network mismatch',
      ),
      findsOneWidget,
      reason: id,
    );
    expect(find.byType(HazeStatusPanel), findsOneWidget, reason: id);
    expect(find.text('Details for support'), findsOneWidget, reason: id);
    return;
  }
  final expected = _requestFailureStates[id];
  if (expected != null) {
    expect(find.text(expected.title), findsOneWidget, reason: id);
    expect(
      find.text(expected.reason),
      const {
            'request-error-expired',
            'request-error-camera-permission',
            'request-error-wrong-network',
            'request-error-verification',
            'request-error-cancelled',
          }.contains(id)
          ? findsNothing
          : findsOneWidget,
      reason: id,
    );
    for (final control in expected.controls) {
      expect(find.text(control), findsOneWidget, reason: id);
    }
    if (id == 'request-error-wrong-network') {
      expect(
        tester
            .widget<HazeButton>(
              vaultControlAncestor<HazeButton>(VaultSemanticIds.settingsEntry),
            )
            .kind,
        HazeButtonKind.primary,
      );
      expect(
        tester
            .widget<HazeButton>(
              vaultControlAncestor<HazeButton>(
                VaultSemanticIds.actionCloseRequest,
              ),
            )
            .kind,
        HazeButtonKind.secondary,
      );
    }
    expect(find.text('Restart Vizor Vault'), findsNothing, reason: id);
    return;
  }
  if (id == 'batch-review') {
    expect(find.byType(SigningIntentReview), findsOneWidget, reason: id);
    expect(find.text('2 transactions'), findsOneWidget, reason: id);
    expect(find.text("Couldn't verify this request"), findsNothing, reason: id);
  }
  if (id == 'independent-batch-review') {
    expect(find.byType(SigningIntentReview), findsOneWidget, reason: id);
    expect(find.text('3 transactions'), findsOneWidget, reason: id);
    expect(find.text("Couldn't verify this request"), findsNothing, reason: id);
  }
  if (id == 'multi-recipient-review') {
    expect(find.byType(SigningIntentReview), findsOneWidget, reason: id);
    expect(find.text('Network fee'), findsOneWidget, reason: id);
  }
  if (id == 'account-connect-qr') {
    expect(vaultControl(VaultSemanticIds.screenAccountQr), findsOneWidget);
    expect(find.byType(QrFramePlayer), findsOneWidget, reason: id);
    expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
  }
  if (id == 'protection-restore') {
    expect(find.text('Restore wallet'), findsOneWidget, reason: id);
    expect(find.text('Create wallet'), findsNothing, reason: id);
    expect(find.text('Secure chip'), findsOneWidget, reason: id);
    expect(find.text('Other options'), findsNothing, reason: id);
  }
  if (id == 'recovery-unlock-android' || id == 'recovery-unlock-ios') {
    expect(find.text('Trouble unlocking'), findsOneWidget, reason: id);
    expect(find.text('Try your screen lock again'), findsOneWidget, reason: id);
    expect(find.text('Unlock wallet'), findsOneWidget, reason: id);
    expect(find.text('Ready to sign'), findsNothing, reason: id);
    return;
  }
}

Future<Widget> _remainingRequestsFrame(
  WidgetTester tester,
  CaptureViewport viewport,
  GlobalKey boundary, {
  void Function(Future<void> Function())? bindCleanup,
}) async {
  await _selectCatalogNetwork(1);
  late final RecordingSharedSpendService service;
  service = RecordingSharedSpendService(
    review: _mainnetMemberReview(),
    canonicalRound: true,
    autoClose: false,
    roundReviewBuilder: (id) => {
      ...service.defaultRoundReview(id),
      'roundCount': 2,
      'final_round': false,
    },
  )..installChannel();
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    ),
    passphraseService: PassphraseFake(),
    sharedSpendService: service,
    requestCameraService: RequestCamera(),
    waitForHiddenFrame: Future<void>.value,
  );
  var disposed = false;
  Future<void> cleanup() async {
    if (disposed) return;
    disposed = true;
    await app.requests.close(terminal: true);
    app.dispose();
    signer.dispose();
    await service.dispose();
  }

  addTearDown(cleanup);
  bindCleanup?.call(cleanup);
  await app.refreshInventory();
  await app.openRequestReview();
  service.emitScanReady(app.requests.operationId!);
  await tester.runAsync(() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  });
  await app.requests.approve();
  expect(app.requests.phase, RequestPhase.responded);
  final frame =
      (jsonDecode(
            File('../fixtures/native-vault/response-display.json')
                .readAsStringSync(),
          ) as Map)['frames'][0]
          as Map;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(AppVersionService.channel, (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        return switch (call.method) {
          'beginQrPresentation' => {
            'version': 1,
            'id': args['id'],
            'status': 'active',
          },
          'endQrPresentation' => {
            'version': 1,
            'id': args['id'],
            'status': 'ended',
          },
          'sharedSpendResponseFrame' => {
            'version': 1,
            'id': args['id'],
            'displayId': args['displayId'],
            'index': args['index'],
            'count': 2,
            'size': frame['size'],
            'modules': Uint8List.fromList(
              (frame['modules'] as String).codeUnits,
            ),
          },
          'concealSharedSpendResponse' => {
            'version': 1,
            'id': args['id'],
            'status': 'hidden',
          },
          'terminateSigningOperation' || 'acknowledgeSharedSpendHidden' => {
            'version': 1,
            'id': args['id'],
            'status': 'closed',
          },
          _ => throw StateError('Unexpected capture method ${call.method}'),
        };
      });
  return _frame(viewport, boundary, ProductShell(controller: app));
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          AppVersionService.channel,
          _catalogMetadataCall,
        ),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppVersionService.channel, null),
  );

  testWidgets(
    'remaining-requests capture fixture retains its response until exit confirmation',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _selectCatalogNetwork(1);
      configureCaptureViewport(tester, _phoneViewports.first, safeArea: true);
      late Future<void> Function() cleanup;
      await tester.pumpWidget(
        await _remainingRequestsFrame(
          tester,
          _phoneViewports.first,
          GlobalKey(),
          bindCleanup: (value) => cleanup = value,
        ),
      );
      await tester.pumpAndSettle();
      final requests = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller
          .requests;
      expect(
        requests.phase,
        RequestPhase.responded,
        reason:
            '${requests.responseFailureBoundary?.name}/${requests.responseFailureCode}/${requests.message?.code.name}',
      );
      expect(find.text('Scan response'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(find.text('Cancel remaining requests?'), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.requestKeepSigning), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(cleanup);
      expect(requests.hasOwner, isFalse);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            AppVersionService.channel,
            _catalogMetadataCall,
          );
    },
  );

  testWidgets(
    'cancelled-request catalog expectation follows the current error screen',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final service = RecordingSharedSpendService(autoClose: false)
        ..onStart = (_) async => throw const NativeFailure('cancelled');
      service.installChannel();
      final controller = SharedRequestController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: Future<void>.value,
      );
      addTearDown(() async {
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      await tester.pumpWidget(
        _frame(
          _phoneViewports.first,
          GlobalKey(),
          SharedRequestScreen(
            controller: controller,
            accountName: AccountDisplayName.defaultAccount0,
            presentationService: _PresentationEffects(),
            onExit: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      _assertExpectedCatalogState(tester, 'request-error-cancelled');
      expect(tester.takeException(), isNull);
    },
  );

  for (final id in ['recovery-expired', 'vault-problem-network-mismatch']) {
    testWidgets('support-status catalog fixture renders actual $id widgets', (
      tester,
    ) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      late final _Rig rig;
      if (id == 'vault-problem-network-mismatch') {
        rig = await _codedProblemRig('APP-I09');
      } else {
        final signer = VaultController(CustodyObservationNative());
        final phrase = RecordingPhraseService()
          ..onLaunch = () async => throw const NativeFailure('vault_expired');
        final app = AppController(
          signer,
          phraseService: phrase,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        );
        await app.refreshInventory();
        app.openPhraseView();
        app.acknowledgePhrase(true);
        await app.launchPhraseView();
        rig = (app: app, signer: signer);
      }
      addTearDown(() {
        rig.app.dispose();
        rig.signer.dispose();
      });
      await tester.pumpWidget(
        _frame(
          _phoneViewports.first,
          GlobalKey(),
          ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      _assertExpectedCatalogState(tester, id);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'long-amount catalog fixture opens the existing production details sheet',
    (tester) async {
      configureCaptureViewport(tester, _phoneViewports.first, safeArea: true);
      await tester.pumpWidget(
        _longAmountDetailsFrame(_phoneViewports.first, GlobalKey()),
      );
      await tester.pumpAndSettle();
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        find.textContaining('142.22500001', findRichText: true),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
  );

  if (!_captureEnabled) {
    testWidgets(
      'captures the reviewable Vault screen catalog (enable UIUX_ROUND2_CAPTURE)',
      (_) async {},
      skip: true,
    );
    return;
  }
  testWidgets('captures the reviewable Vault screen catalog', (tester) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _selectCatalogNetwork(1);
    final rendered = <String, Map<String, Object>>{};

    Future<void> capture(
      String id,
      CaptureViewport viewport,
      Future<Widget> Function(GlobalKey boundary) build, {
      bool settle = true,
      Future<void> Function()? afterPump,
      Future<void> Function()? afterUnmount,
    }) async {
      if (_captureFilter.isNotEmpty && !_captureFilter.contains(id)) return;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            AppVersionService.channel,
            _catalogMetadataCall,
          );
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(await build(boundary));
      if (settle) {
        await tester.pumpAndSettle();
      } else {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await precacheVisibleImages(tester);
      await tester.pump();
      await afterPump?.call();
      _assertExpectedCatalogState(tester, id);
      Future<String> snapshot(String scenario) async {
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: scenario,
          viewport: viewport,
          primaryControls: const [],
          evidence: {
            'catalog': 'Vizor Vault screen catalog',
            'renderPath': 'production widget with public synthetic fixture',
            'renderingDartFile': _catalogDartFile(id),
            'productSource': _productSourceRevision,
            'harnessSource': _harnessSourceRevision,
            'nativeAuthenticationExecuted': false,
            'physicalDeviceTested': false,
          },
          devicePixelRatio: 3,
        );
        return '$scenario-${viewport.name}.png';
      }

      final verticalPositions =
          find
              .byType(Scrollable)
              .evaluate()
              .map((element) => (element as StatefulElement).state)
              .whereType<ScrollableState>()
              .map((state) => state.position)
              .where(
                (position) =>
                    axisDirectionToAxis(position.axisDirection) ==
                        Axis.vertical &&
                    position.maxScrollExtent > 1,
              )
              .toList()
            ..sort((a, b) => b.maxScrollExtent.compareTo(a.maxScrollExtent));
      if (verticalPositions.isEmpty) {
        rendered.putIfAbsent(id, () => {})[viewport.name] = await snapshot(id);
      } else {
        final position = verticalPositions.first;
        final offsets = <double>[0];
        final stride = viewport.size.height * 0.75;
        for (
          var offset = stride;
          offset < position.maxScrollExtent;
          offset += stride
        ) {
          offsets.add(offset);
        }
        offsets.add(position.maxScrollExtent);
        final segments = <String>[];
        for (var index = 0; index < offsets.length; index++) {
          position.jumpTo(offsets[index]);
          await tester.pump();
          segments.add(await snapshot('$id-s${index + 1}'));
        }
        rendered.putIfAbsent(id, () => {})[viewport.name] = segments;
      }
      final details = await captureCatalogDetailsSheets(
        tester,
        screenId: id,
        viewportSize: viewport.size,
        devicePixelRatio: 3,
        snapshot: snapshot,
      );
      if (details.isNotEmpty) {
        final renderedEntry = rendered.putIfAbsent(id, () => {});
        final detailsByViewport =
            renderedEntry['details_sheets'] is Map<String, Object>
            ? renderedEntry['details_sheets']! as Map<String, Object>
            : <String, Object>{};
        detailsByViewport[viewport.name] = details;
        renderedEntry['details_sheets'] = detailsByViewport;
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await afterUnmount?.call();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            AppVersionService.channel,
            _catalogMetadataCall,
          );
    }

    Future<Widget> homeArtFrame(
      CaptureViewport viewport,
      GlobalKey boundary,
      HomeArt art, {
      bool settings = false,
    }) async {
      final rig = await _rig();
      if (settings) rig.app.selectSection(AppSection.settings);
      final artController = HomeArtController(_CatalogHomeArtStore(art));
      await artController.load();
      expect(artController.value, art);
      addTearDown(() {
        artController.dispose();
        rig.app.dispose();
        rig.signer.dispose();
      });
      return _frame(
        viewport,
        boundary,
        HomeArtScope(
          controller: artController,
          child: ProductShell(controller: rig.app),
        ),
      );
    }

    for (final viewport in _catalogViewports) {
      await _selectCatalogNetwork(1);
      await capture('2084-opaque-zero-details', viewport, (boundary) async {
        await _selectCatalogNetwork(2);
        return _opaqueZeroDetailsFrame(viewport, boundary);
      }, afterUnmount: () => _selectCatalogNetwork(1));
      await capture('storage-opening', viewport, (boundary) async {
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        return _frame(viewport, boundary, ProductShell(controller: app));
      }, settle: false);
      await capture('first-run-welcome', viewport, (boundary) async {
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(state: VaultState.empty),
        );
        await app.refreshInventory();
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        return _frame(viewport, boundary, ProductShell(controller: app));
      });
      await capture('storage-preparation', viewport, (boundary) async {
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(state: VaultState.empty),
        );
        await app.refreshInventory();
        app.begin();
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        final connections = ConnectionStateController(ConnectionFake());
        connections.onLifecycle(AppLifecycleState.resumed);
        addTearDown(connections.dispose);
        return _frame(
          viewport,
          boundary,
          ProductShell(controller: app, connectionState: connections),
        );
      });
      for (final unsupported in const [false, true]) {
        await capture(
          unsupported ? 'protection-unsupported' : 'protection-pending',
          viewport,
          (boundary) async {
            final native = CustodyObservationNative();
            if (unsupported) native.status = 'unsupported';
            final signer = VaultController(native);
            final app = AppController(
              signer,
              passphraseService: PassphraseFake(),
              accountDisplayNameStore: _Names(),
              vaultService: MemoryVaultService(state: VaultState.empty),
              initialStage: AppStage.protection,
            );
            if (unsupported) await app.runCapabilityProbe();
            addTearDown(() {
              app.dispose();
              signer.dispose();
            });
            return _frame(viewport, boundary, ProductShell(controller: app));
          },
          settle: unsupported,
        );
      }
      await capture('protection-restore', viewport, (boundary) async {
        final rig = await _rig(empty: true);
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        return _frame(
          viewport,
          boundary,
          ProtectionScreen(
            controller: rig.app,
            setupMode: RecoveryMode.restore,
          ),
        );
      });
      for (final scene in ['preparation-ready', 'home-ready', 'settings']) {
        await capture(scene, viewport, (boundary) async {
          final rig = await _rig(empty: scene == 'preparation-ready');
          addTearDown(() {
            rig.app.dispose();
            rig.signer.dispose();
          });
          if (scene == 'settings') {
            rig.app.selectSection(AppSection.settings);
          }
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        }, settle: false);
      }
      if (_canvasFinalCapture) {
        for (final art in HomeArt.values) {
          await capture(
            'home-art-${art.name}',
            viewport,
            (boundary) => homeArtFrame(viewport, boundary, art),
            settle: false,
          );
          await capture(
            'home-art-picker-${art.name}',
            viewport,
            (boundary) => homeArtFrame(viewport, boundary, art, settings: true),
            afterPump: () async {
              final row = vaultControl('vault.settings.home_image');
              await tester.scrollUntilVisible(row, 160);
              await tester.tap(row);
              await tester.pumpAndSettle();
              expect(
                find.bySemanticsLabel(
                  ScreenCopy.homeArtPageLabel(
                    ScreenCopy.homeArtNames[art.name]!,
                    art.index + 1,
                    HomeArt.values.length,
                  ),
                ),
                findsOneWidget,
              );
            },
          );
        }
        for (final origin in VaultSetupOrigin.values) {
          await capture('home-guidance-introduction-${origin.name}', viewport, (
            boundary,
          ) async {
            final rig = await _rig();
            rig.app
              ..connectionIntroductionPending = true
              ..setupMetadata = VaultSetupMetadata(
                origin: origin,
                month: '2026-11',
              )
              ..notifyListeners();
            addTearDown(() {
              rig.app.dispose();
              rig.signer.dispose();
            });
            return _frame(
              viewport,
              boundary,
              ProductShell(controller: rig.app),
            );
          }, settle: false);
        }
        await capture('home-guidance-connection-warning', viewport, (
          boundary,
        ) async {
          final rig = await _rig();
          final service = ConnectionFake()
            ..result = const ConnectionObservation(
              support: ConnectionSupport.observed,
              airplaneMode: ConnectionSetting.off,
              wifi: ConnectionSetting.on,
              bluetooth: ConnectionSetting.off,
              usbDebugging: UsbDebuggingSetting.unknown,
            );
          final connections = ConnectionStateController(service)
            ..onLifecycle(AppLifecycleState.resumed);
          await tester.runAsync(() async {
            for (var tick = 0; tick < 4; tick++) {
              await Future<void>.delayed(Duration.zero);
            }
          });
          expect(connections.observation.warning, isNotNull);
          addTearDown(() {
            connections.dispose();
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(
            viewport,
            boundary,
            ProductShell(controller: rig.app, connectionState: connections),
          );
        }, settle: false);
        await capture('home-guidance-unavailable', viewport, (boundary) async {
          final signer = VaultController(CustodyObservationNative());
          final passphrase = PassphraseFake()
            ..selected = WalletContextKind.unavailable;
          final app = AppController(
            signer,
            passphraseService: passphrase,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            ),
            initialStage: AppStage.shell,
          );
          await app.refreshInventory();
          expect(app.homeAccessUnavailable, isTrue);
          addTearDown(() {
            app.dispose();
            signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: app));
        }, settle: false);
        await capture('home-guidance-failure', viewport, (boundary) async {
          final signer = VaultController(CustodyObservationNative());
          final request = RecordingSharedSpendService();
          final unified = RecordingUnifiedScanService();
          final app = AppController(
            signer,
            passphraseService: PassphraseFake(),
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            ),
            sharedSpendService: request,
            requestCameraService: RequestCamera(),
            unifiedScanService: unified,
            unifiedCameraService: RequestCamera(),
            waitForHiddenFrame: () async {},
          );
          await app.refreshInventory();
          await app.openUnifiedScan();
          final session = unified.session;
          unified.eventsController.add(
            UnifiedScanEvent.fromNative({
              'version': 1,
              'id': session.id,
              'handle': session.handle,
              'generation': session.generation,
              'phase': 'error',
              'result': {'code': 'native'},
            }),
          );
          await tester.runAsync(() async {
            for (var tick = 0; tick < 12; tick++) {
              await Future<void>.delayed(Duration.zero);
            }
          });
          expect(app.stage, AppStage.shell);
          expect(app.unifiedScanFailureNotice, isNotNull);
          addTearDown(() async {
            app.dispose();
            signer.dispose();
            await request.dispose();
            await unified.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: app));
        }, settle: false);
      }
      for (final close in [false, true]) {
        await capture(
          close ? 'home-passphrase-closed' : 'home-passphrase-open',
          viewport,
          (boundary) async {
            final rig = await _rig();
            addTearDown(() {
              rig.app.dispose();
              rig.signer.dispose();
            });
            expect(rig.app.canManagePassphraseWallet, isTrue);
            await rig.app.openPassphraseWallet();
            expect(rig.app.hasPassphraseWallet, isTrue);
            if (close) {
              await rig.app.closePassphraseWallet();
              expect(rig.app.hasPassphraseWallet, isFalse);
            }
            return _frame(
              viewport,
              boundary,
              ProductShell(controller: rig.app),
            );
          },
          settle: false,
        );
      }
      await _selectCatalogNetwork(2);
      await capture('home-testnet-caution', viewport, (boundary) async {
        final rig = await _rig();
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        return _frame(viewport, boundary, ProductShell(controller: rig.app));
      }, settle: false);
      await _selectCatalogNetwork(1);
      for (final id in const ['network-success', 'network-cancelled']) {
        await _selectCatalogNetwork(id == 'network-success' ? 2 : 1);
        await capture(id, viewport, (boundary) async {
          final rig = await _rig();
          rig.app.selectSection(AppSection.settings);
          addTearDown(() {
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        }, settle: false);
      }
      await _selectCatalogNetwork(1);
      for (final state in const ['off', 'on', 'refused']) {
        await capture(
          switch (state) {
            'on' => 'auto-close-enable',
            'refused' => 'auto-close-refused',
            _ => 'auto-close-off',
          },
          viewport,
          (boundary) async {
            final signer = VaultController(CustodyObservationNative());
            final preference = _QrPreference(
              state != 'off',
              outcome: state == 'refused'
                  ? QrAutoCloseOutcome.denied
                  : QrAutoCloseOutcome.committed,
            );
            final app = AppController(
              signer,
              passphraseService: PassphraseFake(),
              accountDisplayNameStore: _Names(),
              qrAutoCloseService: preference,
              vaultService: MemoryVaultService(
                state: VaultState.locked,
                profile: RecoveryProfile.androidStrongBox.wireId,
              ),
            );
            await app.refreshInventory();
            await app.qrAutoClose.load();
            expect(app.qrAutoClose.enabled, state != 'off');
            app.selectSection(AppSection.settings);
            addTearDown(() {
              app.dispose();
              signer.dispose();
            });
            return _frame(viewport, boundary, ProductShell(controller: app));
          },
          afterPump: () async {
            final control = find.byKey(const ValueKey('qr-auto-close-switch'));
            await tester.scrollUntilVisible(control, 180);
            await tester.pump(const Duration(milliseconds: 300));
            if (state == 'refused') {
              await tester.tap(control);
              await tester.pump(const Duration(milliseconds: 300));
            }
            final toggle = find.descendant(
              of: control,
              matching: find.byWidgetPredicate(
                (widget) => widget is HazeSettingsToggle,
              ),
            );
            expect(toggle, findsOneWidget, reason: state);
            final switchWidget = tester.widget<HazeSettingsToggle>(toggle);
            expect(switchWidget.value, state != 'off', reason: state);
            final thumbBounds = tester.getRect(toggle);
            expect(thumbBounds.width, greaterThan(0), reason: state);
            expect(thumbBounds.height, greaterThan(0), reason: state);
            expect(
              (Offset.zero & viewport.size).contains(thumbBounds.center),
              isTrue,
              reason: '$state thumb must be inside the visible viewport',
            );
          },
          settle: false,
        );
      }
      await capture(
        'review-long-amount-details',
        viewport,
        (boundary) async => _longAmountDetailsFrame(viewport, boundary),
        afterPump: () async {
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.tap(details);
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsOneWidget);
        },
      );
      await capture(
        'details-sheet',
        viewport,
        (boundary) async {
          final rig = await _rig();
          rig.app.selectSection(AppSection.settings);
          addTearDown(() {
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        },
        afterPump: () async {
          final row = vaultControl(VaultSemanticIds.settingsProtection);
          await tester.scrollUntilVisible(row, 160);
          await tester.tap(row);
          await tester.pumpAndSettle();
        },
      );
      await capture('home-busy', viewport, (boundary) async {
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          initialStage: AppStage.shell,
        );
        await app.refreshInventory();
        app.inventoryBusy = true;
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        return _frame(viewport, boundary, ProductShell(controller: app));
      }, settle: false);
      await capture('account-connect-consent', viewport, (boundary) async {
        final rig = await _rig();
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        rig.app.openAccountReveal();
        return _frame(viewport, boundary, ProductShell(controller: rig.app));
      });
      TestGesture? accountSlide;
      await capture(
        'account-connect-slide',
        viewport,
        (boundary) async {
          final rig = await _rig();
          rig.app.openAccountReveal();
          addTearDown(() async {
            await accountSlide?.up();
            await rig.app.closeAccountReveal();
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        },
        afterPump: () async {
          final rect = tester.getRect(find.byType(SlideToApprove));
          accountSlide = await tester.startGesture(
            rect.centerLeft + const Offset(24, 0),
          );
          await accountSlide!.moveTo(rect.center);
          await tester.pump();
        },
      );
      for (final preparing in const [true, false]) {
        await capture(
          preparing ? 'account-connect-preparing' : 'account-connect-qr',
          viewport,
          (boundary) async {
            final signer = VaultController(CustodyObservationNative());
            final account = RecordingAccountService()
              ..onReveal = () async => AccountDisplay.fromNative(
                fixture(),
                lifetime: const UntimedQrLifetime(),
              );
            final presentation = _CatalogPresentation();
            if (preparing) presentation.pending = Completer<void>();
            final app = AppController(
              signer,
              passphraseService: PassphraseFake(),
              vaultService: MemoryVaultService(
                state: VaultState.locked,
                profile: RecoveryProfile.androidStrongBox.wireId,
              ),
              accountService: account,
            );
            await app.refreshInventory();
            app.openAccountReveal();
            app.acknowledgeAccount(true);
            await app.revealAccount();
            addTearDown(() async {
              presentation.pending?.complete();
              await app.closeAccountReveal();
              app.dispose();
              signer.dispose();
              await account.privacy.close();
            });
            return _frame(
              viewport,
              boundary,
              AccountScreen(controller: app, presentationService: presentation),
            );
          },
          settle: !preparing,
        );
      }
      await capture('account-connect-done', viewport, (boundary) async {
        final rig = await _rig();
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        return _frame(viewport, boundary, ProductShell(controller: rig.app));
      });
      await capture('address-verifying', viewport, (boundary) async {
        final service = RecordingAddressService();
        final controller = AddressController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: Future<void>.value,
        )..phase = AddressPhase.verifying;
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await service.privacy.close();
        });
        return _frame(
          viewport,
          boundary,
          AddressScreen(
            controller: controller,
            onExit: controller.close,
            accountName: AccountDisplayName.defaultAccount0,
          ),
        );
      }, settle: false);
      await capture('address-wrong-network', viewport, (boundary) async {
        final service = RecordingAddressService()
          ..onStart = (id) async => AddressScanSession.fromReply({
            'version': 1,
            'id': id,
            'handle': '3'.padLeft(64, '0'),
            'lifetime': {'kind': 'untimed'},
          }, id);
        final controller = AddressController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: Future<void>.value,
        );
        await controller.start();
        final handle = controller.scanHandle!;
        controller.acceptCameraResult(controller.operationId!, handle, {
          'ok': true,
          'handle': handle,
          'status': 'addressInvalid',
        });
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await service.privacy.close();
        });
        return _frame(
          viewport,
          boundary,
          AddressScreen(
            controller: controller,
            onExit: controller.close,
            accountName: AccountDisplayName.defaultAccount0,
          ),
        );
      }, settle: false);
      for (final result in const {
        'address-check-match': 'rotated_external',
        'address-check-change': 'internal_change',
        'address-check-mismatch': 'other_account',
      }.entries) {
        await capture(result.key, viewport, (boundary) async {
          final service = RecordingAddressService()
            ..onStart = (id) async {
              return AddressScanSession.fromReply({
                'version': 1,
                'id': id,
                'handle': '1'.padLeft(64, '0'),
                'lifetime': {'kind': 'untimed'},
              }, id);
            }
            ..onVerify = (id, handle) async =>
                _catalogAddressResult(id, handle, result.value);
          final controller = AddressController(
            service,
            camera: RequestCamera(),
            waitForHiddenFrame: Future<void>.value,
          );
          await controller.start();
          final handle = controller.scanHandle!;
          controller.acceptCameraResult(controller.operationId!, handle, {
            'ok': true,
            'handle': handle,
            'status': 'addressAccepted',
          });
          addTearDown(() async {
            await controller.close();
            controller.dispose();
            await service.privacy.close();
          });
          return _frame(
            viewport,
            boundary,
            AddressScreen(
              controller: controller,
              onExit: controller.close,
              accountName: AccountDisplayName.defaultAccount0,
            ),
          );
        });
      }
      await capture('recovery-guide', viewport, (boundary) async {
        final rig = await _rig();
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        rig.app.openRecoveryGuide();
        return _frame(viewport, boundary, ProductShell(controller: rig.app));
      });
      for (final variant in const [
        'exposure',
        'unlock-android',
        'unlock-ios',
      ]) {
        await capture('recovery-$variant', viewport, (boundary) async {
          final rig = variant == 'exposure'
              ? await _rig()
              : await _codedProblemRig('IOS-K03');
          rig.app.openRecoveryGuide(
            topic: variant == 'exposure'
                ? RecoveryTopic.phraseExposure
                : RecoveryTopic.unlockHelp,
          );
          addTearDown(() {
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(
            viewport,
            boundary,
            ProductShell(controller: rig.app),
            platform: variant == 'unlock-ios'
                ? TargetPlatform.iOS
                : TargetPlatform.android,
          );
        });
      }
      await capture('recovery-warning', viewport, (boundary) async {
        final rig = await _rig();
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        rig.app.openPhraseView();
        return _frame(viewport, boundary, ProductShell(controller: rig.app));
      });
      TestGesture? phraseSlide;
      await capture(
        'recovery-mid-slide',
        viewport,
        (boundary) async {
          final rig = await _rig();
          rig.app.openPhraseView();
          addTearDown(() async {
            await phraseSlide?.up();
            await rig.app.closePhraseView();
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        },
        afterPump: () async {
          final rect = tester.getRect(find.byType(SlideToApprove));
          phraseSlide = await tester.startGesture(
            rect.centerLeft + const Offset(24, 0),
          );
          await phraseSlide!.moveTo(rect.center);
          await tester.pump();
        },
      );
      await capture('recovery-expired', viewport, (boundary) async {
        final signer = VaultController(CustodyObservationNative());
        final phrase = RecordingPhraseService()
          ..onLaunch = () async => throw const NativeFailure('vault_expired');
        final app = AppController(
          signer,
          phraseService: phrase,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        );
        await app.refreshInventory();
        app.openPhraseView();
        app.acknowledgePhrase(true);
        await app.launchPhraseView();
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        return _frame(viewport, boundary, ProductShell(controller: app));
      });
      await capture('remove-intro', viewport, (boundary) async {
        final rig = await _rig();
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        rig.app.openRetirement();
        return _frame(viewport, boundary, ProductShell(controller: rig.app));
      });
      for (final state in const [
        'mid-slide',
        'pending',
        'cancelled',
        'removed',
      ]) {
        Completer<RetirementStatus>? pending;
        TestGesture? gesture;
        await capture(
          switch (state) {
            'mid-slide' => 'remove-final',
            'pending' => 'remove-pending',
            'cancelled' => 'remove-cancelled',
            _ => 'remove-complete',
          },
          viewport,
          (boundary) async {
            final signer = VaultController(CustodyObservationNative());
            final vault = MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            );
            final service = RecordingRetirementService();
            if (state == 'pending') {
              pending = Completer<RetirementStatus>();
              service.onLaunch = (_) => pending!.future;
            } else if (state == 'cancelled') {
              service.onLaunch = (_) async => RetirementStatus.cancelled;
            } else if (state == 'removed') {
              service.onLaunch = (_) async {
                vault
                  ..state = VaultState.empty
                  ..profile = null;
                return RetirementStatus.removed;
              };
            }
            final app = AppController(
              signer,
              passphraseService: PassphraseFake(),
              retirementService: service,
              networkService: RemovalNetworkService(),
              vaultService: vault,
            );
            await app.refreshInventory();
            app.openRetirement();
            addTearDown(() async {
              if (pending case final value? when !value.isCompleted) {
                value.complete(RetirementStatus.cancelled);
                await Future<void>.delayed(Duration.zero);
              }
              await gesture?.up();
              app.dispose();
              signer.dispose();
            });
            return _frame(viewport, boundary, ProductShell(controller: app));
          },
          afterPump: () async {
            final slider = find.byType(SlideToApprove);
            if (state == 'mid-slide') {
              final rect = tester.getRect(slider);
              gesture = await tester.startGesture(
                rect.centerLeft + const Offset(24, 0),
              );
              await gesture!.moveTo(rect.center);
              await tester.pump();
            } else {
              tester.widget<SlideToApprove>(slider).onCompleted();
              if (state == 'pending') {
                await tester.pump(const Duration(milliseconds: 100));
              } else {
                await tester.pumpAndSettle();
              }
            }
          },
        );
      }
      for (final problem in const {
        'vault-problem-unavailable': VaultState.unavailable,
        'vault-problem-missing': VaultState.missing,
        'vault-problem-corrupt': VaultState.corrupt,
        'vault-problem-inconsistent': VaultState.inconsistent,
      }.entries) {
        await capture(problem.key, viewport, (boundary) async {
          final rig = await _problemRig(problem.value);
          addTearDown(() {
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        });
      }
      for (final problem in const {
        'vault-problem-authentication-required': 'IOS-K03',
        'vault-problem-network-mismatch': 'APP-I09',
      }.entries) {
        await capture(problem.key, viewport, (boundary) async {
          final rig = await _codedProblemRig(problem.value);
          addTearDown(() {
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        });
      }
      await capture('vault-problem-profile-changed', viewport, (
        boundary,
      ) async {
        final rig = await _profileChangedRig();
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        return _frame(viewport, boundary, ProductShell(controller: rig.app));
      });
      for (final problem in const {
        'vault-problem-setup-unverified': false,
        'vault-problem-cleanup-uncertain': true,
      }.entries) {
        await capture(problem.key, viewport, (boundary) async {
          final rig = await _setupProblemRig(cleanup: problem.value);
          addTearDown(() {
            rig.app.dispose();
            rig.signer.dispose();
          });
          return _frame(viewport, boundary, ProductShell(controller: rig.app));
        });
      }
      for (final scenario in [
        'max-no-change',
        'migration-full-precision',
        'many-recipients',
      ]) {
        final id = switch (scenario) {
          'max-no-change' => 'max-send-review',
          'many-recipients' => 'multi-recipient-review',
          _ => 'migration-review',
        };
        await capture(
          id,
          viewport,
          (boundary) async => _reviewFrame(
            viewport,
            boundary,
            title: scenario.startsWith('migration')
                ? 'Review migration'
                : 'Review send',
            body: scenario == 'many-recipients'
                ? SigningIntentReview(
                    amountZat: spendReviewFixture(scenario).externalPaymentZat,
                    action: 'You send',
                    review: spendReviewFixture(scenario),
                    accountName: AccountDisplayName.defaultAccount0,
                    detailsContent: SpendReviewBody(
                      review: spendReviewFixture(scenario),
                    ),
                  )
                : SpendReviewBody(
                    review: spendReviewFixture(scenario),
                    accountName: AccountDisplayName.defaultAccount0,
                  ),
          ),
        );
      }
      for (final scenario in const ['ordinary', 'batch', 'voting']) {
        await capture(
          switch (scenario) {
            'ordinary' => 'ordinary-send-review',
            'batch' => 'batch-review',
            _ => 'voting-review',
          },
          viewport,
          (boundary) async {
            await _selectCatalogNetwork(scenario == 'voting' ? 2 : 1);
            late final RecordingSharedSpendService service;
            service = RecordingSharedSpendService(
              review: scenario == 'voting' ? null : _mainnetMemberReview(),
              canonicalRound: true,
              autoClose: false,
              roundReviewBuilder: switch (scenario) {
                'batch' => (id) => repeatIndependentRoundMembers(
                  service.defaultRoundReview(id),
                  count: 2,
                ),
                'voting' => (id) => service.votingRoundReview(id),
                _ => null,
              },
            )..installChannel();
            final controller = SharedRequestController(
              service,
              camera: RequestCamera(),
              waitForHiddenFrame: Future<void>.value,
            );
            await controller.start();
            service.emitScanReady(controller.operationId!);
            addTearDown(() async {
              controller.dispose();
              await service.dispose();
            });
            return _frame(
              viewport,
              boundary,
              SharedRequestScreen(
                controller: controller,
                accountName: AccountDisplayName.defaultAccount0,
                presentationService: _PresentationEffects(),
                onExit: () async {},
              ),
            );
          },
        );
      }
      await capture('independent-batch-review', viewport, (boundary) async {
        final envelope = independentBatchReview();
        final profile = envelope['profile']! as String;
        final handle = envelope['handle']! as String;
        final id = 'c' * 64;
        final service = RecordingSharedSpendService(autoClose: false)
          ..adoptedReviewResult = {
            'profile': profile,
            'binding': {
              'profile': profile,
              'handle': handle,
              'batchDigest': envelope['batchDigest'],
              'reviewHash': envelope['reviewHash'],
            },
            'review': envelope['review'],
            'lifetime': {'kind': 'untimed'},
          }
          ..installChannel();
        final controller = SharedRequestController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: Future<void>.value,
        );
        final session = SharedSpendScanSession.fromUnifiedReply({
          'version': 1,
          'id': id,
          'handle': handle,
          'phase': 'scanning',
          'stagedFinalCandidate': false,
          'signingRound': false,
          'lifetime': {'kind': 'untimed'},
        }, id);
        final adoption = controller.prepareUnifiedSelection(
          session,
          UnifiedRequestState.scanReady,
          UnifiedScanProgress.fromNative({
            'uniqueFragments': 1,
            'expectedFragments': 1,
          }),
          confirmPresentation: () async {},
        );
        controller.commitUnifiedSelection(
          controller.prepareUnifiedSelectionCommit(
            adoption,
            const UntimedQrLifetime(),
          ),
        );
        await tester.runAsync(() async {
          for (var i = 0; i < 8; i++) {
            await Future<void>.delayed(Duration.zero);
          }
        });
        expect(controller.phase, RequestPhase.reviewing);
        addTearDown(() async {
          await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        return _frame(
          viewport,
          boundary,
          SharedRequestScreen(
            controller: controller,
            accountName: AccountDisplayName.defaultAccount0,
            presentationService: _PresentationEffects(),
            onExit: () async {},
          ),
        );
      });
      late Future<void> Function() cleanupRemainingRequests;
      await capture(
        'remaining-requests-confirmation',
        viewport,
        (boundary) async {
          return _remainingRequestsFrame(
            tester,
            viewport,
            boundary,
            bindCleanup: (cleanup) => cleanupRemainingRequests = cleanup,
          );
        },
        afterPump: () async {
          await tester.tap(vaultControl(VaultSemanticIds.actionClose));
          await tester.pumpAndSettle();
          expect(find.text('Cancel remaining requests?'), findsOneWidget);
          expect(
            vaultControl(VaultSemanticIds.requestKeepSigning),
            findsOneWidget,
          );
        },
        afterUnmount: () async {
          await tester.runAsync(cleanupRemainingRequests);
        },
      );
      for (final failure in const {
        'request-error-expired': 'expired',
        'request-error-cancelled': 'cancelled',
        'request-error-camera-permission': 'camera_permission',
        'request-error-wrong-network': 'network_mismatch',
        'request-error-invalid-input': 'invalid_input',
        'request-error-account-mismatch': 'binding_mismatch',
        'request-error-signing-failed': 'signing_failed',
        'request-error-resource-limit': 'resource_limit',
        'request-error-sapling': 'unsupported_address',
        'request-error-verification': 'verification_failed',
      }.entries) {
        await capture(failure.key, viewport, (boundary) async {
          final service = RecordingSharedSpendService(autoClose: false)
            ..onStart = (_) async => throw NativeFailure(failure.value);
          service.installChannel();
          final controller = SharedRequestController(
            service,
            camera: RequestCamera(),
            waitForHiddenFrame: Future<void>.value,
          );
          await controller.start();
          addTearDown(() async {
            controller.dispose();
            await service.dispose();
          });
          return _frame(
            viewport,
            boundary,
            SharedRequestScreen(
              controller: controller,
              accountName: AccountDisplayName.defaultAccount0,
              presentationService: _PresentationEffects(),
              onExit: () async {},
              onOpenVaultSettings: () async {},
              onOpenApplicationSettings: () async {},
            ),
          );
        });
      }
      for (final state in const ['scan', 'progress', 'verifying']) {
        await capture('ordinary-$state', viewport, (boundary) async {
          final service = RecordingSharedSpendService(autoClose: false)
            ..installChannel();
          final controller = SharedRequestController(
            service,
            camera: RequestCamera(),
            waitForHiddenFrame: Future<void>.value,
          );
          await controller.start();
          if (state == 'progress') {
            service.emitProgress(
              controller.operationId!,
              uniqueFragments: 3,
              expectedFragments: 5,
            );
          } else if (state == 'verifying') {
            service.emitScanReady(controller.operationId!);
          }
          addTearDown(() async {
            controller.dispose();
            await service.dispose();
          });
          return _frame(
            viewport,
            boundary,
            SharedRequestScreen(
              controller: controller,
              accountName: AccountDisplayName.defaultAccount0,
              presentationService: _PresentationEffects(),
              cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
              onExit: () async {},
            ),
          );
        }, settle: false);
      }
      await capture(
        'linked-tex-review',
        viewport,
        (boundary) async => _reviewFrame(
          viewport,
          boundary,
          title: 'Review send',
          body: LinkedTexReviewBody(
            review: LinkedTexReview.fromNative(linkedTexReviewFields()),
          ),
        ),
      );
      if (_canvasFinalCapture) {
        await capture(
          'address-purpose-request-refusal',
          viewport,
          (boundary) async {
            final signer = VaultController(CustodyObservationNative());
            final request = RecordingSharedSpendService();
            final unified = RecordingUnifiedScanService(
              selectionKind: 'request',
            );
            final app = AppController(
              signer,
              passphraseService: PassphraseFake(),
              vaultService: MemoryVaultService(
                state: VaultState.locked,
                profile: RecoveryProfile.androidStrongBox.wireId,
              ),
              sharedSpendService: request,
              requestCameraService: RequestCamera(),
              unifiedScanService: unified,
              unifiedCameraService: RequestCamera(),
              waitForHiddenFrame: () async {},
            );
            await app.refreshInventory();
            await app.openUnifiedScan(purpose: UnifiedScanPurpose.address);
            unified.emitCandidate();
            await tester.runAsync(() async {
              for (var tick = 0; tick < 20; tick++) {
                await Future<void>.delayed(Duration.zero);
              }
            });
            expect(app.stage, AppStage.shell);
            expect(app.requests.hasOwner, isFalse);
            expect(request.starts, isEmpty);
            expect(request.approvals, isEmpty);
            expect(
              app.unified.terminalFailure?.supportCode,
              'scan_purpose_request_not_allowed',
            );
            addTearDown(() async {
              app.dispose();
              signer.dispose();
              await request.dispose();
              await unified.dispose();
            });
            return _frame(
              viewport,
              boundary,
              ProductShell(
                controller: app,
                cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
              ),
            );
          },
          afterPump: () async {
            expect(
              find.text('This is a signing request. Use Scan request on Home.'),
              findsOneWidget,
            );
          },
        );
      }
    }

    if (_canvasFinalCapture) {
      await capture(
        'targeted-2085-home-art-stamp-compact',
        _denseViewports.first,
        (boundary) =>
            homeArtFrame(_denseViewports.first, boundary, HomeArt.stamp),
        settle: false,
      );
    }

    if (_captureFilter.isNotEmpty) {
      expect(rendered.keys.toSet(), _captureFilter);
      for (final id in _captureFilter) {
        final expectedViewports = id == 'targeted-2085-home-art-stamp-compact'
            ? {_denseViewports.first.name}
            : {for (final viewport in _catalogViewports) viewport.name};
        expect(
          rendered[id]!.keys.where((key) => key != 'details_sheets').toSet(),
          expectedViewports,
          reason: id,
        );
      }
      return;
    }

    Map<String, Object?> shown(
      String flow,
      int step,
      String id,
      String state,
      String title,
      String note, {
      String? renderId,
    }) {
      final files = rendered[renderId ?? id]!;
      final entry = _entry(
        flow: flow,
        step: step,
        id: id,
        state: state,
        title: title,
        note: note,
        light: files['390x844-light'],
        dark: files['390x844-dark'],
        denseLight: files['320x740-200-light'],
        denseDark: files['320x740-200-dark'],
      );
      if (files['details_sheets'] case final details?) {
        entry['details_sheets'] = details;
      }
      return entry;
    }

    Map<String, Object?> absent(
      String flow,
      int step,
      String id,
      String state,
      String title,
      String note,
      String reason,
    ) => _entry(
      flow: flow,
      step: step,
      id: id,
      state: state,
      title: title,
      note: note,
      missing: reason,
    );

    const nativeAuth =
        'Native OS credential UI is outside the Flutter host renderer; no native UI was invented.';
    const nativeRecoverySurface =
        'This blank or input state is rendered by the native recovery route outside the Flutter host RepaintBoundary.';
    const nativeWords =
        'Native recovery-word UI is outside this Flutter renderer. Capture with public synthetic words is delegated to the native catalog owner; no real secrets are used.';
    const controllerState =
        'The existing public host fake does not expose this transient controller state as a stable capture seam.';

    final entries = <Map<String, Object?>>[
      shown(
        'First run',
        1,
        'first-run-welcome',
        'ready',
        'Vizor Vault',
        'Cold empty launch; create or restore a wallet.',
      ),
      shown(
        'First run',
        2,
        'storage-opening',
        'loading',
        'Opening your wallet…',
        'Cold launch reads protected inventory; wait for the result.',
      ),
      shown(
        'First run',
        3,
        'storage-preparation',
        'preparation',
        'Prepare this phone',
        'Setup begins; review the offline-device checklist.',
      ),
      shown(
        'First run',
        4,
        'preparation-ready',
        'ready',
        'Device protection',
        'Protection probe completed; create or restore.',
      ),
      shown(
        'First run',
        5,
        'protection-pending',
        'pending',
        'Device protection',
        'Protection capability is being checked; wait for the result.',
      ),
      shown(
        'First run',
        6,
        'protection-unsupported',
        'unsupported',
        'Device protection',
        'Protection is unavailable; check again or use a supported device.',
      ),
      shown(
        'First run',
        7,
        'first-run-welcome',
        'choice',
        'Vizor Vault',
        'The Welcome surface is the product choice screen for create or restore.',
      ),
      absent(
        'First run',
        6,
        'create-words-warning',
        'warning',
        'Recovery words',
        'Create starts; acknowledge the native secret handoff.',
        nativeRecoverySurface,
      ),
      absent(
        'First run',
        7,
        'create-words',
        'secret',
        'Recovery words',
        'Native modal shows the public fixture only in platform lanes.',
        nativeWords,
      ),
      absent(
        'First run',
        8,
        'create-confirm',
        'confirmation',
        'Confirm recovery words',
        'Native confirmation follows word display.',
        nativeRecoverySurface,
      ),
      absent(
        'First run',
        9,
        'restore-entry',
        'entry',
        'Restore wallet',
        'Restore starts; enter words in native UI.',
        nativeRecoverySurface,
      ),
      absent(
        'First run',
        10,
        'restore-invalid',
        'error',
        'Restore wallet',
        'Invalid public fixture input; correct the words.',
        nativeRecoverySurface,
      ),
      absent(
        'First run',
        11,
        'passphrase-setup',
        'optional',
        'Passphrase wallet',
        'Passphrase entry uses the existing native protected route; Flutter Home open/closed states are captured separately.',
        nativeRecoverySurface,
      ),
      shown(
        'First run',
        12,
        'home-ready',
        'ready',
        'Ready to sign',
        'Setup completed; scan or connect.',
      ),

      shown(
        'Cold launch and lock',
        1,
        'home-ready',
        'locked surface',
        'Ready to sign',
        'Locked inventory loaded; continue with a protected action.',
      ),
      absent(
        'Cold launch and lock',
        2,
        'os-auth-pending',
        'pending',
        'Unlock vault',
        'Protected action requested; complete OS authentication.',
        nativeAuth,
      ),
      absent(
        'Cold launch and lock',
        3,
        'os-auth-denied',
        'denied',
        'Unlock vault',
        'OS authentication denied; retry or cancel.',
        nativeAuth,
      ),
      absent(
        'Cold launch and lock',
        4,
        'os-auth-error',
        'error',
        'Unlock vault',
        'OS authentication failed; review recovery help.',
        nativeAuth,
      ),
      absent(
        'Cold launch and lock',
        5,
        'privacy-cover',
        'background hidden',
        'Vizor Vault',
        'App backgrounds; return and authenticate.',
        'The privacy cover is composited by the native app window after Flutter receives an inactive lifecycle event, outside this RepaintBoundary capture.',
      ),

      shown(
        'Home',
        1,
        'home-ready',
        'ready',
        'Ready to sign',
        'Unlocked viewing context is ready; scan a request.',
      ),
      shown(
        'Home',
        2,
        'home-ready',
        'Testnet caution',
        'Ready to sign',
        'Synthetic native-selected Testnet state shows its caution in the scope line.',
        renderId: 'home-testnet-caution',
      ),
      shown(
        'Home',
        3,
        'home-busy',
        'busy',
        'Ready to sign',
        'An operation is active; wait or cancel.',
      ),
      shown(
        'Home',
        4,
        'recovery-guide',
        'problem',
        'Recover on another signer',
        'A vault problem opens recovery guidance.',
      ),

      shown(
        'Home',
        5,
        'home-passphrase-open',
        'passphrase viewing context selected',
        'Vizor Vault',
        'Production Home after the synthetic native passphrase service selects the passphrase wallet. Native entry and authentication are not executed.',
      ),
      shown(
        'Home',
        6,
        'home-passphrase-closed',
        'base viewing context restored',
        'Vizor Vault',
        'Production Home after closing the passphrase wallet through AppController. The public test fake restores the base context.',
      ),

      shown(
        'Settings',
        1,
        'settings',
        'main',
        'Settings',
        'Open Settings; manage privacy and wallet actions.',
      ),
      absent(
        'Settings',
        2,
        'network-auth-pending',
        'Testnet authentication pending',
        'Switch network',
        'First Testnet entry; authenticate.',
        nativeAuth,
      ),
      shown(
        'Settings',
        3,
        'network-success',
        'Testnet active',
        'Settings',
        'Testnet switch completed; production returns directly to this Settings surface.',
      ),
      shown(
        'Settings',
        4,
        'network-cancelled',
        'Mainnet retained',
        'Settings',
        'Testnet authentication cancelled; production returns to this unchanged Mainnet Settings surface.',
      ),
      shown(
        'Settings',
        5,
        'auto-close-enable',
        'enabled',
        'Close QR screens automatically',
        'Enable immediately; future QR presentations use the setting.',
      ),
      shown(
        'Settings',
        5,
        'auto-close-off',
        'disabled',
        'Settings',
        'Automatic closing is off; turn it on without authentication.',
      ),
      absent(
        'Settings',
        6,
        'auto-close-disable-passcode',
        'auth pending',
        'Close QR screens automatically',
        'Disable requests OS credentials.',
        nativeAuth,
      ),
      shown(
        'Settings',
        7,
        'auto-close-refused',
        'refused',
        'Close QR screens automatically',
        'OS refused the change; leave enabled or retry.',
      ),
      shown(
        'Settings',
        8,
        'recovery-warning',
        'warning',
        'View recovery words',
        'Open recovery words; acknowledge the risk.',
      ),
      shown(
        'Settings',
        8,
        'recovery-mid-slide',
        'mid-slide',
        'Recovery words',
        'The consent slider is held mid-track before native authentication.',
      ),
      absent(
        'Settings',
        9,
        'recovery-auth',
        'auth pending',
        'View recovery words',
        'Slide to view; authenticate in native UI.',
        nativeAuth,
      ),
      absent(
        'Settings',
        10,
        'recovery-words',
        'secret',
        'Recovery words',
        'Native modal shows words and can be hidden.',
        nativeWords,
      ),
      shown(
        'Settings',
        11,
        'recovery-expired',
        'expired',
        'Viewing stopped',
        'The one-use display expired; request again.',
      ),
      shown(
        'Settings',
        12,
        'remove-intro',
        'intro',
        'Remove wallet',
        'Open removal; review consequences.',
      ),
      shown(
        'Settings',
        13,
        'remove-final',
        'confirmation',
        'Remove wallet',
        'Slide to remove is shown mid-gesture; completing it starts native confirmation.',
      ),
      absent(
        'Settings',
        14,
        'remove-passcode',
        'auth pending',
        'Remove wallet',
        'OS authentication protects deletion.',
        nativeAuth,
      ),
      shown(
        'Settings',
        14,
        'remove-pending',
        'pending',
        'Removing wallet…',
        'Progress and one keep-open instruction remain while Flutter waits for the native confirmation result.',
      ),
      shown(
        'Settings',
        15,
        'remove-cancelled',
        'cancelled',
        'Remove wallet',
        'Cancel keeps the wallet.',
      ),
      shown(
        'Settings',
        16,
        'remove-complete',
        'removed',
        'Vizor Vault',
        'Removal completed; return to first run.',
      ),
      shown(
        'Settings',
        17,
        'details-sheet',
        'details',
        'Protection details',
        'Open support details; dismiss the sheet.',
      ),

      shown(
        'Account connect',
        1,
        'account-connect-consent',
        'consent',
        'Connect a wallet app',
        'Open connect; review disclosure and slide.',
      ),
      shown(
        'Account connect',
        2,
        'account-connect-slide',
        'approval',
        'Connect a wallet app',
        'Slide to reveal the viewing QR; the control is held mid-track.',
      ),
      shown(
        'Account connect',
        3,
        'account-connect-qr',
        'animated first frame',
        'Connect a wallet app',
        'Scan in Vizor; hide when done.',
      ),
      shown(
        'Account connect',
        3,
        'account-connect-preparing',
        'preparing',
        'Connect a wallet app',
        'QR presentation is preparing; wait for the first frame.',
      ),
      shown(
        'Account connect',
        4,
        'account-connect-done',
        'done',
        'Ready to sign',
        'Done closes the account QR directly to this Home surface.',
      ),
      absent(
        'Account connect',
        5,
        'account-connect-background',
        'background hidden',
        'Account QR',
        'Background hides QR; return to restart.',
        'This state requires a native app lifecycle transition while the platform QR presentation is active; it is outside the Flutter RepaintBoundary.',
      ),

      absent(
        'Address check',
        1,
        'address-check-ready',
        'ready',
        'Check a receiving address',
        'The current Home flow has no standalone address-ready route.',
        'Removed from the current product route; Home uses the single Scan request action.',
      ),
      absent(
        'Address check',
        2,
        'address-check-scan',
        'scan progress',
        'Check receive address',
        'The neutral unified scanner owns receive-address intake.',
        'Removed from the current product route; standalone address scanning is retained only as a lower-level compatibility surface.',
      ),
      shown(
        'Address check',
        3,
        'address-verifying',
        'verifying',
        'Check receive address',
        'Decoded input is checked by native custody; the body shows “Checking this address…”.',
      ),
      shown(
        'Address check',
        4,
        'address-check-match',
        'match',
        'Receive address verified',
        'Verified owned address; return Home.',
      ),
      shown(
        'Address check',
        5,
        'address-check-change',
        'internal change',
        'This is a change address',
        'Recognize the internal address and return Home.',
      ),
      shown(
        'Address check',
        6,
        'address-check-mismatch',
        'mismatch',
        'Not from Account 0',
        'Reject the address and retry.',
      ),
      shown(
        'Address check',
        7,
        'address-wrong-network',
        'wrong network',
        'Check receive address',
        'Invalid or other-network input stays on the scan screen with inline Orchard-address guidance.',
      ),

      shown(
        'Ordinary send',
        1,
        'ordinary-send-review',
        'review',
        'Review payment',
        'Validated public review fixture; inspect amount, recipient, fee and network.',
      ),
      shown(
        'Ordinary send',
        2,
        'ordinary-scan',
        'scan',
        'Scan request',
        'Camera is ready; scan the request from the wallet app.',
      ),
      shown(
        'Ordinary send',
        3,
        'ordinary-progress',
        'frame progress',
        'Scan request',
        'Animated QR fragments are arriving; continue scanning.',
      ),
      shown(
        'Ordinary send',
        4,
        'ordinary-verifying',
        'parsing and verifying',
        'Scan request',
        'The complete request is being verified before review.',
      ),
      for (final pair in const [
        ('slide', 'Review payment'),
        ('signing', 'Signing'),
        ('response', 'Response QR'),
        ('done', 'Done'),
        ('wrong-network', 'Wrong network'),
        ('sapling-unsupported', 'Unsupported request'),
        ('over-limit', 'Request too large'),
        ('closed', 'Request closed'),
      ].indexed)
        absent(
          'Ordinary send',
          pair.$1 + 5,
          'ordinary-${pair.$2.$1}',
          pair.$2.$1,
          pair.$2.$2,
          'Request pipeline state; follow the visible action.',
          controllerState,
        ),

      shown(
        'Batch and multiple recipients',
        1,
        'batch-review',
        'review list',
        'Review transactions',
        'Public multi-recipient fixture; inspect every recipient.',
      ),
      shown(
        'Batch and multiple recipients',
        2,
        'batch-review',
        'round chips',
        'Review transactions',
        'The same review shows 1 of N chips; approve the ordered round.',
      ),
      absent(
        'Batch and multiple recipients',
        3,
        'batch-response',
        'response',
        'Response QR',
        'Scan the ordered response.',
        controllerState,
      ),

      shown(
        'Linked TEX',
        1,
        'linked-tex-review',
        'phase reviews',
        'Review send',
        'Public linked-TEX facts show both transaction phases.',
      ),
      absent(
        'Linked TEX',
        2,
        'linked-tex-response',
        'response',
        'Response QR',
        'Scan the linked response.',
        controllerState,
      ),
      absent(
        'Linked TEX',
        3,
        'linked-tex-recovery',
        'recovery review',
        'Review recovery',
        'Resume a retained linked operation.',
        controllerState,
      ),

      shown(
        'Max send review',
        1,
        'max-send-review',
        'review',
        'Review send',
        'No-change public fixture; inspect maximum send and fee.',
      ),

      shown(
        'Migration, Immediate and Private',
        1,
        'migration-review',
        'review',
        'Review migration',
        'Public migration fixture; inspect amount, fee and completion.',
      ),
      absent(
        'Migration, Immediate and Private',
        2,
        'migration-rounds',
        'each round',
        'Review signing round',
        'Approve each ordered migration round.',
        controllerState,
      ),
      absent(
        'Migration, Immediate and Private',
        3,
        'migration-response',
        'response',
        'Response QR',
        'Scan the final response.',
        controllerState,
      ),
      absent(
        'Migration, Immediate and Private',
        4,
        'migration-timing',
        'completion timing',
        'Completion timing',
        'No next action exists in Vault for scheduler timing.',
        'Migration timing is intentionally absent: Vault signs ordered operations and does not schedule, prove or broadcast.',
      ),

      shown(
        'Review details',
        1,
        'review-long-amount-details',
        'full-precision amount',
        'Transaction details',
        'Actual production details sheet with the existing public migration-full-precision presentation fixture; no native admission or signing is claimed.',
      ),

      shown(
        'Voting',
        1,
        'voting-review',
        'round review',
        'Delegate voting power',
        'Inspect the verified delegation recipient and voting authority; proposals and choices remain in Vizor.',
      ),
      absent(
        'Voting',
        2,
        'voting-signing',
        'signing',
        'Signing',
        'Native signer processes the approved round.',
        controllerState,
      ),
      absent(
        'Voting',
        3,
        'voting-response',
        'response',
        'Response QR',
        'Scan the response in Vizor.',
        controllerState,
      ),
      absent(
        'Voting',
        4,
        'voting-multi-bundle',
        'multi-bundle rounds',
        'Review signing round',
        'Approve each verified bundle.',
        controllerState,
      ),

      shown(
        'Errors and recovery',
        1,
        'recovery-guide',
        'guide',
        'Recover on another signer',
        'Open after a custody problem; follow recovery steps.',
      ),
      shown(
        'Errors and recovery',
        1,
        'recovery-exposure',
        'phrase exposure guide',
        'Protect a fresh wallet',
        'Move funds to a freshly restored wallet and retire exposed words.',
      ),
      shown(
        'Errors and recovery',
        1,
        'recovery-unlock-android',
        'Android unlock help',
        'Trouble unlocking',
        'Try the Android screen lock again or review recovery.',
      ),
      shown(
        'Errors and recovery',
        1,
        'recovery-unlock-ios',
        'iOS unlock help',
        'Trouble unlocking',
        'Try the iOS device passcode again or review recovery.',
      ),
      absent(
        'Errors and recovery',
        2,
        'unconfirmed-response',
        'removed post-response Home card',
        'Not a current standalone screen',
        'The response remains visible until Done. Done performs completed terminal cleanup and returns Home without an unconfirmed-response card.',
        'Replaced by Ordinary send/ordinary-response while the exchange is active and Ordinary send/ordinary-done after Done.',
      ),
      absent(
        'Errors and recovery',
        2,
        'unconfirmed-voting-response',
        'removed post-response Home card',
        'Not a current standalone screen',
        'Voting response acknowledgement stays inside the active signing round. Done returns Home without an unconfirmed-response card.',
        'Replaced by Voting/voting-response, Voting/voting-next-round-scan for continuation, and Voting/voting-done after the final Done.',
      ),
      shown(
        'Errors and recovery',
        3,
        'request-error-expired',
        'typed request failure',
        'Review expired',
        'The title states the cause; Scan new request or Close request provides the next action.',
      ),
      shown(
        'Errors and recovery',
        4,
        'request-error-cancelled',
        'typed request failure',
        'Request closed',
        'This request was stopped. Start a new scan when ready. Next: Try again or Close request.',
      ),
      shown(
        'Errors and recovery',
        5,
        'request-error-camera-permission',
        'typed request failure',
        'Camera access needed',
        'Open Settings launches this app’s system settings only after exact request cleanup; Close request remains available.',
      ),
      shown(
        'Errors and recovery',
        6,
        'request-error-wrong-network',
        'typed request failure',
        'Wrong network',
        'Open Vault Settings closes the request exactly before navigating to the in-app network setting.',
      ),
      shown(
        'Errors and recovery',
        7,
        'request-error-resource-limit',
        'typed request failure',
        'Request exceeds supported limits',
        'The request exceeds supported limits. Prepare a new request, then close this request.',
      ),
      shown(
        'Errors and recovery',
        8,
        'request-error-sapling',
        'typed request failure',
        "This payment can't be signed here",
        'Sapling is unsupported. Use other funds or another address, then close this request.',
      ),
      shown(
        'Errors and recovery',
        9,
        'request-error-verification',
        'typed request failure',
        "Couldn't verify this request",
        'The request could not be verified. Next: Try again or Close request.',
      ),
      shown(
        'Errors and recovery',
        10,
        'vault-problem-authentication-required',
        'typed failure',
        'Vault locked',
        'Authenticate to inspect protected storage.',
      ),
      shown(
        'Errors and recovery',
        11,
        'vault-problem-network-mismatch',
        'typed failure',
        'Signing network mismatch',
        'Return to the matching network and retry.',
      ),
      shown(
        'Errors and recovery',
        5,
        'vault-problem-unavailable',
        'typed failure',
        'Storage could not be checked',
        'Retry inspection or open recovery guidance.',
      ),
      shown(
        'Errors and recovery',
        6,
        'vault-problem-missing',
        'typed failure',
        'Protected storage is missing',
        'Restore from recovery words.',
      ),
      shown(
        'Errors and recovery',
        7,
        'vault-problem-corrupt',
        'typed failure',
        "Your wallet data didn't pass its check",
        'Review recovery steps before proceeding.',
      ),
      shown(
        'Errors and recovery',
        8,
        'vault-problem-inconsistent',
        'typed failure',
        'Vault records do not match',
        'Review recovery steps before proceeding.',
      ),
      shown(
        'Errors and recovery',
        9,
        'vault-problem-profile-changed',
        'typed failure',
        'Protection profile changed',
        'Recheck the changed protection profile.',
      ),
      shown(
        'Errors and recovery',
        10,
        'vault-problem-setup-unverified',
        'typed failure',
        'Vault setup is unverified',
        'Review recovery steps after incomplete setup.',
      ),
      shown(
        'Errors and recovery',
        11,
        'vault-problem-cleanup-uncertain',
        'typed failure',
        'Private cleanup is unconfirmed',
        'Keep the app closed or retry cleanup guidance.',
      ),
    ];

    entries.addAll([
      shown(
        'Errors and recovery',
        12,
        'request-error-invalid-input',
        'unreadable request',
        ScreenCopy.requestMalformed,
        ScreenCopy.retryUnreadableRequest,
      ),
      shown(
        'Errors and recovery',
        13,
        'request-error-account-mismatch',
        'account binding refusal',
        ScreenCopy.requestAccountMismatch,
        ScreenCopy.checkRequestAccount,
      ),
      shown(
        'Errors and recovery',
        14,
        'request-error-signing-failed',
        'signing refusal',
        ScreenCopy.requestSigningFailed,
        ScreenCopy.prepareNewRequest,
      ),
    ]);

    if (_canvasFinalCapture) {
      for (final art in HomeArt.values) {
        entries.add(
          shown(
            'Home artwork',
            entries.length + 1,
            'home-art-${art.name}',
            'Home with ${art.name} artwork and matching Scan request art',
            'Home',
            'Production HomeScreen with the acknowledged ${art.name} presentation preference.',
          ),
        );
        entries.add(
          shown(
            'Home artwork',
            entries.length + 1,
            'home-art-picker-${art.name}',
            'Home image picker centred on ${art.name}',
            ScreenCopy.homeImage,
            'Production Home image picker reached through Settings; ${art.index + 1} of ${HomeArt.values.length}.',
          ),
        );
      }
      for (final id in const [
        'home-guidance-introduction-created',
        'home-guidance-introduction-restored',
        'home-guidance-connection-warning',
        'home-guidance-unavailable',
        'home-guidance-failure',
      ]) {
        entries.add(
          shown(
            'Home',
            entries.length + 1,
            id,
            id.substring('home-guidance-'.length),
            'Home',
            id == 'home-guidance-failure'
                ? 'Production unified-scan failure guidance. This failure card alone has the dedicated close X; other Home guidance cards do not.'
                : 'Production Home guidance priority state rendered from its public controller fixture; no failure-only close control.',
          ),
        );
      }
      entries.add(
        shown(
          'Address check',
          entries.length + 1,
          'address-purpose-request-refusal',
          'signing request refused by address-purpose scan',
          'Check receive address',
          'Unified address-purpose scanner cancels the request candidate before publishing a signing route, then follows the existing return to Home and shows its bounded failure notice there.',
        ),
      );
    }

    final counts = <String, Map<String, int>>{};
    for (final entry in entries) {
      final flow = entry['flow']! as String;
      final count = counts.putIfAbsent(
        flow,
        () => {'rendered': 0, 'missing': 0},
      );
      count[entry.containsKey('missing') ? 'missing' : 'rendered'] =
          count[entry.containsKey('missing') ? 'missing' : 'rendered']! + 1;
    }
    final output = Directory(
      const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY'),
    );
    final manifest = const JsonEncoder.withIndent('  ').convert({
      'schema': 'vizor-vault.screen-catalog.v1',
      'generated': '2026-10-29',
      'source_revision': const String.fromEnvironment(
        'VAULT_CAPTURE_SOURCE_REVISION',
        defaultValue: 'working-tree',
      ),
      'product_source_revision': _productSourceRevision,
      'harness_source_revision': _harnessSourceRevision,
      'synthetic_only': true,
      'viewports': [
        for (final viewport in _catalogViewports)
          {
            'name': viewport.name,
            'width': viewport.size.width,
            'height': viewport.size.height,
            'text_scale': viewport.textScale,
            'brightness': viewport.brightness.name,
            'safe_area_top': 47,
            'safe_area_bottom': 34,
          },
      ],
      'counts': counts,
      if (_canvasFinalCapture)
        'targeted_2085': {
          'source_manifest': 'reports/claude-vault-vizor-design-2026-10-29/home-art-final/manifest.json',
          'changed_scan_ids': ['letter', 'ronin', 'warden', 'seer', 'stamp'],
          'stamp_home': rendered['home-art-stamp'],
          'stamp_picker': rendered['home-art-picker-stamp'],
          'compact_home': rendered['targeted-2085-home-art-stamp-compact'],
        },
      'entries': entries,
    });
    output.createSync(recursive: true);
    File('${output.path}/manifest.json').writeAsStringSync('$manifest\n');
    expect(
      entries.map((entry) => entry['flow']).toSet(),
      hasLength(_canvasFinalCapture ? 14 : 13),
    );
    expect(
      entries.every(
        (entry) =>
            entry.containsKey('missing') ||
            (entry.containsKey('light') && entry.containsKey('dark')),
      ),
      isTrue,
    );
  });
}
