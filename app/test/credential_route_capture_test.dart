import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/native/secret_route_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';

import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';

const _codec = StandardMethodCodec();
const _capture = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
const _scenarios = [
  (name: 'public-waiting', flow: 'unlock', purpose: 'unlock', method: 'pin'),
  (
    name: 'public-lock-failure',
    flow: 'unlock',
    purpose: 'unlock',
    method: 'pin',
  ),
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
      for (final layout in [
        (name: '393', size: const Size(393, 852), scale: 1.0, keyboard: 0.0),
        (
          name: '375-short',
          size: const Size(375, 640),
          scale: 1.0,
          keyboard: 0.0,
        ),
        (
          name: '320-200',
          size: const Size(320, 740),
          scale: 2.0,
          keyboard: 0.0,
        ),
        (
          name: '375-keyboard',
          size: const Size(375, 812),
          scale: 1.0,
          keyboard: 300.0,
        ),
      ]) {
        for (final variant in [
          'none',
          'confirmationMismatch',
          'mismatch',
          'duplicate',
          'delayed',
          'delayedCancel',
          'checking',
          'invalidFormat',
        ]) {
          if (variant != 'none' && layout.name != '393') continue;
          for (final scenario in _scenarios) {
            if (variant != 'none') {
              final allowed = switch (variant) {
                'confirmationMismatch' => const {
                  'setup-create-confirm-pin',
                  'setup-create-password',
                },
                'duplicate' => const {
                  'setup-create-pin',
                  'setup-create-password',
                },
                'delayed' => const {
                  'unlock-pin',
                  'unlock-password',
                  'change-current-pin',
                  'change-current-password',
                },
                'delayedCancel' => const {'signing-pin', 'signing-password'},
                'invalidFormat' => const {'unlock-password'},
                _ => const {'unlock-pin', 'unlock-password'},
              };
              if (!allowed.contains(scenario.name)) continue;
            }
            if (layout.name != '393' &&
                !const {
                  'unlock-pin',
                  'setup-create-password',
                  'signing-pin',
                  'signing-password',
                  'removal-pin',
                }.contains(scenario.name)) {
              continue;
            }
            if (layout.keyboard > 0 && scenario.method != 'password') continue;
            testWidgets(
              '${platform.name} ${brightness.name} ${scenario.name} ${layout.name} $variant actual global form',
              (tester) async {
                final feedback = switch (variant) {
                  'delayedCancel' => 'delayed',
                  'invalidFormat' => 'none',
                  _ => variant,
                };
                final shadowsWereDisabled = debugDisableShadows;
                debugDisableShadows = false;
                addTearDown(() => debugDisableShadows = shadowsWereDisabled);
                debugDefaultTargetPlatformOverride = platform;
                addTearDown(() => debugDefaultTargetPlatformOverride = null);
                final viewport = (
                  name: '${platform.name}-${layout.name}-${brightness.name}',
                  size: layout.size,
                  textScale: layout.scale,
                  brightness: brightness,
                );
                configureCaptureViewport(tester, viewport, safeArea: true);
                if (layout.keyboard > 0) {
                  tester.view.viewInsets = FakeViewPadding(
                    bottom: layout.keyboard,
                  );
                  tester.view.padding = const FakeViewPadding(top: 47);
                  addTearDown(tester.view.resetViewInsets);
                }
                await binding.setSurfaceSize(viewport.size);
                addTearDown(() => binding.setSurfaceSize(null));
                binding.handleAppLifecycleStateChanged(
                  AppLifecycleState.resumed,
                );
                final messenger = binding.defaultBinaryMessenger;
                messenger.setMockMessageHandler(
                  secretRouteChannelName,
                  (_) async =>
                      _codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0])),
                );
                const shared = MethodChannel('com.keplr.vizor.vault/native');
                messenger.setMockMethodCallHandler(
                  shared,
                  (call) async =>
                      call.method == 'attachPublicPresentationClient'
                      ? {'version': 2, 'attached': true}
                      : null,
                );
                final signer = VaultController(CustodyObservationNative());
                final entry = Completer<VaultEntryResult>();
                final isPublic = scenario.name.startsWith('public-');
                final vault = isPublic
                    ? (MemoryVaultService(
                        state: VaultState.locked,
                        profile: 'android-strongbox',
                      )..onEntry = () => entry.future)
                    : MemoryVaultService();
                addTearDown(() async {
                  await tester.pumpWidget(const SizedBox.shrink());
                  if (isPublic && !entry.isCompleted) {
                    entry.complete(const VaultEntryCancelled());
                  }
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
                      vaultService: vault,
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
                    'actions': variant == 'delayedCancel'
                        ? ['cancel']
                        : scenario.flow == 'unlock'
                        ? [
                            scenario.method == 'pin'
                                ? 'switchToPassword'
                                : 'switchToPin',
                          ]
                        : ['back'],
                    'feedback': variant == 'checking' ? 'none' : feedback,
                    'remainingMs': feedback == 'delayed' ? 60000 : 0,
                    'vault':
                        [
                          'unlock',
                          'setupCreate',
                          'setupRestore',
                          'signing',
                        ].contains(scenario.flow)
                        ? null
                        : {
                            'name': layout.name == '393'
                                ? 'Public fixture vault'
                                : 'Public fixture vault with a long name',
                            'number': 1,
                          },
                    'signing': scenario.flow == 'signing'
                        ? {
                            'kind': 'amount',
                            'display': layout.name == '393'
                                ? '1.25 ZEC'
                                : '20999999.12345678 ZEC',
                          }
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
                  feedback != 'delayed',
                );
                await _paint(tester);
                if (variant == 'invalidFormat') {
                  tester.testTextInput.enterText('12345678');
                  await _paint(tester);
                  expect(
                    tester
                        .widget<VaultButton>(
                          find.descendant(
                            of: find.byType(CredentialRouteForm),
                            matching: find.byType(VaultButton),
                          ),
                        )
                        .onPressed,
                    isNull,
                  );
                }
                if (variant == 'checking') {
                  if (scenario.method == 'pin') {
                    for (var i = 0; i < 6; i++) {
                      tester
                          .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                          .onDigit(2);
                    }
                  } else {
                    tester.testTextInput.enterText('PublicFixture1!');
                    await tester.pump();
                    await tester.testTextInput.receiveAction(
                      TextInputAction.done,
                    );
                  }
                  await _paint(tester);
                }
                if (isPublic) {
                  final hidden = _native(
                    tester,
                    secretRouteChannelName,
                    'concealCredential',
                    {...identity, 'revision': 2, 'reason': 'completed'},
                  );
                  await _paint(tester);
                  expect((await hidden as Map)['rendered'], isTrue);
                  final shown = _native(
                    tester,
                    'com.keplr.vizor.vault/native',
                    'walletEntryPresentation',
                    {
                      'version': 2,
                      'epoch': 1,
                      'revision': 1,
                      'surface': scenario.name == 'public-waiting'
                          ? 'waiting'
                          : 'lockFailure',
                    },
                  );
                  await _paint(tester);
                  expect((await shown as Map)['rendered'], isTrue);
                  final released = _native(
                    tester,
                    secretRouteChannelName,
                    'releaseCredential',
                    {...identity, 'revision': 2},
                  );
                  await _paint(tester);
                  expect((await released as Map)['rendered'], isTrue);
                }
                await captureDesignSurface(
                  tester,
                  boundaryKey: boundary,
                  scenario: variant == 'none'
                      ? scenario.name
                      : '${scenario.name}-$variant',
                  viewport: viewport,
                  primaryControls: const [],
                  evidence: {
                    'simulatedKeyboardInset': layout.keyboard,
                    'inputPresentation': variant == 'invalidFormat'
                        ? 'masked public invalid-format fixture'
                        : 'empty or fixed post-submission checking chrome',
                    'nativeFrameState': feedback,
                    'navigationVariant': variant == 'delayedCancel'
                        ? 'advertised cancel'
                        : 'default',
                    'shadowRendering': 'enabled (debugDisableShadows=false)',
                    'scope': 'Actual VaultApp global form via synthetic native channel events; empty input or checking chrome after synthetic submission; host render, not native/OS protection acceptance',
                  },
                );
                if (layout.name == '320-200' &&
                    (scenario.flow == 'signing' ||
                        scenario.name == 'setup-create-password')) {
                  final horizontal = find.descendant(
                    of: find.byType(
                      scenario.flow == 'signing'
                          ? CredentialSigningHeading
                          : CredentialTitle,
                    ),
                    matching: find.byWidgetPredicate(
                      (widget) =>
                          widget is SingleChildScrollView &&
                          widget.scrollDirection == Axis.horizontal,
                    ),
                  );
                  if (scenario.flow == 'signing') {
                    expect(horizontal, findsOneWidget);
                  }
                  for (
                    var index = 0;
                    index < horizontal.evaluate().length;
                    index++
                  ) {
                    final line = horizontal.at(index);
                    await tester.ensureVisible(line);
                    await _paint(tester);
                    await tester.drag(line, const Offset(-2000, 0));
                    await tester.pumpAndSettle();
                    final position = tester
                        .state<ScrollableState>(
                          find.descendant(
                            of: line,
                            matching: find.byType(Scrollable),
                          ),
                        )
                        .position;
                    expect(position.maxScrollExtent, greaterThan(0));
                    expect(position.pixels, position.maxScrollExtent);
                    await captureDesignSurface(
                      tester,
                      boundaryKey: boundary,
                      scenario: '${scenario.name}-heading-end-$index',
                      viewport: viewport,
                      primaryControls: const [],
                      evidence: {
                        'shadowRendering':
                            'enabled (debugDisableShadows=false)',
                        'headingScroll': 'driven to trailing edge; full native display unchanged',
                        'scope': 'Actual global form with synthetic public metadata; host render, not native/OS protection acceptance',
                      },
                    );
                    position.jumpTo(0);
                    await tester.pumpAndSettle();
                  }
                }
                if (layout.name != '393') {
                  if (scenario.method == 'pin') {
                    await tester.ensureVisible(find.byType(VaultPinKeypad));
                    await _paint(tester);
                    final keys = tester.getRect(find.byType(VaultPinKeypad));
                    expect(keys.top, greaterThanOrEqualTo(99));
                    expect(
                      keys.bottom,
                      lessThanOrEqualTo(layout.size.height - 34),
                    );
                  } else {
                    final last = find.byType(VaultSecretTextField).last;
                    tester
                        .widget<VaultSecretTextField>(last)
                        .focusNode!
                        .requestFocus();
                    await _paint(tester);
                    await tester.ensureVisible(last);
                    await _paint(tester);
                    final field = tester.getRect(last);
                    final action = tester.getRect(
                      find.descendant(
                        of: find.byType(CredentialRouteForm),
                        matching: find.byType(VaultButton),
                      ),
                    );
                    expect(field.bottom, lessThanOrEqualTo(action.top));
                    expect(
                      action.bottom,
                      lessThanOrEqualTo(layout.size.height - layout.keyboard),
                    );
                  }
                  await captureDesignSurface(
                    tester,
                    boundaryKey: boundary,
                    scenario: '${scenario.name}-controls',
                    viewport: viewport,
                    primaryControls: const [],
                    evidence: {
                      'simulatedKeyboardInset': layout.keyboard,
                      'shadowRendering': 'enabled (debugDisableShadows=false)',
                      'scope': 'Actual global form after driving its scroll/focus; reachable controls asserted; synthetic host layout, not OS keyboard/protection acceptance',
                    },
                  );
                }
              },
              skip: _capture.isEmpty,
            );
          }
        }
      }
    }
  }
}
