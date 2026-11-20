import 'package:vault/data/wallet_selection_session.dart';
import 'package:vault/ui/task_components.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/request_phase.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart'
    show
        CaptureViewport,
        configureCaptureViewport,
        loadCaptureFonts,
        precacheVisibleImages;
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

const _captureEnabled = bool.fromEnvironment('POLISH4_REREVIEW_CAPTURE');
const _sourceRevision = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
final _output = Directory(
  const String.fromEnvironment(
    'VAULT_CAPTURE_DIRECTORY',
    defaultValue: '../artifacts/polish4-rereview-captures-20261026',
  ),
);

const _viewports = <CaptureViewport>[
  (
    name: '375x812-light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375x812-dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320x568-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320x568-200-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final _records = <String, Map<String, Object?>>{};

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

final class _Presentation implements QrPresentationService {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}

  @override
  Future<void> end(String id) async {}
}

final class _NormalAccountNameStore implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async => null;

  @override
  Future<void> save(AccountDisplayName name) async {}

  @override
  Future<void> clear() async {}
}

Future<void> _flush(WidgetTester tester) async {
  for (var index = 0; index < 8; index++) {
    await tester.pump(const Duration(milliseconds: 5));
  }
}

Widget _frame(CaptureViewport viewport, GlobalKey boundary, Widget child) =>
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(viewport.brightness),
        home: child,
      ),
    );

ScrollableState? _captureScroll({required bool detailsSheet}) {
  final candidates =
      (detailsSheet
              ? find.descendant(
                  of: find.byType(BottomSheet).last,
                  matching: find.byType(Scrollable),
                )
              : find.byType(Scrollable))
          .evaluate()
          .map((element) => (element as StatefulElement).state)
          .whereType<ScrollableState>()
          .where(
            (state) =>
                state.position.hasContentDimensions &&
                state.position.axis == Axis.vertical &&
                state.position.viewportDimension > 0 &&
                state.position.viewportDimension.isFinite &&
                state.position.maxScrollExtent.isFinite,
          )
          .toList();
  candidates.sort(
    (left, right) =>
        right.position.maxScrollExtent.compareTo(left.position.maxScrollExtent),
  );
  return candidates.firstOrNull;
}

Future<void> _captureFullRange(
  WidgetTester tester, {
  required GlobalKey boundary,
  required CaptureViewport viewport,
  required String flow,
  required String screenId,
  required String variant,
  required List<String> primaryControls,
  bool detailsSheet = false,
  Map<String, Object?> evidence = const {},
}) async {
  expect(tester.takeException(), isNull, reason: '$screenId/$variant');
  final media = MediaQuery.of(tester.element(find.byType(Scaffold).first));
  expect(media.size, viewport.size);
  expect(media.devicePixelRatio, 3);
  expect(media.padding.top, 47);
  expect(media.padding.bottom, anyOf(34, 48));
  expect(media.viewPadding.top, 47);
  expect(media.viewPadding.bottom, media.padding.bottom);

  final scroll = _captureScroll(detailsSheet: detailsSheet);
  final maximum = scroll?.position.maxScrollExtent ?? 0;
  final span = scroll?.position.viewportDimension ?? viewport.size.height;
  final offsets = <double>[0];
  for (var offset = span * .8; offset < maximum; offset += span * .8) {
    offsets.add(offset);
  }
  if (maximum > 0 && offsets.last != maximum) offsets.add(maximum);

  final files = <String>[];
  for (var index = 0; index < offsets.length; index++) {
    final offset = offsets[index].clamp(0.0, maximum);
    if (scroll != null) {
      scroll.position.jumpTo(offset);
      await tester.pump();
    }
    await precacheVisibleImages(tester);
    await _flush(tester);
    expect(tester.takeException(), isNull, reason: '$screenId/$variant');
    final suffix = offsets.length == 1 ? '' : '-s${index + 1}';
    final variantSuffix = variant == 'base' ? '' : '-$variant';
    final stem = '$screenId$variantSuffix-${viewport.name}$suffix';
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await render.toImage(pixelRatio: 3);
      expect(image.width, viewport.size.width * 3);
      expect(image.height, viewport.size.height * 3);
      final pixelWidth = image.width;
      final pixelHeight = image.height;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = data!.buffer.asUint8List();
      image.dispose();
      _output.createSync(recursive: true);
      File('${_output.path}/$stem.png').writeAsBytesSync(bytes);
      File('${_output.path}/$stem.json').writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert({
          'schema': 'vizor-vault.polish4-rereview-capture.v1',
          'sourceRevision': _sourceRevision,
          'syntheticOnly': true,
          'flow': flow,
          'screenId': screenId,
          'variant': variant,
          'file': '$stem.png',
          'logicalSize': {'width': viewport.size.width, 'height': viewport.size.height},
          'pixelSize': {'width': pixelWidth, 'height': pixelHeight},
          'devicePixelRatio': 3,
          'textScale': viewport.textScale,
          'theme': viewport.brightness.name,
          'safeArea': {'top': media.padding.top, 'bottom': media.padding.bottom},
          'scroll': {'offset': offset, 'maximum': maximum, 'segment': index + 1, 'segments': offsets.length, 'fullRangeCovered': true},
          'primaryControls': primaryControls,
          ...evidence,
        })}\n',
      );
    });
    files.add('$stem.png');
  }

  final key = '$flow/$screenId/$variant';
  final record = _records.putIfAbsent(
    key,
    () => {
      'flow': flow,
      'screen_id': screenId,
      'variant': variant,
      'synthetic_only': true,
      'render_path': evidence['renderPath'],
      'evidence': evidence,
    },
  );
  record[viewport.name] = files;
}

