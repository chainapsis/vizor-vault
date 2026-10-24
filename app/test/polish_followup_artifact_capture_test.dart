import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/address_controller.dart';
import 'package:vault/ui/address_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/phrase_screen.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/retirement_screen.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

const _captureEnabled = bool.fromEnvironment('POLISH_FOLLOWUP_CAPTURE');
const _captureDirectory = String.fromEnvironment(
  'VAULT_CAPTURE_DIRECTORY',
  defaultValue: '../artifacts/polish-followup-captures-20261024',
);
const _sourceRevision = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
const _expectedSourceRevision = '9e527c35e258fc75b44a2d241fdb61c50abf7d43';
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
    name: '390-light',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '390-dark',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
];

const _names = <(String, AccountDisplayName)>[
  ('base', AccountDisplayName.defaultAccount0),
];

final _captures = <Map<String, Object?>>[];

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
  Map<String, Object?> evidence = const {},
}) async {
  expect(tester.takeException(), isNull);
  final media = MediaQuery.of(tester.element(find.byType(Scaffold).first));
  expect(media.size, viewport.size);
  expect(media.devicePixelRatio, _devicePixelRatio);
  expect(media.padding.top, _safeAreaTop);
  expect(media.padding.bottom, _safeAreaBottom);

  final scroll = _longestVerticalScroll(tester);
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
  final service = RecordingAccountService()
    ..onReveal = () async => AccountDisplay.fromNative(
      fixture(),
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
      'fixture': 'public synthetic account display',
      'containsProductionQr': false,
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
  final service = RecordingAddressService()
    ..onVerify = (id, handle) async => addressResult(id, handle);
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
      evidence: {'accountNameKind': kind, 'publicSyntheticAddress': true},
    );
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await controller.close();
  controller.dispose();
  await service.privacy.close();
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
      primaryControls: const ['Slide to view words'],
      evidence: {
        'accountNameKind': kind,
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
      evidence: {'accountNameKind': kind, 'nativeRemovalInvoked': false},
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
  late RecordingSharedSpendService service;
  service = RecordingSharedSpendService(
    canonicalRound: true,
    autoClose: false,
    roundReviewBuilder: (id) => {
      ...service.defaultRoundReview(id),
      'roundCount': 2,
      'final_round': false,
    },
  )..installChannel();
  service.transformReply = (method, reply) {
    if (method != 'finishSharedSpend') return reply;
    return {...Map<String, dynamic>.from(reply! as Map), 'frameCount': 1};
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
  const channel = MethodChannel('com.chainapsis.seal/native');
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
        'count': 1,
        'size': 21,
        'modules': Uint8List.fromList(('0' * (21 * 21)).codeUnits),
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
  expect(find.text('Scan next request'), findsOneWidget);
  expect(find.byTooltip('Close'), findsOneWidget);
  await tester.tap(find.byTooltip('Close'));
  await tester.pumpAndSettle();
  expect(find.text('Cancel remaining requests?'), findsOneWidget);
  expect(find.text('Keep signing'), findsOneWidget);
  await _captureFullRange(
    tester,
    boundary: boundary,
    scenario: 'response-exit-confirmation',
    viewport: viewport,
    primaryControls: const ['Keep signing', 'Cancel remaining requests'],
    evidence: const {
      'responseFrame': 'public non-scannable synthetic matrix',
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
      'responseFrame': 'public non-scannable synthetic matrix',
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
  expect(preview.top, greaterThan(appBar.bottom));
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
    'schema': 'vault.polish-followup-captures.v1',
    'sourceRevision': _sourceRevision,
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
      await _captureAddressNames(tester, viewport);
      await _capturePhraseNames(tester, viewport);
      await _captureRemovalNames(tester, viewport);
      await _captureResponseExit(tester, viewport);
      await _captureTallScan(tester, viewport);
    }, skip: !_captureEnabled);
  }
}
