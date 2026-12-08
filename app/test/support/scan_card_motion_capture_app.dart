// Presentation-only Simulator entrypoint. Public fakes do not touch custody,
// a camera sensor, QR decoding or signing. Never used by lib/main.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/scheduler.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';

import 'account_avatar_fakes.dart';
import 'connection_state_fake.dart';
import 'custody_fakes.dart';
import 'passphrase_fakes.dart';
import 'request_fakes.dart';
import 'unified_scan_fakes.dart';

class _Names implements AccountDisplayNameClient {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

Future<void> main() async {
  if (const bool.fromEnvironment('dart.vm.product')) {
    throw StateError('Presentation evidence requires Debug mode');
  }
  WidgetsFlutterBinding.ensureInitialized();
  final key = GlobalKey<_CaptureState>();
  registerExtension('ext.vault.scanCardMotion', (_, parameters) async {
    final result = await key.currentState!.run(parameters);
    return ServiceExtensionResponse.result(jsonEncode(result));
  });
  runApp(_Capture(key: key));
}

class _Capture extends StatefulWidget {
  const _Capture({super.key});
  @override
  State<_Capture> createState() => _CaptureState();
}

class _CaptureState extends State<_Capture> {
  final _privacy = PlatformCredentialOperationClient();
  late final _signer = VaultController(CustodyObservationNative());
  late final _service = RecordingUnifiedScanService(timed: false);
  late final _connections = ConnectionStateController(ConnectionFake());
  late final _app = AppController(
    _signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.iosKeychain.wireId,
    ),
    passphraseService: PassphraseFake(),
    accountDisplayNameStore: _Names(),
    accountAvatarStore: MemoryAvatarStore(),
    unifiedScanService: _service,
    unifiedCameraService: RequestCamera(),
  );
  Brightness _theme = Brightness.light;
  bool _reduced = false;
  bool _running = false;
  bool _busy = false;
  final _windows = <({String phase, int start, int end})>[];
  final _frames = <FrameTiming>[];

  @override
  void initState() {
    super.initState();
    // This public-only fixture paints before acknowledging the global cover.
    _privacy.privacyCovers.listen((cover) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_privacy.ready(cover));
      });
      WidgetsBinding.instance.scheduleFrame();
    });
    unawaited(_privacy.attach());
    SchedulerBinding.instance.addTimingsCallback(_timings);
    _connections.onLifecycle(AppLifecycleState.resumed);
    unawaited(_app.refreshInventory());
  }

  void _timings(List<FrameTiming> frames) {
    if (_running && _frames.length < 500) _frames.addAll(frames);
  }

  T? _widget<T extends Widget>([bool Function(T)? matches]) {
    T? result;
    void visit(Element element) {
      if (element.widget is T && (matches?.call(element.widget as T) ?? true)) {
        result = element.widget as T;
      }
      if (result == null) element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return result;
  }

  Future<Map<String, Object?>> run(Map<String, String> parameters) async {
    // Taken before the first await so concurrent requests cannot both start;
    // released even when a capture throws.
    if (_busy) return {'busy': true};
    _busy = true;
    try {
      switch (parameters['action']) {
        case 'presentKey':
          _widget<VaultButton>(
            (w) => w.identifier == VaultSemanticIds.actionScanRequest,
          )?.onPressed?.call();
          return {'stage': _app.stage.name};
        case 'unlock':
          _widget<Semantics>(
            (w) => w.properties.identifier == VaultSemanticIds.homeUnlock,
          )?.properties.onTap?.call();
          return {'stage': _app.stage.name};
        case 'cancel':
          await _widget<SharedScanPresentation>()!.onCancel();
          return {'stage': _app.stage.name};
        case 'swipe':
          final view = View.of(context);
          final size = view.physicalSize / view.devicePixelRatio;
          final start = Offset(size.width / 2, size.height * .65);
          GestureBinding.instance.handlePointerEvent(
            PointerDownEvent(pointer: 97, position: start),
          );
          for (var step = 1; step <= 8; step++) {
            await Future<void>.delayed(const Duration(milliseconds: 16));
            GestureBinding.instance.handlePointerEvent(
              PointerMoveEvent(
                pointer: 97,
                position: start - Offset(0, step * 35.0),
                delta: const Offset(0, -35),
              ),
            );
          }
          GestureBinding.instance.handlePointerEvent(
            PointerUpEvent(pointer: 97, position: start - const Offset(0, 280)),
          );
          return {'stage': _app.stage.name};
        case 'settings':
          _widget<Semantics>(
            (w) => w.properties.identifier == VaultSemanticIds.settingsEntry,
          )?.properties.onTap?.call();
          return {'stage': _app.stage.name};
        case 'state':
          return {'stage': _app.stage.name, 'section': _app.section.name};
        case 'reduced':
          setState(() => _reduced = parameters['enabled'] == 'true');
          return {'reduced': _reduced};
      }
      return await _capture(parameters);
    } finally {
      _running = false;
      _busy = false;
    }
  }

  Future<Map<String, Object?>> _capture(Map<String, String> parameters) async {
    setState(() {
      _theme = parameters['theme'] == 'dark'
          ? Brightness.dark
          : Brightness.light;
      _reduced = parameters['reduced'] == 'true';
    });
    await Future<void>.delayed(const Duration(milliseconds: 600));
    _windows.clear();
    _frames.clear();
    _running = true;
    final cycles = int.tryParse(parameters['cycles'] ?? '') ?? 1;
    for (var cycle = 0; cycle < cycles; cycle++) {
      final start = Timeline.now;
      await _app.openUnifiedScan();
      // Two display frames account for the route's initial static frame. Only
      // the first 220 ms of card motion are included in the timing window.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      _windows.add((phase: 'open-$cycle', start: start, end: Timeline.now));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final closeStart = Timeline.now;
      final presentation = _widget<SharedScanPresentation>();
      if (presentation == null) throw StateError('Scan card did not appear');
      await presentation.onCancel();
      _windows.add((
        phase: 'close-$cycle',
        start: closeStart,
        end: Timeline.now,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    _running = false;
    return {
      'presentationFixtureOnly': true,
      'nativeCamera': false,
      'theme': _theme.name,
      'reduced': _reduced,
      'buildMode': 'debug',
      'refreshRateHz': View.of(context).display.refreshRate,
      'devicePixelRatio': View.of(context).devicePixelRatio,
      'physicalSize': [
        View.of(context).physicalSize.width,
        View.of(context).physicalSize.height,
      ],
      'windows': [
        for (final window in _windows)
          {'phase': window.phase, 'startUs': window.start, 'endUs': window.end},
      ],
      'frames': [
        for (final timing in _frames)
          {
            'vsyncUs': timing.timestampInMicroseconds(FramePhase.vsyncStart),
            'buildUs': timing.buildDuration.inMicroseconds,
            'rasterUs': timing.rasterDuration.inMicroseconds,
            'totalUs': timing.totalSpan.inMicroseconds,
          },
      ],
      'stage': _app.stage.name,
    };
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: buildAppTheme(_theme).copyWith(platform: TargetPlatform.iOS),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: _reduced),
      child: child!,
    ),
    home: ProductShell(
      controller: _app,
      connectionState: _connections,
      cameraBuilder: (_, _) => const ColoredBox(color: Color(0xFF1B1F1F)),
    ),
  );

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_timings);
    _app.dispose();
    _privacy.dispose();
    _signer.dispose();
    _connections.dispose();
    unawaited(_service.dispose());
    super.dispose();
  }
}
