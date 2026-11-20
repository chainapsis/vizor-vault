import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/unified_scan_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/address_controller.dart';
import 'package:vault/ui/address_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/phrase_screen.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/request_phase.dart';
import 'package:vault/ui/retirement_screen.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/unified_scan_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';

const _captureEnabled = bool.fromEnvironment('UIUX_ROUND4_CAPTURE');
const _captureDirectory = String.fromEnvironment(
  'VAULT_CAPTURE_DIRECTORY',
  defaultValue:
      '../artifacts/polish-qr-layout-followup-mainnet-20261024/captures-final',
);
const _accountDisplayFixturePath = String.fromEnvironment(
  'VAULT_MAINNET_ACCOUNT_DISPLAY',
  defaultValue: '../artifacts/polish-qr-layout-followup-mainnet-20261024/fixtures/mainnet-account/account-display.json',
);
const _responseMatrixFixturePath = String.fromEnvironment(
  'VAULT_MAINNET_RESPONSE_MATRICES',
  defaultValue: '../artifacts/polish-qr-layout-followup-mainnet-20261024/fixtures/mainnet-response/response-qr/expected-matrices.json',
);
const _sourceRevision = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
const _expectedSourceRevision = '02834b74035f7cb2e3ba1ed5cd92f240c0bb78d5';
const _devicePixelRatio = 3.0;
const _safeAreaTop = 47.0;
const _safeAreaBottom = 34.0;

typedef _Viewport = ({
  String name,
  Size size,
  double textScale,
  Brightness brightness,
});

const _viewports = <_Viewport>[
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

const _names = <(String, AccountDisplayName)>[
  ('base', AccountDisplayName.defaultAccount0),
];

final _captures = <Map<String, Object?>>[];
var _networkEpoch = 3;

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

Future<void> _flush() async {
  for (var index = 0; index < 8; index++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void _configureViewport(WidgetTester tester, _Viewport viewport) {
  tester.view
    ..physicalSize = Size(
      viewport.size.width * _devicePixelRatio,
      viewport.size.height * _devicePixelRatio,
    )
    ..devicePixelRatio = _devicePixelRatio
    ..padding = const FakeViewPadding(
      top: _safeAreaTop * _devicePixelRatio,
      bottom: _safeAreaBottom * _devicePixelRatio,
    )
    ..viewPadding = const FakeViewPadding(
      top: _safeAreaTop * _devicePixelRatio,
      bottom: _safeAreaBottom * _devicePixelRatio,
    );
  tester.platformDispatcher
    ..platformBrightnessTestValue = viewport.brightness
    ..textScaleFactorTestValue = viewport.textScale
    ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

Widget _surface(_Viewport viewport, GlobalKey boundary, Widget child) =>
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(viewport.brightness),
        home: child,
      ),
    );

ScrollableState? _longestVerticalScroll(WidgetTester tester) {
  ScrollableState? selected;
  var longest = 0.0;
  for (final element in find.byType(Scrollable).evaluate()) {
    final state = (element as StatefulElement).state as ScrollableState;
    if (!state.position.hasContentDimensions ||
        state.position.axis != Axis.vertical ||
        state.position.maxScrollExtent <= longest) {
      continue;
    }
    selected = state;
    longest = state.position.maxScrollExtent;
  }
  return selected;
}

Future<void> _captureFullRange(
  WidgetTester tester, {
  required GlobalKey boundary,
  required String scenario,
  required _Viewport viewport,
  required List<String> primaryControls,
  Finder? scrollable,
  Map<String, Object?> evidence = const {},
}) async {
  expect(tester.takeException(), isNull);
  final media = MediaQuery.of(tester.element(find.byType(Scaffold).first));
  expect(media.size, viewport.size);
  expect(media.devicePixelRatio, _devicePixelRatio);
  expect(media.padding.top, _safeAreaTop);
  expect(media.padding.bottom, _safeAreaBottom);

  final scroll = scrollable == null
      ? _longestVerticalScroll(tester)
      : tester.state<ScrollableState>(scrollable);
  final maximum = scroll?.position.maxScrollExtent ?? 0;
  final span = scroll?.position.viewportDimension ?? viewport.size.height;
  final offsets = <double>[0];
  if (maximum > 1) {
    final intervals = (maximum / span).ceil();
    for (var index = 1; index <= intervals; index++) {
      offsets.add(maximum * index / intervals);
    }
  }

  for (var index = 0; index < offsets.length; index++) {
    final offset = offsets[index];
    if (scroll != null) {
      scroll.position.jumpTo(offset);
      await tester.pump();
    }
    final suffix = offsets.length == 1
        ? ''
        : '-part-${(index + 1).toString().padLeft(2, '0')}';
    final stem = '$scenario-${viewport.name}$suffix';
    final boundaryObject =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundaryObject.toImage(pixelRatio: _devicePixelRatio);
      expect(
        (image.width, image.height),
        (
          (viewport.size.width * _devicePixelRatio).round(),
          (viewport.size.height * _devicePixelRatio).round(),
        ),
      );
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = png!.buffer.asUint8List();
      image.dispose();
      final directory = Directory(_captureDirectory)
        ..createSync(recursive: true);
      File('${directory.path}/$stem.png').writeAsBytesSync(bytes);
      final record = <String, Object?>{
        'scenario': scenario,
        'file': '$stem.png',
        'theme': viewport.brightness.name,
        'logicalSize': {
          'width': viewport.size.width,
          'height': viewport.size.height,
        },
        'pixelSize': {
          'width': (viewport.size.width * _devicePixelRatio).round(),
          'height': (viewport.size.height * _devicePixelRatio).round(),
        },
        'devicePixelRatio': _devicePixelRatio,
        'textScale': viewport.textScale,
        'safeArea': {
          'top': media.padding.top,
          'bottom': media.padding.bottom,
          'left': media.padding.left,
          'right': media.padding.right,
        },
        'scroll': {
          'offset': offset,
          'maximum': maximum,
          'viewport': span,
          'segment': index + 1,
          'segments': offsets.length,
          'fullRangeCovered': true,
          'overlapRatio': offsets.length == 1 ? 0 : 1 - (offsets[1] / span),
        },
        'primaryControls': primaryControls,
        'imageBytes': bytes.length,
        ...evidence,
      };
      File('${directory.path}/$stem.json').writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(record)}\n',
      );
      _captures.add(record);
    });
  }
}

