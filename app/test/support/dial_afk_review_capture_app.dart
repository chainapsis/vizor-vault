// Alternate Debug entrypoint for native-rendered presentation evidence only.
// No product route, custody adapter, key store or camera is replaced by this
// file in lib/main.dart. Actual-store E2E and unlock motion run separately.
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:vault/ui/request_phase.dart';
import 'package:flutter/services.dart';
import 'package:vault/data/native_support_diagnostic.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/data/spend_review.dart';
import 'package:vault/data/native_spend_review.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/spend_review_body.dart';
import 'package:vault/ui/spend_review_details.dart';
import 'package:vault/ui/task_components.dart';

import 'dart:developer';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/copy/controller_messages.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/scroll_affordance.dart';
import 'package:vault/ui/unified_scan_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'account_avatar_fakes.dart';
import 'connection_state_fake.dart';
import 'custody_fakes.dart';
import 'passphrase_fakes.dart';

class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

class _PresentationController extends AppController {
  _PresentationController(
    super.signer, {
    required super.vaultService,
    required super.passphraseService,
    required super.accountDisplayNameStore,
    required super.accountAvatarStore,
  });

  bool failure = false;
  @override
  UnifiedScanFailureNotice? get unifiedScanFailureNotice => failure
      ? const UnifiedScanFailureNotice(
          message: ControllerMessage(ControllerMessageCode.unifiedScanFailed),
          supportCode: 'native',
        )
      : null;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!const bool.fromEnvironment('dart.vm.product')) {
    final key = GlobalKey<_CaptureState>();
    registerExtension('ext.vault.dialCapture', (_, parameters) async {
      await key.currentState!.show(parameters);
      return ServiceExtensionResponse.result(
        jsonEncode({
          'presentationFixtureOnly': true,
          ...key.currentState!.observation,
        }),
      );
    });
    final boundary = GlobalKey();
    runApp(
      RepaintBoundary(
        key: boundary,
        child: _Capture(key: key),
      ),
    );
    // The Android no-network manifest intentionally prevents a Debug VM socket.
    // Keep file-based rendering control in this alternate test entrypoint only.
    if (Platform.isAndroid) {
      final control = Directory(
        '/data/user/0/com.chainapsis.seal.e2e/files/dial-capture',
      )..createSync(recursive: true);
      String? last;
      var running = false;
      Timer.periodic(const Duration(milliseconds: 150), (_) async {
        if (running || key.currentState == null) return;
        final command = File('${control.path}/command.json');
        if (!command.existsSync()) return;
        Map<String, dynamic> request;
        try {
          request =
              jsonDecode(command.readAsStringSync()) as Map<String, dynamic>;
        } catch (_) {
          return;
        }
        final nonce = request['nonce'] as String;
        if (last == nonce) return;
        last = nonce;
        running = true;
        try {
          await key.currentState!.show(
            Map<String, String>.from(request['parameters'] as Map),
          );
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          File('${control.path}/frame.png')
              .writeAsBytesSync(data!.buffer.asUint8List());
          final response = {
            'nonce': nonce,
            'width': image.width,
            'height': image.height,
            'presentationFixtureOnly': true,
            ...key.currentState!.observation,
          };
          image.dispose();
          File('${control.path}/status.json')
              .writeAsStringSync(jsonEncode(response));
        } catch (error) {
          File('${control.path}/status.json').writeAsStringSync(
            jsonEncode({
              'nonce': nonce,
              'errorType': error.runtimeType.toString(),
            }),
          );
        } finally {
          running = false;
        }
      });
    }
  } else {
    throw StateError('This presentation fixture requires a Debug build');
  }
}

class _Capture extends StatefulWidget {
  const _Capture({super.key});
  @override
  State<_Capture> createState() => _CaptureState();
}

