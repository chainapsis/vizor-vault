import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/native/secret_route_contract.dart';

import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';

const _codec = StandardMethodCodec();
const _capture = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
const _scenarios = [
  (name: 'unlock-pin', flow: 'unlock', purpose: 'unlock', method: 'pin'),
  (
    name: 'unlock-password',
    flow: 'unlock',
    purpose: 'unlock',
    method: 'password',
  ),
  (
    name: 'setup-create-pin',
    flow: 'setupCreate',
    purpose: 'set',
    method: 'pin',
  ),
  (
    name: 'setup-create-confirm-pin',
    flow: 'setupCreate',
    purpose: 'confirm',
    method: 'pin',
  ),
  (
    name: 'setup-create-password',
    flow: 'setupCreate',
    purpose: 'set',
    method: 'password',
  ),
  (
    name: 'setup-restore-pin',
    flow: 'setupRestore',
    purpose: 'set',
    method: 'pin',
  ),
  (
    name: 'setup-restore-confirm-pin',
    flow: 'setupRestore',
    purpose: 'confirm',
    method: 'pin',
  ),
  (
    name: 'setup-restore-password',
    flow: 'setupRestore',
    purpose: 'set',
    method: 'password',
  ),
  (
    name: 'change-current-pin',
    flow: 'change',
    purpose: 'current',
    method: 'pin',
  ),
  (
    name: 'change-current-password',
    flow: 'change',
    purpose: 'current',
    method: 'password',
  ),
  (name: 'change-set-pin', flow: 'change', purpose: 'set', method: 'pin'),
  (
    name: 'change-confirm-pin',
    flow: 'change',
    purpose: 'confirm',
    method: 'pin',
  ),
  (
    name: 'change-set-password',
    flow: 'change',
    purpose: 'set',
    method: 'password',
  ),
  (name: 'signing-pin', flow: 'signing', purpose: 'authorize', method: 'pin'),
  (
    name: 'signing-password',
    flow: 'signing',
    purpose: 'authorize',
    method: 'password',
  ),
  (name: 'phrase-pin', flow: 'phrase', purpose: 'authorize', method: 'pin'),
  (
    name: 'phrase-password',
    flow: 'phrase',
    purpose: 'authorize',
    method: 'password',
  ),
  (name: 'account-pin', flow: 'account', purpose: 'authorize', method: 'pin'),
  (
    name: 'account-password',
    flow: 'account',
    purpose: 'authorize',
    method: 'password',
  ),
  (name: 'removal-pin', flow: 'removal', purpose: 'delete', method: 'pin'),
  (
    name: 'removal-password',
    flow: 'removal',
    purpose: 'delete',
    method: 'password',
  ),
  (
    name: 'biometric-removal-pin',
    flow: 'biometricRemoval',
    purpose: 'authorize',
    method: 'pin',
  ),
  (
    name: 'biometric-removal-password',
    flow: 'biometricRemoval',
    purpose: 'authorize',
    method: 'password',
  ),
  (
    name: 'signing-policy-pin',
    flow: 'signingPolicy',
    purpose: 'authorize',
    method: 'pin',
  ),
  (
    name: 'signing-policy-password',
    flow: 'signingPolicy',
    purpose: 'authorize',
    method: 'password',
  ),
];
Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

Future<Object?> _native(
  WidgetTester tester,
  String channel,
  String method,
  Map<String, Object?> value,
) {
  final result = Completer<Object?>();
  unawaited(
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel,
      _codec.encodeMethodCall(MethodCall(method, value)),
      (reply) =>
          result.complete(reply == null ? null : _codec.decodeEnvelope(reply)),
    ),
  );
  return result.future;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final brightness in Brightness.values) {
      for (final scenario in _scenarios) {
        testWidgets(
          '${platform.name} ${brightness.name} ${scenario.name} actual global form',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            final viewport = (
              name: '${platform.name}-393-${brightness.name}',
              size: const Size(393, 852),
              textScale: 1.0,
              brightness: brightness,
            );
            configureCaptureViewport(tester, viewport, safeArea: true);
            await binding.setSurfaceSize(viewport.size);
            addTearDown(() => binding.setSurfaceSize(null));
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            final messenger = binding.defaultBinaryMessenger;
            messenger.setMockMessageHandler(
              secretRouteChannelName,
              (_) async =>
                  _codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0])),
            );
            const shared = MethodChannel('com.keplr.vizor.vault/native');
            messenger.setMockMethodCallHandler(
              shared,
              (call) async => call.method == 'attachPublicPresentationClient'
                  ? {'version': 2, 'attached': true}
                  : null,
            );
            final signer = VaultController(CustodyObservationNative());
            addTearDown(() async {
              await tester.pumpWidget(const SizedBox.shrink());
              await _paint(tester);
              signer.dispose();
              messenger.setMockMessageHandler(secretRouteChannelName, null);
              messenger.setMockMethodCallHandler(shared, null);
            });
            final boundary = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: VaultApp(
                  controller: signer,
                  vaultService: MemoryVaultService(),
                  passphraseService: PassphraseFake(),
                  connectionStateService: ConnectionFake(),
                ),
              ),
            );
            await _paint(tester);
            final identity = {
              'version': 1,
              'id': 1,
              'generation': 1,
              'revision': 1,
            };
            final presented = _native(
              tester,
              secretRouteChannelName,
              'presentCredential',
              {
                ...identity,
                'flow': scenario.flow,
                'purpose': scenario.purpose,
                'method': scenario.method,
                'actions': scenario.flow == 'unlock'
                    ? [
                        scenario.method == 'pin'
                            ? 'switchToPassword'
                            : 'switchToPin',
                      ]
                    : ['back'],
                'feedback': 'none',
                'remainingMs': 0,
                'vault':
                    [
                      'unlock',
                      'setupCreate',
                      'setupRestore',
                      'signing',
                    ].contains(scenario.flow)
                    ? null
                    : {'name': 'Public fixture vault', 'number': 1},
                'signing': scenario.flow == 'signing'
                    ? {'kind': 'amount', 'display': '1.25 ZEC'}
                    : null,
              },
            );
            await _paint(tester);
            expect((await presented as Map)['rendered'], isTrue);
            expect(
              (await _native(
                tester,
                secretRouteChannelName,
                'activateCredential',
                identity,
              ) as Map)['accepted'],
              isTrue,
            );
            await _paint(tester);
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: scenario.name,
              viewport: viewport,
              primaryControls: const [],
              evidence: const {
                'scope': 'Actual VaultApp global form via synthetic native channel events; empty inputs only; host render, not native/OS protection acceptance',
              },
            );
          },
          skip: _capture.isEmpty,
        );
      }
    }
  }
}
