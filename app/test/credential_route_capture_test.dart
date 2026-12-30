import 'package:vizor_vault/features/settings/state/pin_shuffle_controller.dart';

import 'dart:async';

import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';

import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';

import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'support/credential_operation_actor.dart';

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
  (name: 'account-pin', flow: 'account', purpose: 'authorize', method: 'pin'),
  (
    name: 'testnet-pin',
    flow: 'networkSwitch',
    purpose: 'authorize',
    method: 'pin',
  ),
  (
    name: 'testnet-password',
    flow: 'networkSwitch',
    purpose: 'authorize',
    method: 'password',
  ),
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
        (name: 'duo', size: const Size(900, 700), scale: 1.0, keyboard: 0.0),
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
          name: '320-200-wide',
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
          'faceIDUnavailable',
          'touchIDUnavailable',
          'biometricsUnavailable',
          'biometricsLockedOut',
        ]) {
          if (variant != 'none' && layout.name != '393') continue;
          for (final scenario in _scenarios) {
            if (layout.name == '320-200-wide' &&
                scenario.name != 'removal-pin') {
              continue;
            }
            if (layout.name == 'duo' && scenario.method != 'password') continue;
            if (variant != 'none') {
              final allowed = switch (variant) {
                'confirmationMismatch' => const {
                  'setup-create-pin',
                  'setup-restore-pin',
                  'change-set-pin',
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
                layout.name != 'duo' &&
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
                final native = CredentialOperationActor();
                native.onSubmit = (_, _) => Completer<CredentialStep>().future;
                final flow = CredentialFlow.values.byName(scenario.flow);
                const keyboard = bool.fromEnvironment(
                  'VAULT_CAPTURE_PASSWORD_KEYBOARD',
                );
                final pref = VaultKeyboardPreference();
                addTearDown(pref.dispose);
                if (keyboard) {
                  tester.binding.defaultBinaryMessenger
                      .setMockMethodCallHandler(
                        PlatformAppAppearanceClient.channel,
                        (call) async => {'version': 1, 'enabled': true},
                      );
                  await pref.load();
                }
                final vaultName = layout.name == '320-200-wide'
                    ? 'W' * 20
                    : 'Public fixture vault';
                final controller = CredentialRouteController(
                  native,
                  vaultKeyboard: keyboard ? () => pref : null,
                  contextFor: (_) => CredentialContext(
                    flow,
                    signing: flow == CredentialFlow.signing
                        ? CredentialSigningHeader.amount(
                            layout.name == '393' || layout.name == 'duo'
                                ? '1.25 ZEC'
                                : '20999999.12345678 ZEC',
                          )
                        : null,
                    vault:
                        [
                          'unlock',
                          'setupCreate',
                          'setupRestore',
                          'signing',
                        ].contains(scenario.flow)
                        ? null
                        : CredentialVaultLabel(vaultName, 1),
                  ),
                );
                addTearDown(() async {
                  await tester.pumpWidget(const SizedBox.shrink());
                  controller.dispose();
                  await _paint(tester);
                  await native.dispose();
                });
                final isPublic = scenario.name.startsWith('public-');
                final boundary = GlobalKey();
                final preference = PinShuffleController()
                  ..enabled = const bool.fromEnvironment(
                    'VAULT_CAPTURE_SHUFFLE',
                  );
                addTearDown(preference.dispose);
                await tester.pumpWidget(
                  MaterialApp(
                    theme: buildAppTheme(brightness),
                    builder: (context, child) => RepaintBoundary(
                      key: boundary,
                      child: PinShuffleScope(
                        controller: preference,
                        child: VaultKeyboardToolbar(
                          child: CredentialRoutePresenter(
                            credentials: controller,
                            child: child!,
                          ),
                        ),
                      ),
                    ),
                    home: isPublic
                        ? WalletEntryPublicScreen(
                            state: scenario.name == 'public-waiting'
                                ? WalletEntryPublicState.waiting
                                : WalletEntryPublicState.lockFailure,
                          )
                        : const Scaffold(body: SizedBox.expand()),
                  ),
                );
                if (!isPublic) {
                  unawaited(
                    controller.run(
                      '1'.padLeft(64, '0'),
                      flow,
                      () async => native.need(
                        '1'.padLeft(64, '0'),
                        purpose: CredentialPurpose.values.byName(
                          scenario.purpose,
                        ),
                        method: CredentialMethod.values.byName(scenario.method),
                        delay: feedback == 'delayed' ? 60000 : 0,
                        feedback:
                            ['none', 'delayed', 'checking'].contains(feedback)
                            ? CredentialFeedback.none
                            : CredentialFeedback.values.byName(feedback),
                      ),
                    ),
                  );
                }
                await _paint(tester);
                if (variant == 'confirmationMismatch') {
                  expect(find.text('Set a PIN'), findsOneWidget);
                  expect(
                    find.text('PINs didn’t match. Try again.'),
                    findsOneWidget,
                  );
                }
                if (flow == CredentialFlow.removal) {
                  expect(vaultName.characters.length, 20);
                  expect(
                    find.text('This removes $vaultName from this phone.'),
                    findsOneWidget,
                  );
                }
                if (flow == CredentialFlow.networkSwitch) {
                  expect(
                    find.text('To turn on Testnet for Public fixture vault.'),
                    findsOneWidget,
                  );
                }
                if (keyboard &&
                    scenario.method == 'password' &&
                    variant == 'none') {
                  expect(tester.testTextInput.hasAnyClients, isFalse);
                  final panel = find.byType(VaultKeyboard);
                  expect(panel, findsOneWidget);
                  if (layout.name == 'duo') {
                    expect(
                      tester.getRect(panel).left,
                      greaterThan(
                        tester
                            .getRect(find.byType(VaultSecretTextField).first)
                            .right,
                      ),
                    );
                  }
                }
                if (variant == 'invalidFormat') {
                  if (keyboard) {
                    final keys = tester.widget<VaultKeyboard>(
                      find.byType(VaultKeyboard),
                    );
                    '12345678'.codeUnits.forEach(keys.onKey);
                  } else {
                    tester.testTextInput.enterText('12345678');
                  }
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
                    if (keyboard) {
                      final keys = tester.widget<VaultKeyboard>(
                        find.byType(VaultKeyboard),
                      );
                      'PublicFixture1!'.codeUnits.forEach(keys.onKey);
                      await tester.pump();
                      await tester.tap(find.byType(VaultButton));
                    } else {
                      tester.testTextInput.enterText('PublicFixture1!');
                      await tester.pump();
                      await tester.testTextInput.receiveAction(
                        TextInputAction.done,
                      );
                    }
                  }
                  await _paint(tester);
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
                    'localFormFeedback': feedback,
                    'navigationVariant': 'local route action',
                    'shadowRendering': 'enabled (debugDisableShadows=false)',
                    'scope': 'Actual shared credential form driven by synthetic operation steps; empty input or checking chrome after synthetic submission; host render, not native/OS protection acceptance',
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
              skip: _capture.isEmpty && variant != 'confirmationMismatch',
            );
          }
        }
      }
    }
  }
}
