// Alternate Debug entrypoint for native-rendered presentation evidence only.
// No product route, custody adapter, key store or camera is replaced by this
// file in lib/main.dart. Actual-store E2E and unlock motion run separately.
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:vault/ui/request_phase.dart';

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
          'scene': parameters['scene'],
          'theme': parameters['theme'],
          'textScale': parameters['scale'],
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
        '/data/user/0/com.keplr.vizor.vault.e2e/files/dial-capture',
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

class _CaptureState extends State<_Capture> {
  _PresentationController? _app;
  VaultController? _signer;
  ConnectionStateController? _connections;
  Brightness _brightness = Brightness.light;
  double _scale = 1;
  bool _held = false;

  Future<void> show(Map<String, String> parameters) async {
    if (_held) {
      GestureBinding.instance.handlePointerEvent(
        const PointerCancelEvent(pointer: 7),
      );
      _held = false;
    }
    final oldApp = _app, oldSigner = _signer, oldConnections = _connections;
    final scene = parameters['scene'] ?? 'normal';
    final signer = VaultController(CustodyObservationNative());
    final walletContext = PassphraseFake()
      ..selected = scene == 'check'
          ? WalletContextKind.unavailable
          : scene == 'passphrase'
          ? WalletContextKind.passphrase
          : WalletContextKind.base;
    final app = _PresentationController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: walletContext,
      accountDisplayNameStore: _Names(),
      accountAvatarStore: MemoryAvatarStore(),
    );
    await app.refreshInventory();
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
    if (scene == 'connection') {
      connectionService.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
    }
    final connections = ConnectionStateController(connectionService)
      ..onLifecycle(AppLifecycleState.resumed);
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
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(_brightness),
    scrollBehavior: const VaultScrollBehavior(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(_scale)),
      child: child!,
    ),
    home: Scaffold(
      body: _app == null
          ? const SizedBox.shrink()
          : HomeScreen(
              key: ObjectKey(_app),
              controller: _app!,
              connectionState: _connections,
            ),
    ),
  );
}