Map<String, dynamic> _maxSendMainnetReview() {
  final value = spendReviewFields('max-no-change');
  final base = jsonDecode(
    File('test/fixtures/spend_v2_review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final native = jsonDecode(
    File('../fixtures/native-vault-v2/mainnet/mainnet-review.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  final external = native['external'] as Map<String, dynamic>;
  value
    ..['network'] = 'mainnet'
    ..['account_commitment'] = native['account_commitment']
    ..['transaction_version'] = native['transaction_version']
    ..['consensus_branch_id'] = native['consensus_branch_id']
    ..['expiry_height'] = native['expiry_height']
    ..['review_hash'] = base['review_hash']
    ..['scope'] = {'kind': 'single'};
  final output = (value['outputs'] as List).single as Map<String, dynamic>;
  output
    ..['address'] = external['address']
    ..['receiver'] = external['receiver']
    ..['memo'] = external['memo']
    ..['memo_kind'] = external['memo_kind'];

  Object? encodeNative(Object? source) {
    if (source is List && source.every((item) => item is int)) {
      return source
          .cast<int>()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
    }
    if (source is List) return source.map(encodeNative).toList();
    if (source is Map) {
      return {
        for (final entry in source.entries)
          switch (entry.key) {
            'receiver' => 'receiver_hex',
            'memo' => 'memo_hex',
            final key => key as String,
          }: encodeNative(
            entry.value,
          ),
      };
    }
    return source;
  }

  return Map<String, dynamic>.from(encodeNative(value)! as Map);
}

int _memoTrailingZeroBytes() {
  final native = jsonDecode(
    File('../fixtures/native-vault-v2/mainnet/mainnet-review.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  final memo = ((native['external'] as Map)['memo'] as List).cast<int>();
  var zeros = 0;
  for (final byte in memo.reversed) {
    if (byte != 0) break;
    zeros++;
  }
  return zeros;
}

final class _RequestRig {
  _RequestRig({bool countdown = false})
    : service = RecordingSharedSpendService(
        review: _maxSendMainnetReview(),
        autoClose: countdown,
      ) {
    final publicFrame = jsonDecode(
      File('../fixtures/native-vault/response-display.json').readAsStringSync(),
    ) as Map;
    service.presentationFrame = Map<String, dynamic>.from(
      (publicFrame['frames'] as List).single as Map,
    );
    if (countdown) {
      service.transformReply = (method, value) => method == 'finishSharedSpend'
          ? {
              ...value as Map,
              'lifetime': {'kind': 'timed', 'remainingMs': 59000},
            }
          : value;
    }
    signer = VaultController(CustodyObservationNative());
    app = AppController(
      signer,
      initialStage: AppStage.shell,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      sharedSpendService: service,
      requestCameraService: _AllowedCamera(),
      waitForHiddenFrame: () async {},
    );
  }

  final RecordingSharedSpendService service;
  late final VaultController signer;
  late final AppController app;
  final boundary = GlobalKey();
  bool _disposed = false;

  Future<void> mount(
    WidgetTester tester,
    CaptureViewport viewport, {
    bool injectPresentation = false,
  }) async {
    service.installChannel();
    await app.refreshInventory();
    await tester.pumpWidget(
      _frame(
        viewport,
        boundary,
        ProductShell(
          controller: app,
          cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await app.openRequestReview();
    await _flush(tester);
    expect(app.stage, AppStage.requestReview);
    expect(app.requests.phase, RequestPhase.scanning);
    expect(find.byType(SharedRequestScreen), findsOneWidget);
    if (injectPresentation) {
      await tester.pumpWidget(
        _frame(
          viewport,
          boundary,
          SharedRequestScreen(
            controller: app.requests,
            accountName: app.accountDisplayName,
            cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
            presentationService: _Presentation(),
            onExit: app.closeRequestReview,
            onResponseDone: app.completeRequestResponse,
          ),
        ),
      );
      await _flush(tester);
    }
  }

  Future<void> showReview(WidgetTester tester) async {
    final id = app.requests.operationId!;
    service.emitScanReady(id, remainingMs: 120000);
    await _flush(tester);
    await service.emitReview(id, remainingMs: 120000);
    await _flush(tester);
    expect(app.requests.phase, RequestPhase.reviewing);
    expect(find.text('Review payment'), findsOneWidget);
  }

  Future<void> dispose(WidgetTester tester) async {
    if (_disposed) return;
    _disposed = true;
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    signer.dispose();
    await _flush(tester);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.keplr.vizor.vault/native'),
          null,
        );
    await _flush(tester);
  }
}

typedef _Refusal = ({String id, String code, bool signing, bool revoked});

const _refusals = <_Refusal>[
  (id: 'ordinary-closed', code: 'inactive', signing: false, revoked: true),
  (id: 'ordinary-expired', code: 'expired', signing: false, revoked: false),
  (id: 'ordinary-cancelled', code: 'cancelled', signing: false, revoked: false),
  (id: 'ordinary-denied', code: 'denied', signing: false, revoked: false),
  (
    id: 'ordinary-camera-permission',
    code: 'camera_permission',
    signing: false,
    revoked: false,
  ),
  (
    id: 'ordinary-wrong-network',
    code: 'network_mismatch',
    signing: false,
    revoked: false,
  ),
  (
    id: 'ordinary-over-limit',
    code: 'resource_limit',
    signing: false,
    revoked: false,
  ),
  (
    id: 'ordinary-sapling-unsupported',
    code: 'unsupported_address',
    signing: false,
    revoked: false,
  ),
  (
    id: 'ordinary-custody-access',
    code: 'custody_missing',
    signing: false,
    revoked: false,
  ),
  (
    id: 'ordinary-verification-failed',
    code: 'native',
    signing: false,
    revoked: false,
  ),
  (
    id: 'ordinary-signing-stopped',
    code: 'denied',
    signing: true,
    revoked: false,
  ),
  (
    id: 'ordinary-response-unavailable',
    code: 'invalid_response',
    signing: true,
    revoked: false,
  ),
];

Future<void> _showRefusal(
  WidgetTester tester,
  _RequestRig rig,
  _Refusal refusal,
) async {
  final id = rig.app.requests.operationId!;
  if (refusal.signing) {
    await rig.showReview(tester);
    rig.service.onFinish = (_, _) async => throw NativeFailure(refusal.code);
    final approval = rig.app.requests.approve();
    await _flush(tester);
    await approval;
  } else if (refusal.revoked) {
    rig.service.emitRevoked(id);
  } else {
    rig.service.emitError(id, refusal.code);
  }
  await _flush(tester);
  expect(
    rig.app.requests.phase,
    refusal.code == 'custody_missing'
        ? RequestPhase.blocked
        : RequestPhase.idle,
  );
}

void _writeManifest() {
  _output.createSync(recursive: true);
  File('${_output.path}/manifest.json').writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert({
      'schema': 'vizor-vault.polish4-rereview-catalog.v1',
      'source_revision': _sourceRevision,
      'synthetic_only': true,
      'device_pixel_ratio': 3,
      'safe_area': {'top': 47, 'bottom': 34},
      'viewports': [
        for (final viewport in _viewports) {'name': viewport.name, 'width': viewport.size.width, 'height': viewport.size.height, 'text_scale': viewport.textScale, 'theme': viewport.brightness.name},
      ],
      'entries': _records.values.toList(),
    })}\n',
  );
}

void main() {
  WalletSelectionSession.observe('0100000000000000');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (!_captureEnabled) {
    testWidgets(
      'captures the round 4 re-review supplement '
      '(enable POLISH4_REREVIEW_CAPTURE)',
      (_) async {},
      skip: true,
    );
    return;
  }

  setUpAll(() async {
    _output.createSync(recursive: true);
    await loadCaptureFonts();
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method != 'networkState' || call.arguments != null) {
        throw MissingPluginException();
      }
      return {'version': 1, 'network': 1, 'epoch': 26};
    });
    await verifyNativeSignerNetwork();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    expect(kSignerNetwork, 'mainnet');
    _records.clear();
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  tearDownAll(_writeManifest);

  for (final viewport in _viewports) {
    testWidgets('normal Settings ${viewport.name}', (tester) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final calls = <String>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        return switch (call.method) {
          'networkState' when call.arguments == null => {
            'version': 1,
            'network': 1,
            'epoch': 26,
          },
          'qrAutoCloseRead' => {
            'version': 1,
            'enabled': false,
            'revision': 7,
            'retryRequired': false,
          },
          'appVersion' when call.arguments == null => {
            'version': 1,
            'name': '0.1.0',
            'build': '2026102601',
            'supportedNetworkUpgrade': 'public upgrade',
          },
          _ => throw MissingPluginException(),
        };
      });
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        initialStage: AppStage.shell,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'ios-keychain-device-passcode',
        ),
        accountDisplayNameStore: _NormalAccountNameStore(),
        passphraseService: PassphraseFake(),
      );
      final boundary = GlobalKey();
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        _frame(viewport, boundary, ProductShell(controller: app)),
      );
      await tester.pumpAndSettle();
      await _flush(tester);
      expect(kSignerNetwork, 'mainnet');
      expect(calls, containsAll(<String>['qrAutoCloseRead', 'appVersion']));
      expect(
        find.text('The setting could not be checked. Try again.'),
        findsNothing,
      );
      expect(find.text('Unavailable'), findsNothing);
      expect(find.textContaining('Couldn’t load'), findsNothing);
      expect(find.textContaining('Tap to retry'), findsNothing);
      expect(find.textContaining('Loading'), findsNothing);
      expect(find.textContaining('could not'), findsNothing);
      expect(find.text('Account 0'), findsOneWidget);
      final networkSwitch = tester.widget<VaultListRow>(
        find.byKey(const ValueKey('network-row')),
      );
      expect(networkSwitch.value, 'Mainnet');
      expect(networkSwitch.onTap, isNotNull);
      final qrControl = find.byKey(const ValueKey('qr-auto-close-switch'));
      if (viewport.textScale == 1) {
        final qrSwitch = tester.widget<VaultToggleTile>(qrControl);
        expect(qrSwitch.value, isFalse);
        expect(qrSwitch.onChanged, isNotNull);
      } else {
        final qrSemantics = tester.widget<Semantics>(qrControl);
        expect(qrSemantics.properties.toggled, isFalse);
        expect(qrSemantics.properties.onTap, isNotNull);
      }
      if (find.text('0.1.0 (2026102601)').evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          find.text('0.1.0 (2026102601)'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await _flush(tester);
      }
      expect(find.text('0.1.0 (2026102601)'), findsOneWidget);
      expect(find.textContaining('Loading'), findsNothing);
      expect(app.qrAutoClose.available, isTrue);
      expect(app.qrAutoClose.enabled, isFalse);
      await _captureFullRange(
        tester,
        boundary: boundary,
        viewport: viewport,
        flow: 'Settings',
        screenId: 'settings',
        variant: 'base',
        primaryControls: const [
          'Close QR screens automatically',
          'View Seed Phrase',
          'Open a passphrase wallet',
          'Remove wallet from this phone',
        ],
        evidence: const {
          'renderPath': 'ProductShell > SettingsScreen',
          'network': 'mainnet',
          'qrAutoCloseRead': 'native channel success fixture',
          'appVersion': 'native channel success fixture',
          'failureFixtureRetainedSeparately': true,
        },
      );
    });

    testWidgets('max-send complete route and memo Details ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final rig = _RequestRig();
      addTearDown(() => rig.dispose(tester));
      await rig.mount(tester, viewport);
      await rig.showReview(tester);
      expect(find.byType(ProductShell), findsOneWidget);
      expect(find.byType(SharedRequestScreen), findsOneWidget);
      expect(find.byType(ReviewApprovalDock), findsOneWidget);
      expect(
        find.byKey(const ValueKey('slide-to-approve-control')),
        findsOneWidget,
      );
      expect(find.textContaining('Back to you 0.00000000 TAZ'), findsNothing);
      final memoTrailingZeroBytes = _memoTrailingZeroBytes();
      final rawMemoHex =
          (((_maxSendMainnetReview()['outputs'] as List).single
                  as Map)['memo_hex'])
              as String;
      final memoPrefix = rawMemoHex.substring(
        0,
        rawMemoHex.length - memoTrailingZeroBytes * 2,
      );
      expect(rawMemoHex, hasLength(1024));
      expect(memoTrailingZeroBytes, greaterThan(0));
      expect(memoPrefix, isNotEmpty);
      await _captureFullRange(
        tester,
        boundary: rig.boundary,
        viewport: viewport,
        flow: 'Max send review',
        screenId: 'max-send-review',
        variant: 'base',
        primaryControls: const ['Slide to send 0.0099 TAZ', 'Cancel request'],
        evidence: {
          'renderPath': 'ProductShell > SharedRequestScreen',
          'completeReviewDock': true,
          'network': 'mainnet',
          'memoTrailingZeroBytes': memoTrailingZeroBytes,
          'memoRawBytesChanged': false,
        },
      );

      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Raw memo bytes'), findsOneWidget);
      expect(find.text('+ $memoTrailingZeroBytes zero bytes'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is VaultChunkedValue && widget.value == memoPrefix,
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(
          'Raw memo bytes, $memoPrefix, plus $memoTrailingZeroBytes zero bytes',
        ),
        findsOneWidget,
      );
      expect(find.text('Show all 512 memo bytes'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('review-memo-bytes-full')),
        findsNothing,
      );
      await _captureFullRange(
        tester,
        boundary: rig.boundary,
        viewport: viewport,
        flow: 'Max send review',
        screenId: 'max-send-review',
        variant: 'details-collapsed',
        primaryControls: const ['Show all 512 memo bytes', 'Close'],
        detailsSheet: true,
        evidence: {
          'renderPath':
              'ProductShell > SharedRequestScreen > Transaction details',
          'memoPayload': 'nonzero prefix with trailing zero padding',
          'memoTrailingZeroBytes': memoTrailingZeroBytes,
          'memoRawBytesChanged': false,
        },
      );

      final showAll = vaultControl(VaultSemanticIds.reviewMemoExpand);
      await tester.ensureVisible(showAll);
      await tester.tap(showAll);
      await tester.pumpAndSettle();
      final fullMemo = tester.widget<VaultChunkedValue>(
        find.byKey(const ValueKey('review-memo-bytes-full')),
      );
      expect(fullMemo.value, rawMemoHex);
      await _captureFullRange(
        tester,
        boundary: rig.boundary,
        viewport: viewport,
        flow: 'Max send review',
        screenId: 'max-send-review',
        variant: 'details-expanded',
        primaryControls: const ['Show all 512 memo bytes', 'Close'],
        detailsSheet: true,
        evidence: {
          'renderPath':
              'ProductShell > SharedRequestScreen > Transaction details',
          'memoPayload': 'exact 512-byte raw hex expanded',
          'memoTrailingZeroBytes': memoTrailingZeroBytes,
          'memoRawBytesChanged': false,
        },
      );
      await rig.dispose(tester);
    });

    testWidgets('ordinary response countdown ${viewport.name}', (tester) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final rig = _RequestRig(countdown: true);
      addTearDown(() => rig.dispose(tester));
      await rig.mount(tester, viewport, injectPresentation: true);
      await rig.showReview(tester);
      await rig.app.requests.approve();
      await _flush(tester);
      expect(rig.app.requests.phase, RequestPhase.responded);
      expect(find.textContaining('Closes in'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint && widget.painter is QrMatrixPainter,
        ),
        findsOneWidget,
      );
      await _captureFullRange(
        tester,
        boundary: rig.boundary,
        viewport: viewport,
        flow: 'Ordinary send',
        screenId: 'ordinary-response-countdown',
        variant: 'base',
        primaryControls: const ['Done'],
        evidence: const {
          'renderPath': 'SharedRequestScreen timed response route',
          'nativeLifetime': 'timed 59000ms fixture',
          'clockPolicy': 'production SharedRequestController clock and timer',
          'newTimerAdded': false,
        },
      );
      await rig.dispose(tester);
    });

    for (final refusal in _refusals) {
      testWidgets('${refusal.id} ${viewport.name}', (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final rig = _RequestRig();
        addTearDown(() => rig.dispose(tester));
        await rig.mount(tester, viewport);
        await _showRefusal(tester, rig, refusal);
        expect(find.byType(ProductShell), findsOneWidget);
        final custodyBlocked = refusal.code == 'custody_missing';
        if (custodyBlocked) {
          expect(rig.app.stage, AppStage.storageBlocked);
          expect(find.byType(SharedRequestScreen), findsNothing);
          expect(find.text('Protected storage is missing'), findsOneWidget);
          expect(find.text('Review recovery steps'), findsOneWidget);
        } else {
          expect(find.byType(SharedRequestScreen), findsOneWidget);
        }
        if (refusal.id == 'ordinary-wrong-network') {
          expect(
            controllerMessageText(rig.app.requests.message!),
            controllerMessageText(SharedRequestController.wrongNetworkMessage),
          );
          expect(
            controllerMessageText(rig.app.requests.message!),
            'The signing network could not be verified.',
          );
          expect(find.text('Wrong network'), findsOneWidget);
          expect(find.textContaining('This request is for'), findsNothing);
        }
        if (refusal.id == 'ordinary-closed') {
          expect(find.text('Request closed'), findsOneWidget);
          expect(
            find.text('Request closed. Start a new scan when you are ready.'),
            findsNothing,
          );
        } else if (refusal.id == 'ordinary-cancelled') {
          expect(find.text('Request cancelled'), findsOneWidget);
          expect(
            find.text(
              'This request was stopped. Start a new scan when you are ready.',
            ),
            findsNothing,
          );
        } else if (refusal.id == 'ordinary-over-limit') {
          expect(find.text('Request exceeds supported limits'), findsOneWidget);
          expect(
            find.text('Return to your wallet app to prepare a new request.'),
            findsOneWidget,
          );
          expect(
            find.text(
              controllerMessageText(
                SharedRequestController.resourceLimitMessage,
              ),
            ),
            findsNothing,
          );
        }
        await _captureFullRange(
          tester,
          boundary: rig.boundary,
          viewport: viewport,
          flow: 'Ordinary send',
          screenId: refusal.id,
          variant: 'base',
          primaryControls: custodyBlocked
              ? const ['Review recovery steps', 'Settings']
              : const ['Close request'],
          evidence: {
            'renderPath': custodyBlocked
                ? 'ProductShell > StorageScreen typed custody block'
                : 'ProductShell > SharedRequestScreen typed refusal',
            'nativeFailureCode': refusal.code,
            'failureBoundary': refusal.signing ? 'signing' : 'intake',
            if (refusal.id == 'ordinary-wrong-network') ...{
              'n4_02': 'OPEN',
              'authoritativeIncomingNetwork': 'not provided by current failure',
              'networkClaimInvented': false,
            },
          },
        );
        await rig.dispose(tester);
      });
    }
  }
}