class _CaptureState extends State<_Capture> with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();
  String _surface = 'home-normal', _sourcePin = '';
  int _frameSerial = 0;
  SpendReview? _review;
  final _request = SharedRequestController(
    _NoOperations(),
    camera: _AllowedCamera(),
    waitForHiddenFrame: () async {},
  );
  Map<String, Object?> get observation => {
    'surface': _surface,
    'sourcePin': _sourcePin,
    'theme': _brightness.name,
    'textScale': _scale,
    'logicalWidth': MediaQueryData.fromView(View.of(context)).size.width,
    'logicalHeight': MediaQueryData.fromView(View.of(context)).size.height,
    'stage': _app?.stage.name,
    'section': _app?.section.name,
    'stableFrameToken': _frameSerial.toString(),
    'statusIcons': SystemChrome.latestStyle?.statusBarIconBrightness?.name,
    'presentationFixtureOnly': true,
  };
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _app?.onLifecycle(state);
    _connections?.onLifecycle(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _app?.dispose();
    _signer?.dispose();
    _connections?.dispose();
    _request.dispose();
    super.dispose();
  }

  _PresentationController? _app;
  VaultController? _signer;
  ConnectionStateController? _connections;
  Brightness _brightness = Brightness.light;
  double _scale = 1;
  bool _held = false;

  Future<void> show(Map<String, String> parameters) async {
    ++_frameSerial;
    if (parameters['action'] case final action?) {
      if (_app == null) throw StateError('No rendered public fixture');
      switch (action) {
        case 'settings':
          _surface = 'settings';
          _app!.selectSection(AppSection.settings);
        case 'back':
          _surface = 'home-normal';
          await _app!.goBack();
        default:
          throw ArgumentError.value(action);
      }
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return;
    }
    if (_held) {
      GestureBinding.instance.handlePointerEvent(
        const PointerCancelEvent(pointer: 7),
      );
      _held = false;
    }
    final oldApp = _app, oldSigner = _signer, oldConnections = _connections;
    final surface = parameters['surface'] ?? 'home-normal';
    final scene =
        parameters['scene'] ?? (surface == 'home-card' ? 'failure' : 'normal');
    _navigator.currentState?.popUntil((route) => route.isFirst);
    _sourcePin = parameters['sourcePin'] ?? '';
    _surface = surface;
    _review = parameters['reviewJson'] == null
        ? null
        : _publicNativeReview(parameters['reviewJson']!);
    if (surface == 'review-details' && _review == null) {
      throw ArgumentError('Public review fixture required');
    }
    if (surface == 'request-failure-details') {
      await _request.start();
    }
    final signer = VaultController(CustodyObservationNative());
    final walletContext = PassphraseFake()
      ..selected = scene == 'check'
          ? WalletContextKind.unavailable
          : scene == 'passphrase'
          ? WalletContextKind.passphrase
          : WalletContextKind.base;
    final inventory = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    final app = _PresentationController(
      signer,
      vaultService: inventory,
      passphraseService: walletContext,
      accountDisplayNameStore: _Names(),
      accountAvatarStore: MemoryAvatarStore(),
    );
    await app.refreshInventory();
    inventory.onInventory = () async {
      await Future<void>.delayed(const Duration(milliseconds: 650));
      return VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': 'android-strongbox',
        'recoveryEligible': true,
      });
    };
    if (scene == 'screenshot') {
      app.recoveryMessage = AppMessage.phraseScreenshotExposure;
    }
    if (surface == 'settings' || surface == 'profile-image-sheet') {
      app.selectSection(AppSection.settings);
    }

    if (scene == 'unconfirmed') {
      app.requests.phase = RequestPhase.responded;
      await app.requests.close();
    }
    app.failure = scene == 'failure';
    app.inventoryBusy = scene == 'busy';
    if (scene == 'intro') {
      app.connectionIntroductionPending = true;
      app.setupMetadata = const VaultSetupMetadata(
        origin: VaultSetupOrigin.created,
        month: '2026-11',
      );
    }
    final connectionService = ConnectionFake();
    if (scene == 'connection' || scene == 'connection-failure') {
      connectionService.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
    }
    if (scene == 'connection-failure') {
      connectionService.onOpen = () async =>
          throw StateError('public settings fixture');
    }
    final connections = ConnectionStateController(connectionService)
      ..onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    if (scene == 'connection-failure') await connections.openSettings();
    setState(() {
      _app = app;
      _signer = signer;
      _connections = connections;
      _brightness = parameters['theme'] == 'dark'
          ? Brightness.dark
          : Brightness.light;
      _scale = double.parse(parameters['scale'] ?? '1');
    });
    await WidgetsBinding.instance.endOfFrame;
    oldApp?.dispose();
    oldSigner?.dispose();
    oldConnections?.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (surface == 'profile-image-sheet') {
      unawaited(
        showAccountAvatarSheet(
          _navigator.currentState!.overlay!.context,
          controller: app.accountAvatars,
        ),
      );
    } else if (surface == 'review-details') {
      unawaited(
        showVaultDetailsSheet<void>(
          _navigator.currentState!.overlay!.context,
          title: ScreenCopy.transactionDetails,
          child: SpendReviewDetails(
            review: _review!,
            outputs: verifiedSpendOutputs(
              _review!,
              AccountDisplayName.defaultAccount0,
            ),
            singleSendAccountLabel: 'Account 0',
          ),
        ),
      );
    } else if (surface == 'request-failure-details') {
      void open(Element e) {
        if (e.widget case Semantics(:final properties)
            when properties.identifier ==
                VaultSemanticIds.reviewSupportDetails) {
          void invoke(Element child) {
            if (child.widget case InkWell(:final onTap?)) {
              onTap();
              return;
            }
            if (child.widget case GestureDetector(:final onTap?)) {
              onTap();
              return;
            }
            child.visitChildren(invoke);
          }

          if (properties.onTap case final callback?) {
            callback();
          } else {
            e.visitChildren(invoke);
          }
        } else {
          e.visitChildren(open);
        }
      }

      context.visitChildElements(open);
    }
    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (parameters['scroll'] == 'bottom') {
      void scroll(Element element) {
        if (element is StatefulElement && element.state is ScrollableState) {
          final state = element.state as ScrollableState;
          state.position.jumpTo(state.position.maxScrollExtent);
        }
        element.visitChildren(scroll);
      }

      context.visitChildElements(scroll);
    }
    if (scene == 'pressed') {
      void hold(Element element) {
        if (element.widget.key ==
            const ValueKey(VaultSemanticIds.actionScanRequest)) {
          final box = element.findRenderObject()! as RenderBox;
          GestureBinding.instance.handlePointerEvent(
            PointerDownEvent(
              pointer: 7,
              position: box.localToGlobal(box.size.center(Offset.zero)),
            ),
          );
          _held = true;
        } else {
          element.visitChildren(hold);
        }
      }

      context.visitChildElements(hold);
    }
    await WidgetsBinding.instance.endOfFrame;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: _navigator,
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(_brightness),
    scrollBehavior: const VaultScrollBehavior(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(_scale)),
      child: child!,
    ),
    home: Builder(
      builder: (context) => _app == null
          ? const Scaffold(body: SizedBox.shrink())
          : _surface == 'request-failure-details'
          ? SharedRequestScreen(controller: _request, onExit: () async {})
          : _surface == 'review-details'
          ? Scaffold(
              appBar: vaultAppBar(
                context,
                title: const Text(ScreenCopy.reviewPayment),
              ),
              body: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: SpendReviewBody(review: _review!),
                ),
              ),
            )
          : ProductShell(
              key: ObjectKey(_app),
              controller: _app!,
              connectionState: _connections,
            ),
    ),
  );
}

