import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/app_version_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/uiux_round1_capture.dart';
import 'support/vault_icon_finders.dart';

const _enabled = bool.fromEnvironment('UIUX_ROUND5_CAPTURE');
const _filter = String.fromEnvironment('UIUX_ROUND5_MOTION_FILTER');
const _viewportFilter = String.fromEnvironment('UIUX_ROUND5_VIEWPORT_FILTER');
const _source = String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION');
const _views = <CaptureViewport>[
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
final _frames = <Map<String, Object?>>[];
var _network = 1, _epoch = 2;
var _networkCalls = 0;
Completer<Object?>? _pendingNetwork;

final class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

final class _DelayedQr implements QrAutoCloseService {
  _DelayedQr(this.enabled);
  bool enabled, cancelled = false;
  int revision = 1;
  int setCalls = 0;
  Completer<void>? pending;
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
    setCalls++;
    pending = Completer<void>();
    await pending!.future;
    if (!cancelled) {
      this.enabled = enabled;
      revision++;
    }
    return QrAutoCloseResult(
      await read(),
      cancelled ? QrAutoCloseOutcome.cancelled : QrAutoCloseOutcome.committed,
    );
  }

  @override
  Future<void> cancel(String id) async {}
}

Future<Object?> _platform(MethodCall call) async {
  if (call.method == 'appVersion') {
    return {
      'version': 1,
      'name': 'host baseline',
      'build': '94f6b92a',
      'supportedNetworkUpgrade': 'public upgrade',
    };
  }
  if (call.method == 'networkState') {
    return {'version': 1, 'network': _network, 'epoch': _epoch};
  }
  if (call.method == 'walletSelectionSession') {
    return {'version': 1, 'session': '0100000000000000'};
  }
  if (call.method == 'networkSwitch') {
    _networkCalls++;
    _pendingNetwork = Completer<Object?>();
    return _pendingNetwork!.future;
  }
  throw MissingPluginException('Unexpected host platform call: ${call.method}');
}

String? _color(Color? value) =>
    value?.toARGB32().toRadixString(16).padLeft(8, '0');
Map<String, Object?> _renderState(WidgetTester tester, AppController app) {
  final rows = <Map<String, Object?>>[];
  for (final element in find.byType(VaultListRow).evaluate()) {
    final row = element.widget as VaultListRow;
    final labels = find.descendant(
      of: find.byWidget(row),
      matching: find.byType(RichText),
    );
    final colors = <String?>[], opacities = <double>[];
    for (final e in labels.evaluate()) {
      colors.add(_color((e.widget as RichText).text.style?.color));
      var opacity = 1.0;
      e.visitAncestorElements((ancestor) {
        final render = ancestor.renderObject;
        if (render is RenderOpacity) opacity *= render.opacity;
        if (render is RenderAnimatedOpacity) opacity *= render.opacity.value;
        return true;
      });
      opacities.add(opacity);
    }
    rows.add({
      'label': row.label,
      'enabled': row.onTap != null,
      'renderedTextColors': colors,
      'ancestorOpacity': opacities,
    });
  }
  final switches = <Map<String, Object?>>[];
  for (final element in find.byType(VaultToggle).evaluate()) {
    final toggle = element.widget as VaultToggle;
    final control = find.byWidget(toggle);
    final thumb = tester.widget<Container>(
      find.descendant(
        of: control,
        matching: find.byKey(const ValueKey('settings-toggle-thumb')),
      ),
    );
    final track = tester.widget<DecoratedBox>(
      find.descendant(
        of: control,
        matching: find.byKey(const ValueKey('settings-toggle-track')),
      ),
    );
    final thumbStyle = thumb.decoration! as BoxDecoration;
    final trackStyle = track.decoration as BoxDecoration;
    switches.add({
      'value': toggle.value,
      'enabled': toggle.onChanged != null,
      'thumb': _color(thumbStyle.color),
      'track': _color(trackStyle.color),
      'outline': _color(trackStyle.border?.top.color),
    });
  }
  final back = findWidgetWithVaultIcon(IconButton, VaultGlyph.back);
  return {
    'appBusy': app.busy,
    'networkBusy': app.networkBusy,
    'qrChanging': app.qrAutoClose.changing,
    'network': signerNetworkState.name,
    'qrEnabled': app.qrAutoClose.enabled,
    'backEnabled': back.evaluate().isEmpty
        ? null
        : tester.widget<IconButton>(back.first).onPressed != null,
    'rows': rows,
    'switches': switches,
  };
}