Future<AppController> _lockedApp(
  VaultController signer, {
  RecordingAccountService? accountService,
  RecordingSharedSpendService? sharedSpendService,
  CameraService? camera,
}) async {
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    ),
    passphraseService: PassphraseFake(),
    accountService: accountService,
    sharedSpendService: sharedSpendService,
    requestCameraService: camera,
    waitForHiddenFrame: () async {},
  );
  await app.refreshInventory();
  return app;
}

Future<void> _captureAccount(WidgetTester tester, _Viewport viewport) async {
  final signer = VaultController(CustodyObservationNative());
  final accountFixture = jsonDecode(
    File(_accountDisplayFixturePath).readAsStringSync(),
  ) as Map<String, dynamic>;
  expect(accountFixture['network'], 'mainnet');
  final service = RecordingAccountService()
    ..onReveal = () async => AccountDisplay.fromNative(
      accountFixture,
      lifetime: const TimedQrLifetime(Duration(minutes: 2)),
    );
  final app = await _lockedApp(signer, accountService: service);
  app.openAccountReveal();
  app.acknowledgeAccount(true);
  await app.revealAccount();
  expect(app.accountDisplay?.frameCount, 1);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    _surface(
      viewport,
      boundary,
      AccountScreen(controller: app, presentationService: _Presentation()),
    ),
  );
  await tester.pumpAndSettle();
  await tester.runAsync(_flush);
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('account-qr-preparing')), findsNothing);
  expect(app.accountDisplay?.isClosed, isFalse);
  expect(app.accountDisplay!.frames.first.isDark(0, 0), isTrue);
  expect(
    find.byWidgetPredicate(
      (widget) => widget is CustomPaint && widget.painter is QrMatrixPainter,
    ),
    findsOneWidget,
  );
  expect(find.byKey(const ValueKey('qr-frame-controls')), findsNothing);
  expect(find.textContaining('Part '), findsNothing);
  expect(find.text('Pause'), findsNothing);
  expect(find.text('Next'), findsNothing);
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'account-single-frame',
    viewport: viewport,
    primaryControls: const ['Hide account QR'],
    evidence: const {
      'frameCount': 1,
      'network': 'mainnet',
      'fixture': 'mainnet-ordinary public native-producer account pairing rendered with the production 400-byte account profile',
      'pairingSha256':
          '49fb76b63456defcf8bd86655d134bd3dcfd34f1012cd371d2a7a19a6bf6acae',
      'physicalAcceptance': false,
    },
  );

  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await app.closeAccountReveal();
  app.dispose();
  signer.dispose();
  await service.privacy.close();
}