class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

class _NoOperations implements SharedSpendService {
  @override
  Stream<SharedSpendEvent> get events => const Stream.empty();
  @override
  Future<SharedSpendScanSession> start(String id) async => throw NativeFailure(
    'signing_failed',
    diagnostic: NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'signing-round-finish',
      'reason': 'native',
      'nativeStatus': 8,
    }),
  );
  @override
  Future<void> cancel(String id, {String? handle}) async {}
  @override
  Future<void> acknowledgeHidden(String id, {String? displayId}) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('No native operations in presentation fixture');
}

SpendReview _publicNativeReview(String source) {
  final value = jsonDecode(source) as Map<String, dynamic>;
  List<int> bytes(String key) {
    final text = value[key] as String;
    if (text.length != 64 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(text)) {
      throw const FormatException('Expected public fixture identity');
    }
    return [
      for (var i = 0; i < 64; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16),
    ];
  }

  return NativeSpendReview.decodeJson(
    source,
    identity: NativeSpendReviewIdentity(
      requestId: bytes('request_id'),
      requestDigest: bytes('request_digest'),
      accountCommitment: bytes('account_commitment'),
      reviewHash: bytes('review_hash'),
      effectHash: bytes('effect_hash'),
      shieldedSighash: bytes('shielded_sighash'),
    ),
  ).review;
}