void main() {
  WalletSelectionSession.observe('0100000000000000');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (!_enabled) {
    testWidgets(
      'round five controlled Settings motion capture',
      (_) async {},
      skip: true,
    );
    return;
  }
  setUpAll(() async {
    expect(
      RegExp(r'^[0-9a-f]{40}$').hasMatch(_source),
      isTrue,
      reason: 'Captures require an explicit immutable source revision.',
    );
    await loadCaptureFonts();
  });
  const cases = [
    'qr-enable-success',
    'qr-disable-success',
    'qr-disable-cancel',
    'network-testnet-success',
    'network-testnet-cancel',
    'network-mainnet-success',
    'network-mainnet-cancel',
  ];
  for (final viewport in _views) {
    if (_viewportFilter.isNotEmpty && viewport.name != _viewportFilter) {
      continue;
    }
    for (final scenario in cases) {
      if (_filter.isNotEmpty && !_filter.split(',').contains(scenario)) {
        continue;
      }
      testWidgets('captures $scenario ${viewport.name} at 16ms', (
        tester,
      ) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);
        _network = scenario.startsWith('network-mainnet') ? 2 : 1;
        _epoch++;
        _pendingNetwork = null;
        _networkCalls = 0;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          AppVersionService.channel,
          _platform,
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(
            AppVersionService.channel,
            null,
          ),
        );
        await verifyNativeSignerNetwork();
        final qr = _DelayedQr(scenario.startsWith('qr-disable'))
          ..cancelled = scenario.endsWith('-cancel');
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          qrAutoCloseService: qr,
          accountDisplayNameStore: _Names(),
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          initialStage: AppStage.shell,
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        await app.runCapabilityProbe();
        await app.refreshAccountName();
        app.selectSection(AppSection.settings);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: ProductShell(controller: app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final control = find.byKey(
          ValueKey(
            scenario.startsWith('qr-') ? 'qr-auto-close-switch' : 'network-row',
          ),
        );
        final toggle = scenario.startsWith('qr-')
            ? find.descendant(of: control, matching: find.byType(VaultToggle))
            : control;
        expect(toggle, findsOneWidget);
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        expect(app.busy, isFalse);
        final idleLabels = tester
            .widgetList<VaultListRow>(find.byType(VaultListRow))
            .map((row) => row.label)
            .toSet();
        final start = binding.clock.now();
        for (var frame = 0; frame <= 35; frame++) {
          if (frame == 1) {
            await tester.tap(toggle);
            if (!scenario.startsWith('qr-')) {
              await tester.pumpAndSettle();
              await tester.tap(
                find.byKey(
                  ValueKey(
                    kSignerNetwork == 'mainnet'
                        ? 'network-testnet-option'
                        : 'network-mainnet-option',
                  ),
                ),
              );
            }
          }
          if (frame == 11) {
            if (scenario.startsWith('qr-')) {
              expect(qr.pending, isNotNull);
              qr.pending!.complete();
            } else {
              expect(_pendingNetwork, isNotNull);
              if (scenario.endsWith('-cancel')) {
                _pendingNetwork!.completeError(
                  PlatformException(code: 'vault_cancelled'),
                );
              } else {
                _network = _network == 1 ? 2 : 1;
                _epoch++;
                _pendingNetwork!.complete({
                  'version': 1,
                  'network': _network,
                  'epoch': _epoch,
                });
              }
            }
          }
          if (frame > 0) await tester.pump(const Duration(milliseconds: 16));
          if (frame >= 1 && frame <= 10) {
            expect(app.busy, isTrue);
            expect(
              tester
                  .widget<IconButton>(
                    findWidgetWithVaultIcon(IconButton, VaultGlyph.back).first,
                  )
                  .onPressed,
              isNull,
            );
            final rows = tester.widgetList<VaultListRow>(
              find.byType(VaultListRow),
            );
            expect(
              rows.map((row) => row.label).toSet(),
              containsAll(idleLabels),
            );
            for (final row in rows) {
              if (row.showChevron == true && row.onTap == null) {
                final data = tester
                    .getSemantics(find.byWidget(row))
                    .getSemanticsData();
                expect(data.flagsCollection.isEnabled, Tristate.isFalse);
                expect(data.hasAction(SemanticsAction.tap), isFalse);
              }
            }
            if (frame == 2) {
              // Repeated input must be rejected by the rendered controls, not
              // an enabled callback that silently returns on controller busy.
              await tester.tap(toggle, warnIfMissed: false);
              await tester.tap(
                vaultControl(VaultSemanticIds.actionBack),
                warnIfMissed: false,
              );
              expect(app.section, AppSection.settings);
              expect(qr.setCalls, scenario.startsWith('qr-') ? 1 : 0);
              expect(_networkCalls, scenario.startsWith('qr-') ? 0 : 1);
            }
          }
          final stem = 'r5-$scenario-f${frame.toString().padLeft(3, '0')}';
          final evidence = <String, Object?>{
            'productSource': _source,
            'controlledServiceDelayMs': 160,
            'frame': frame,
            'elapsedPumpMs': binding.clock
                .now()
                .difference(start)
                .inMilliseconds,
            'operationStarted': frame >= 1,
            'replyReleased': frame >= 11,
            'renderState': _renderState(tester, app),
            'animationsEnabled': true,
            'authenticationExecuted': false,
            'cameraExecuted': false,
            'OSCredentialPrompt': 'not represented by host Flutter capture',
          };
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: stem,
            viewport: viewport,
            primaryControls: const [],
            devicePixelRatio: 3,
            evidence: evidence,
          );
          _frames.add({
            'scenario': scenario,
            'viewport': viewport.name,
            'frame': frame,
            'time_ms': binding.clock.now().difference(start).inMilliseconds,
            'file': '$stem-${viewport.name}.png',
            ...evidence,
          });
        }
        expect(app.busy, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      });
    }
  }
  tearDownAll(() {
    final out = Directory(
      const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY'),
    )..createSync(recursive: true);
    File('${out.path}/frames.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({
        'schema': 'vizor-vault.motion-frames.v1',
        'production_revision': _source,
        'synthetic_only': true,
        'cadence_ms': 16,
        'frames': _frames,
        'missing_native': ['OS credential prompts', 'native platform camera pixels', 'physical motion/frame timing'],
      })}\n',
    );
  });
}