Future<void> _captureAddressNames(
  WidgetTester tester,
  _Viewport viewport,
) async {
  final mainnetAddresses = jsonDecode(
    File('../fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  expect(mainnetAddresses['network'], 'mainnet');
  final rotated = (mainnetAddresses['cases'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((entry) => entry['name'] == 'rotated_external');
  final service = RecordingAddressService()
    ..onVerify = (id, handle) async => AddressVerification.fromReply(
      {
        'version': 1,
        'id': id,
        'verification': {
          'handle': handle,
          'network': 'mainnet',
          'accountIndex': 0,
          'ownership': rotated['ownership'],
          'address': rotated['address'],
        },
      },
      id: id,
      handle: handle,
    );
  final controller = AddressController(
    service,
    camera: RequestCamera(),
    waitForHiddenFrame: () async {},
  );
  await controller.start();
  final handle = controller.scanHandle!;
  controller.acceptCameraResult(controller.operationId!, handle, {
    'ok': true,
    'handle': handle,
    'status': 'addressAccepted',
  });
  final names = <(String, AccountDisplayName)>[
    ..._names,
    ('custom', AccountDisplayName.fromLocalInput('Travel vault')),
    ('passphrase', AccountDisplayName.fromLocalInput('Passphrase wallet')),
  ];
  for (final (kind, name) in names) {
    final boundary = GlobalKey();
    await tester.pumpWidget(
      _surface(
        viewport,
        boundary,
        AddressScreen(
          controller: controller,
          accountName: name,
          onExit: controller.close,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(name.signingLabel), findsOneWidget);
    await _captureFullRange(
      tester,
      boundary: boundary,
      scenario: 'address-name-$kind',
      viewport: viewport,
      primaryControls: const ['Hide and return home'],
      evidence: {
        'accountNameKind': kind,
        'network': 'mainnet',
        'fixture':
            'fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json',
        'publicSyntheticAddress': true,
      },
    );
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await controller.close();
  controller.dispose();
  await service.privacy.close();
}

Future<void> _captureUnifiedSurfaces(
  WidgetTester tester,
  _Viewport viewport,
) async {
  final mainnetAddresses = jsonDecode(
    File('../fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  expect(mainnetAddresses['network'], 'mainnet');
  final rotated = (mainnetAddresses['cases'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((entry) => entry['name'] == 'rotated_external');
  final addressService = RecordingAddressService()
    ..onVerify = (id, handle) async => AddressVerification.fromReply(
      {
        'version': 1,
        'id': id,
        'verification': {
          'handle': handle,
          'network': 'mainnet',
          'accountIndex': 0,
          'ownership': rotated['ownership'],
          'address': rotated['address'],
        },
      },
      id: id,
      handle: handle,
    );
  final unifiedService = RecordingUnifiedScanService(selectionKind: 'address');
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    ),
    passphraseService: PassphraseFake(),
    addressService: addressService,
    addressCameraService: RequestCamera(),
    unifiedScanService: unifiedService,
    unifiedCameraService: RequestCamera(),
    waitForHiddenFrame: () async {},
  );
  await app.refreshInventory();
  expect(app.stage, AppStage.shell);

  final boundary = GlobalKey();
  await tester.pumpWidget(
    _surface(
      viewport,
      boundary,
      ProductShell(
        controller: app,
        cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('Scan Request'), findsOneWidget);
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'home-single-scan-request',
    viewport: viewport,
    primaryControls: const ['Scan Request'],
    evidence: const {
      'network': 'mainnet',
      'scanEntryCount': 1,
      'nativeUiClaimed': false,
      'catalogFlow': 'Home',
      'catalogScreenId': 'home-ready',
    },
  );

  await app.openUnifiedScan();
  await tester.pumpAndSettle();
  expect(app.stage, AppStage.unifiedScan);
  expect(find.byType(SharedScanPresentation), findsOneWidget);
  expect(find.text('Scan Request'), findsOneWidget);
  expect(
    find.text(controllerMessageText(UnifiedScanController.guidance)),
    findsOneWidget,
  );
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'unified-scan-neutral',
    viewport: viewport,
    primaryControls: const ['Cancel'],
    evidence: const {
      'cameraInput': 'synthetic black host surface',
      'nativeScannerClaimed': false,
      'nativeUiClaimed': false,
      'catalogFlow': 'Ordinary send',
      'catalogScreenId': 'ordinary-permission-pending',
    },
  );

  final session = unifiedService.session;
  unifiedService.eventsController.add(
    UnifiedScanEvent.fromNative({
      'version': 1,
      'id': session.id,
      'handle': session.handle,
      'generation': session.generation,
      'phase': 'unsupported',
      'result': {'code': 'unsupported_qr'},
    }),
  );
  await tester.pump();
  expect(app.unified.phase, UnifiedScanPhase.scanning);
  expect(
    find.text(controllerMessageText(UnifiedScanController.unsupportedMessage)),
    findsOneWidget,
  );
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'unified-scan-unsupported',
    viewport: viewport,
    primaryControls: const ['Cancel'],
    evidence: const {
      'nativeEvent': 'unsupported_qr',
      'visiblePolicy': 'show inline unsupported QR feedback while scanning',
      'cameraInput': 'synthetic black host surface',
      'nativeScannerClaimed': false,
      'nativeUiClaimed': false,
      'catalogFlow': 'Ordinary send',
      'catalogScreenId': 'ordinary-permission-pending',
    },
  );

  unifiedService.emitCandidate();
  await tester.runAsync(_flush);
  await tester.pumpAndSettle();
  expect(app.stage, AppStage.addressCheck);
  expect(app.addresses.verification, isNotNull);
  expect(find.text('Shielded address'), findsOneWidget);
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'unified-adopted-address-result',
    viewport: viewport,
    primaryControls: const ['Hide and return home'],
    evidence: const {
      'network': 'mainnet',
      'selection': 'address',
      'adoptionPath': 'unified scan candidate to address result',
      'fixture':
          'fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json',
      'publicSyntheticAddress': true,
      'nativeUiClaimed': false,
      'catalogFlow': 'Address check',
      'catalogScreenId': 'address-check-match',
    },
  );

  await tester.pumpWidget(const SizedBox.shrink());
  await app.addresses.close();
  app.dispose();
  signer.dispose();
  await addressService.privacy.close();
  await unifiedService.dispose();
}

Future<void> _captureUnifiedRequestSelection(
  WidgetTester tester,
  _Viewport viewport,
) async {
  final requestService = RecordingSharedSpendService()..installChannel();
  final unifiedService = RecordingUnifiedScanService(selectionKind: 'request');
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    ),
    passphraseService: PassphraseFake(),
    sharedSpendService: requestService,
    requestCameraService: RequestCamera(),
    unifiedScanService: unifiedService,
    unifiedCameraService: RequestCamera(),
    waitForHiddenFrame: () async {},
  );
  await app.refreshInventory();
  final boundary = GlobalKey();
  await tester.pumpWidget(
    _surface(
      viewport,
      boundary,
      ProductShell(
        controller: app,
        cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await app.openUnifiedScan();
  await tester.pumpAndSettle();
  expect(app.stage, AppStage.unifiedScan);
  final initialOperation = app.unified.operationId;
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'unified-request-neutral',
    viewport: viewport,
    primaryControls: const ['Cancel'],
    evidence: const {
      'catalogFlow': 'Ordinary send',
      'catalogScreenId': 'ordinary-permission-pending',
      'orderedBefore': 'unified-selected-request-step-1',
      'cameraInput': 'synthetic black host surface',
      'nativeUiClaimed': false,
    },
  );
  unifiedService.emitCandidate();
  await tester.runAsync(_flush);
  await tester.pumpAndSettle();
  expect(app.stage, AppStage.requestReview);
  expect(app.requests.phase, RequestPhase.scanning);
  expect(app.requests.operationId, initialOperation);
  expect(find.text('Scan Request'), findsOneWidget);
  expect(find.textContaining('Receiving request…'), findsOneWidget);
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'unified-selected-request-step-1',
    viewport: viewport,
    primaryControls: const ['Cancel'],
    evidence: const {
      'network': 'mainnet',
      'orderedAfter': 'unified-request-neutral',
      'sameSyntheticOperation': true,
      'selection': 'request',
      'adoptionPath': 'unified candidate to selected request scan',
      'secondCameraPermissionRequest': false,
      'secondNativeStart': false,
      'nativeUiClaimed': false,
      'catalogFlow': 'Ordinary send',
      'catalogScreenId': 'ordinary-scan',
    },
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await app.requests.close(terminal: true);
  app.dispose();
  signer.dispose();
  await requestService.dispose();
  await unifiedService.dispose();
}

Future<void> _catalogSelectNetwork(int network) async {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'networkState' && call.arguments == null) {
      return {'version': 1, 'network': network, 'epoch': ++_networkEpoch};
    }
    if (call.method == 'qrAutoCloseRead') {
      return {
        'version': 1,
        'enabled': false,
        'revision': 1,
        'retryRequired': false,
      };
    }
    if (call.method == 'appVersion') {
      return {
        'version': 1,
        'name': '0.1.0',
        'build': '2026102031',
        'supportedNetworkUpgrade': 'public upgrade',
      };
    }
    throw MissingPluginException();
  });
  await verifyNativeSignerNetwork();
}

Future<void> _captureWrongNetworkAddress(
  WidgetTester tester,
  _Viewport viewport,
) async {
  await _catalogSelectNetwork(2);
  final service = RecordingUnifiedScanService(selectionKind: 'address');
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    ),
    passphraseService: PassphraseFake(),
    unifiedScanService: service,
    unifiedCameraService: RequestCamera(),
    waitForHiddenFrame: () async {},
  );
  await app.refreshInventory();
  final boundary = GlobalKey();
  await tester.pumpWidget(
    _surface(
      viewport,
      boundary,
      ProductShell(
        controller: app,
        cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await app.openUnifiedScan();
  await tester.pumpAndSettle();
  expect(kSignerNetwork, 'testnet');
  final session = service.session;
  // Exact 028 native source maps this public Mainnet O-only address to
  // InvalidInput(1), then unsupported_qr. This host seam renders that current
  // event; it does not run native address decoding or future ownership code.
  service.eventsController.add(
    UnifiedScanEvent.fromNative({
      'version': 1,
      'id': session.id,
      'handle': session.handle,
      'generation': session.generation,
      'phase': 'unsupported',
      'result': {'code': 'unsupported_qr'},
    }),
  );
  await tester.pump();
  expect(app.stage, AppStage.unifiedScan);
  expect(app.addresses.verification, isNull);
  expect(
    find.text(controllerMessageText(UnifiedScanController.unsupportedMessage)),
    findsOneWidget,
  );
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'unified-scan-wrong-network-address',
    viewport: viewport,
    primaryControls: const ['Cancel'],
    evidence: const {
      'catalogFlow': 'Address check',
      'catalogScreenId': 'address-wrong-network',
      'selectedNetwork': 'testnet',
      'inputNetwork': 'mainnet',
      'inputKind': 'public Orchard-only address; not multi-receiver',
      'nativeSourceStatus': 1,
      'nativeSourceEvent': 'unsupported_qr',
      'sourceEvidence': 'address_api.rs:174-180; Android UnifiedScanCoordinator.kt:127-135; Swift NativeBridge.swift:443-449',
      'nativeDecoderExecuted': false,
      'nativeUiClaimed': false,
      'futureAddressResultImplemented': false,
    },
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await app.closeUnifiedScan();
  app.dispose();
  signer.dispose();
  await service.dispose();
  await _catalogSelectNetwork(1);
}

Future<void> _capturePhraseNames(
  WidgetTester tester,
  _Viewport viewport,
) async {
  final signer = VaultController(CustodyObservationNative());
  final app = await _lockedApp(signer);
  app.openPhraseView();
  final names = <(String, AccountDisplayName)>[
    ..._names,
    ('custom', AccountDisplayName.fromLocalInput('Travel vault')),
    ('passphrase', AccountDisplayName.fromLocalInput('Passphrase wallet')),
  ];
  for (final (kind, name) in names) {
    final boundary = GlobalKey();
    await tester.pumpWidget(
      _surface(
        viewport,
        boundary,
        PhraseScreen(controller: app, accountName: name),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(name.signingLabel), findsOneWidget);
    expect(find.text('abandon'), findsNothing);
    expect(find.byType(EditableText), findsNothing);
    await _captureFullRange(
      tester,
      boundary: boundary,
      scenario: 'phrase-consent-name-$kind',
      viewport: viewport,
      primaryControls: const ['Slide to view Seed Phrase'],
      evidence: {
        'accountNameKind': kind,
        'network': 'mainnet',
        'secretWordsRendered': false,
        'plaintextPassphraseRendered': false,
      },
    );
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await app.closePhraseView();
  app.dispose();
  signer.dispose();
}

Future<void> _captureRemovalNames(
  WidgetTester tester,
  _Viewport viewport,
) async {
  final signer = VaultController(CustodyObservationNative());
  final app = await _lockedApp(signer);
  app.openRetirement();
  final names = <(String, AccountDisplayName)>[
    ..._names,
    ('custom', AccountDisplayName.fromLocalInput('Travel vault')),
    ('passphrase', AccountDisplayName.fromLocalInput('Passphrase wallet')),
  ];
  for (final (kind, name) in names) {
    final boundary = GlobalKey();
    await tester.pumpWidget(
      _surface(
        viewport,
        boundary,
        RetirementScreen(controller: app, accountName: name),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining(name.signingLabel), findsOneWidget);
    await _captureFullRange(
      tester,
      boundary: boundary,
      scenario: 'removal-consent-name-$kind',
      viewport: viewport,
      primaryControls: const ['Slide to remove', 'Keep wallet'],
      evidence: {
        'accountNameKind': kind,
        'network': 'mainnet',
        'nativeRemovalInvoked': false,
      },
    );
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await app.closeRetirement();
  app.dispose();
  signer.dispose();
}

Future<void> _captureResponseExit(
  WidgetTester tester,
  _Viewport viewport,
) async {
  final mainnetRound = jsonDecode(
    File('test/fixtures/signing_round_schema2_review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final responseMatrices = jsonDecode(
    File(_responseMatrixFixturePath).readAsStringSync(),
  ) as Map<String, dynamic>;
  final responseFrame = Map<String, dynamic>.from(
    (responseMatrices['frames'] as List).single as Map,
  );
  late RecordingSharedSpendService service;
  service = RecordingSharedSpendService(
    canonicalRound: true,
    autoClose: false,
    roundReviewBuilder: (id) {
      final review =
          jsonDecode(jsonEncode(mainnetRound)) as Map<String, dynamic>;
      review
        ..['operation_id'] = id
        ..['roundCount'] = 2
        ..['final_round'] = false
        ..['review_binding'] = sharedSpendFixtureHandle;
      return review;
    },
  )..installChannel();
  service.transformReply = (method, reply) {
    if (method != 'finishSharedSpend') return reply;
    return {...Map<String, dynamic>.from(reply! as Map), 'frameCount': 32};
  };
  service.onTerminate = (_) async {};
  final signer = VaultController(CustodyObservationNative());
  final app = await _lockedApp(
    signer,
    sharedSpendService: service,
    camera: RequestCamera(),
  );
  await app.openRequestReview();
  final id = app.requests.operationId!;
  service.emitScanReady(id);
  await tester.runAsync(_flush);
  await app.requests.approve();
  expect(app.requests.phase, RequestPhase.responded);

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  messenger.setMockMethodCallHandler(channel, (call) async {
    final arguments = Map<String, dynamic>.from(call.arguments as Map);
    return switch (call.method) {
      'beginQrPresentation' => {
        'version': 1,
        'id': arguments['id'],
        'status': 'active',
      },
      'endQrPresentation' => {
        'version': 1,
        'id': arguments['id'],
        'status': 'ended',
      },
      'sharedSpendResponseFrame' => {
        'version': 1,
        'id': arguments['id'],
        'displayId': arguments['displayId'],
        'index': arguments['index'],
        'count': 32,
        'size': responseFrame['size'],
        'modules': Uint8List.fromList(
          (responseFrame['modules'] as String).codeUnits,
        ),
      },
      'terminateSigningOperation' => {
        'version': 1,
        'id': arguments['id'],
        'status': 'closed',
      },
      _ => throw StateError('Unexpected capture method ${call.method}'),
    };
  });

  final boundary = GlobalKey();
  await tester.pumpWidget(
    _surface(viewport, boundary, ProductShell(controller: app)),
  );
  await tester.pumpAndSettle();
  expect(find.text('Show response'), findsOneWidget);
  expect(find.text('Part 1 of 32'), findsOneWidget);
  expect(find.text('Request 1 of 2'), findsOneWidget);
  expect(
    find.textContaining('Scan this response with your wallet app.'),
    findsNothing,
  );
  final plate = tester.getRect(find.byKey(const ValueKey('qr-plate-square')));
  final controls = tester.getRect(
    find.byKey(const ValueKey('qr-frame-controls')),
  );
  expect(plate.width, closeTo(plate.height, 0.01));
  expect(controls.top, greaterThanOrEqualTo(plate.bottom));
  expect(controls.width, greaterThanOrEqualTo(plate.width));
  for (final key in const ['qr-frame-play-pause', 'qr-frame-next']) {
    final target = tester.getRect(find.byKey(ValueKey(key)));
    expect(target.width, greaterThanOrEqualTo(48));
    expect(target.height, greaterThanOrEqualTo(48));
  }
  expect(find.text('Scan next request'), findsOneWidget);
  expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
  await tester.tap(vaultControl(VaultSemanticIds.actionClose));
  await tester.pumpAndSettle();
  expect(find.text('Cancel remaining requests?'), findsOneWidget);
  expect(find.text('Keep signing'), findsOneWidget);
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'response-exit-confirmation',
    viewport: viewport,
    primaryControls: const ['Keep signing', 'Cancel remaining requests'],
    scrollable: find
        .ancestor(
          of: find.text('Keep signing'),
          matching: find.byType(Scrollable),
        )
        .last,
    evidence: const {
      'network': 'mainnet',
      'responseFrame': 'canonical public mainnet-ordinary response matrix repeated for 32-part control geometry',
      'responseSha256':
          'cc50ebf89ff8e66184ee92d76f2289059162449e2ae84f5dff213802e1f6b521',
      'multipartControlGeometry': true,
      'frameCount': 32,
      'nativeUiClaimed': false,
    },
  );

  final keepSigning = tester.widget<FilledButton>(
    find.ancestor(
      of: find.text('Keep signing'),
      matching: find.byType(FilledButton),
    ),
  );
  keepSigning.onPressed!();
  await tester.pumpAndSettle();
  expect(find.text('Cancel remaining requests?'), findsNothing);
  expect(app.stage, AppStage.requestReview);
  expect(app.requests.operationId, id);
  expect(app.requests.phase, RequestPhase.responded);
  expect(find.text('Scan next request'), findsOneWidget);
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'response-keep-signing',
    viewport: viewport,
    primaryControls: const ['Close', 'Scan next request'],
    evidence: const {
      'operationRetained': true,
      'network': 'mainnet',
      'responseFrame': 'canonical public mainnet-ordinary response matrix repeated for 32-part control geometry',
      'responseSha256':
          'cc50ebf89ff8e66184ee92d76f2289059162449e2ae84f5dff213802e1f6b521',
      'multipartControlGeometry': true,
      'frameCount': 32,
      'nativeUiClaimed': false,
    },
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.runAsync(() => app.requests.close(terminal: true));
  app.dispose();
  signer.dispose();
  await service.dispose();
}

Future<void> _captureTallScan(WidgetTester tester, _Viewport viewport) async {
  final service = RecordingSharedSpendService(canonicalRound: true)
    ..installChannel();
  final controller = SharedRequestController(
    service,
    camera: _AllowedCamera(),
    waitForHiddenFrame: () async {},
  );
  await controller.start();
  expect(controller.phase, RequestPhase.scanning);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    _surface(
      viewport,
      boundary,
      SharedRequestScreen(
        controller: controller,
        cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
        onExit: () async {},
      ),
    ),
  );
  await tester.pump();
  final preview = tester.getRect(
    find.byKey(const ValueKey('scan-viewport-square')),
  );
  final appBar = tester.getRect(find.byType(AppBar));
  final cancel = tester.getRect(find.text('Cancel'));
  final usableCenter = (appBar.bottom + cancel.top) / 2;
  expect(preview.top, greaterThanOrEqualTo(appBar.bottom));
  expect(preview.bottom, lessThan(cancel.top));
  if (viewport.textScale == 1) {
    expect((preview.center.dy - usableCenter).abs(), lessThan(48));
  }
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'tall-scan',
    viewport: viewport,
    primaryControls: const ['Cancel'],
    evidence: {
      'cameraRect': {
        'left': preview.left,
        'top': preview.top,
        'width': preview.width,
        'height': preview.height,
      },
      'usableVerticalCenter': usableCenter,
      'cameraVerticalCenter': preview.center.dy,
      'cameraInput': 'synthetic black host surface',
      'nativeUiClaimed': false,
    },
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await controller.close(terminal: true);
  controller.dispose();
  await service.dispose();
}

void _writeManifest() {
  final directory = Directory(_captureDirectory)..createSync(recursive: true);
  final manifest = {
    'schema': 'vault.polish-qr-layout-followup.v2',
    'sourceRevision': _sourceRevision,
    'network': 'mainnet',
    'fixtures': {
      'accountDisplay': _accountDisplayFixturePath,
      'accountPairingSha256':
          '49fb76b63456defcf8bd86655d134bd3dcfd34f1012cd371d2a7a19a6bf6acae',
      'responseMatrices': _responseMatrixFixturePath,
      'responseSha256':
          'cc50ebf89ff8e66184ee92d76f2289059162449e2ae84f5dff213802e1f6b521',
    },
    'syntheticHostOnly': true,
    'nativeUiStatus': 'OPEN',
    'devicePixelRatio': _devicePixelRatio,
    'safeArea': {'top': _safeAreaTop, 'bottom': _safeAreaBottom},
    'viewports': [
      for (final viewport in _viewports)
        {
          'name': viewport.name,
          'theme': viewport.brightness.name,
          'width': viewport.size.width,
          'height': viewport.size.height,
          'textScale': viewport.textScale,
        },
    ],
    'imageCount': _captures.length,
    'scenarioCount': _captures.map((entry) => entry['scenario']).toSet().length,
    'captures': _captures,
  };
  File('${directory.path}/manifest.json').writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (!_captureEnabled) return;
    expect(_sourceRevision, _expectedSourceRevision);
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'networkState' || call.arguments != null) {
        throw MissingPluginException();
      }
      return {'version': 1, 'network': 1, 'epoch': 3};
    });
    await verifyNativeSignerNetwork();
    messenger.setMockMethodCallHandler(channel, null);
    expect(kSignerNetwork, 'mainnet');
    expect(File(_accountDisplayFixturePath).existsSync(), isTrue);
    expect(File(_responseMatrixFixturePath).existsSync(), isTrue);
    _captures.clear();
    await loadCaptureFonts();
    Directory(_captureDirectory).createSync(recursive: true);
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  tearDownAll(() {
    if (_captureEnabled) _writeManifest();
  });

  for (final viewport in _viewports) {
    testWidgets('captures the polish follow-up surfaces at ${viewport.name}', (
      tester,
    ) async {
      _configureViewport(tester, viewport);
      await _captureAccount(tester, viewport);
      await _captureUnifiedSurfaces(tester, viewport);
      await _captureUnifiedRequestSelection(tester, viewport);
      await _captureAddressNames(tester, viewport);
      await _capturePhraseNames(tester, viewport);
      await _captureRemovalNames(tester, viewport);
      await _captureResponseExit(tester, viewport);
      await _captureTallScan(tester, viewport);
      await _captureWrongNetworkAddress(tester, viewport);
    }, skip: !_captureEnabled);
  }
}
