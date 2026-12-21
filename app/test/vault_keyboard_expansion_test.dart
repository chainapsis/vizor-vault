import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show showVaultDetailsSheet;
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_input_client.dart';
import 'package:vizor_vault/features/setup/screens/recovery_input_screen.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_account_contract.dart';
import 'package:vizor_vault/features/wallet/screens/passphrase_account_screen.dart';
import 'package:vizor_vault/features/wallet/state/passphrase_account_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard_presence.dart';

import 'setup_flow_controller_test.dart'
    show ControlledSetupClient, nextMicrotasks;
import 'support/credential_operation_actor.dart';
import 'support/vault_semantic_finders.dart';

Finder _kbKey(String id) =>
    vaultControl('${VaultSemanticIds.vaultKeyboard}.$id');

class _RecordingPassphraseClient implements PassphraseAccountInputClient {
  String? submittedFirst;
  String? submittedSecond;
  final terminal = Completer<bool>();

  @override
  Future<PassphraseAccountInput> begin(String id) async =>
      PassphraseAccountInput(
        CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!,
        PassphraseAccountFeedback.none,
      );

  @override
  Future<PassphraseAccountInput?> submit(
    String id,
    CredentialToken token,
    PassphraseAccountPayload payload,
  ) async {
    final bytes = token.take();
    bytes.fillRange(0, bytes.length, 0);
    payload.encodeOnce((first, second) {
      submittedFirst = utf8.decode(first);
      if (second != null) submittedSecond = utf8.decode(second);
      return ByteData(1);
    });
    return null;
  }

  @override
  Future<bool> awaitOpened(String id) => terminal.future;

  @override
  Future<void> cancelInput(String id) async {}
}

class _StubRecoveryInputClient implements RecoveryInputClient {
  @override
  Future<CredentialToken> begin(RecoveryInputBinding binding) async =>
      CredentialToken.parse(Uint8List(32)..fillRange(0, 32, 7))!;

  @override
  Future<RecoveryInputSubmit> submit(
    RecoveryInputBinding binding,
    CredentialToken token,
    RecoveryWordsPayload payload,
  ) async => RecoveryInputSubmit.accepted;

  @override
  Future<void> cancel(RecoveryInputBinding binding) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VaultKeyboardMotion native platform curves', () {
    testWidgets(
      'iOS critically damped spring reaches ~79% at 160ms with 0 overshoot and settles under 600ms',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final presence = VaultKeyboardPresence(tester);
        final owner = Object();
        presence.show(
          owner,
          VaultKeyboardClient(
            onKey: (_) {},
            onDelete: () {},
            onSystemKeyboard: () {},
          ),
          move: true,
        );
        expect(presence.position.value, 0.0);
        await tester.pump();
        var maxObserved = 0.0;
        double? valueAt160ms;
        for (var elapsed = 16; elapsed <= 600; elapsed += 16) {
          await tester.pump(const Duration(milliseconds: 16));
          final v = presence.position.value;
          if (v > maxObserved) maxObserved = v;
          if (elapsed == 160) valueAt160ms = v;
        }
        expect(
          valueAt160ms,
          inInclusiveRange(0.72, 0.86),
          reason: 'Critically damped k=330 spring reaches ~79% around 160ms',
        );
        expect(maxObserved, lessThanOrEqualTo(1.0), reason: 'Zero overshoot');
        expect(
          presence.position.value,
          closeTo(1.0, 1e-3),
          reason: 'Settles smoothly well under 600ms (never overdamped 3.4s)',
        );

        // Retarget mid-flight: close, then reverse back to open smoothly.
        presence.hide(owner, move: true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final midClose = presence.position.value;
        expect(midClose, inExclusiveRange(0.1, 0.95));
        presence.show(
          owner,
          VaultKeyboardClient(
            onKey: (_) {},
            onDelete: () {},
            onSystemKeyboard: () {},
          ),
          move: true,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(presence.position.value, closeTo(1.0, 1e-3));
        presence.dispose();
      },
    );

    testWidgets(
      'Android uses 250ms M3 WindowInsetsAnimation curve Cubic(0.05, 0.7, 0.1, 1.0)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final presence = VaultKeyboardPresence(tester);
        final owner = Object();
        presence.show(
          owner,
          VaultKeyboardClient(
            onKey: (_) {},
            onDelete: () {},
            onSystemKeyboard: () {},
          ),
          move: true,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        // Cubic(0.05, 0.7, 0.1, 1.0) at t=0.4 is ~0.88 (crisp M3 launch).
        expect(presence.position.value, greaterThan(0.80));
        expect(presence.position.value, lessThan(1.0));
        await tester.pump(const Duration(milliseconds: 150));
        expect(presence.position.value, closeTo(1.0, 1e-3));
        presence.dispose();
      },
    );

    testWidgets(
      'Reduce Motion jumps immediately and settle() halts active spring immediately',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final presence = VaultKeyboardPresence(tester);
        final owner = Object();
        // Reduce Motion (move: false) jumps in 0ms.
        presence.show(
          owner,
          VaultKeyboardClient(
            onKey: (_) {},
            onDelete: () {},
            onSystemKeyboard: () {},
          ),
          move: false,
        );
        expect(presence.position.value, 1.0);

        // Start animated close, then settle() immediately (privacy cover / lock).
        presence.hide(owner, move: true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 48));
        expect(presence.position.value, greaterThan(0.0));
        presence.settle();
        expect(presence.position.value, 0.0);
        expect(presence.closing, isFalse);
        presence.dispose();
      },
    );
  });

  group('VaultKeyboard modes & Passphrase Account', () {
    testWidgets(
      'Password mode omits Space key while Passphrase mode exposes Space key',
      (tester) async {
        int? typed;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SizedBox(
              width: 390,
              height: VaultKeyboard.height(390, 1),
              child: VaultKeyboard(
                mode: VaultKeyboardMode.full,
                allowSpace: false,
                onKey: (code) => typed = code,
                onDelete: () {},
                onSystemKeyboard: () {},
              ),
            ),
          ),
        );
        expect(_kbKey('key.32'), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SizedBox(
              width: 390,
              height: VaultKeyboard.height(390, 1),
              child: VaultKeyboard(
                mode: VaultKeyboardMode.full,
                allowSpace: true,
                onKey: (code) => typed = code,
                onDelete: () {},
                onSystemKeyboard: () {},
              ),
            ),
          ),
        );
        expect(_kbKey('key.32'), findsOneWidget);
        await tester.tap(_kbKey('key.32'));
        await tester.pump();
        expect(typed, 0x20);
      },
    );

    testWidgets(
      'PassphraseAccountScreen types spaces with VaultKeyboard, submits, and escapes to system keyboard clearing both fields',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final client = _RecordingPassphraseClient();
        final route = PassphraseAccountRouteController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.terminal.isCompleted) client.terminal.complete(false);
          pref.dispose();
          route.dispose();
        });

        unawaited(route.run('op-passphrase', client));
        route.admit();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: PassphraseAccountScreen(controller: route),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VaultKeyboard), findsOneWidget);
        expect(_kbKey('key.32'), findsOneWidget);
        expect(tester.testTextInput.hasAnyClients, isFalse);

        // Type 'a b' into Passphrase field.
        await tester.tap(_kbKey('key.97'));
        await tester.pump();
        await tester.tap(_kbKey('key.32'));
        await tester.pump();
        await tester.tap(_kbKey('key.98'));
        await tester.pump();

        // Tap Confirm passphrase field and type 'a b'.
        await tester.tap(vaultControl('vault.passphraseAccount.confirmation'));
        await tester.pump();
        await tester.tap(_kbKey('key.97'));
        await tester.pump();
        await tester.tap(_kbKey('key.32'));
        await tester.pump();
        await tester.tap(_kbKey('key.98'));
        await tester.pump();

        // Submit and verify 'a b' reached native payload.
        await tester.tap(vaultControl('vault.passphraseAccount.submit'));
        await tester.pumpAndSettle();
        expect(client.submittedFirst, 'a b');
        expect(client.submittedSecond, 'a b');
      },
    );

    testWidgets(
      'PassphraseAccountScreen System keyboard 1-tap clears both fields and opens system IME',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final client = _RecordingPassphraseClient();
        final route = PassphraseAccountRouteController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.terminal.isCompleted) client.terminal.complete(false);
          pref.dispose();
          route.dispose();
        });

        unawaited(route.run('op-passphrase-sys', client));
        route.admit();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: PassphraseAccountScreen(controller: route),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(_kbKey('key.97'));
        await tester.pump();
        await tester.tap(vaultControl('vault.passphraseAccount.confirmation'));
        await tester.pump();
        await tester.tap(_kbKey('key.97'));
        await tester.pump();

        // Switch to system keyboard -> clears both fields, hides VaultKeyboard,
        // keeps preference ON.
        await tester.tap(_kbKey('system'));
        await tester.pumpAndSettle();

        expect(find.byType(VaultKeyboard), findsNothing);
        expect(pref.useVaultKeyboard, isTrue);
        final fields = tester
            .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
            .toList();
        expect(fields[0].controller.isEmpty, isTrue);
        expect(fields[1].controller.isEmpty, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
      },
    );
  });

  group('RecoveryInputScreen BIP-39 VaultKeyboard', () {
    testWidgets(
      'lowercase-only a-z layout, docked autocomplete chips, Next, empty backspace, and System escape preserving entered words',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final native = ControlledSetupClient();
        final flow = SetupFlowController(native);
        flow.run(RecoveryMode.restore, RecoveryProfile.iosKeychain).ignore();
        await nextMicrotasks();
        native.continueReply = Completer()
          ..complete(native.receipt(SetupFlowPhase.restoreInput));
        await flow.continueFlow();
        final inputClient = _StubRecoveryInputClient();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          pref.dispose();
          flow.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: RecoveryInputScreen(
                flow: flow,
                frame: flow.publicFrame!,
                onBack: () {},
                client: inputClient,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Verify BIP-39 lowercase-only layout: no Shift, no 123/#+=, no Space.
        expect(find.byType(VaultKeyboard), findsOneWidget);
        expect(_kbKey('shift'), findsNothing);
        expect(_kbKey('page.0'), findsNothing);
        expect(_kbKey('page.1'), findsNothing);
        expect(_kbKey('page.2'), findsNothing);
        expect(_kbKey('key.32'), findsNothing);
        expect(_kbKey('key.113'), findsOneWidget); // 'q'
        expect(_kbKey('delete'), findsOneWidget);
        expect(_kbKey('submit'), findsOneWidget);
        expect(find.text('Next'), findsOneWidget);
        expect(tester.testTextInput.hasAnyClients, isFalse);

        // Type 'ab' -> BIP-39 suggestion chips dock inside VaultKeyboard.
        await tester.tap(_kbKey('key.97')); // 'a'
        await tester.pump();
        await tester.tap(_kbKey('key.98')); // 'b'
        await tester.pump();
        final suggestion0 = vaultControl('vault.recovery.input.suggestion.0');
        expect(suggestion0, findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(VaultKeyboard),
            matching: suggestion0,
          ),
          findsOneWidget,
        );
        expect(find.text('abandon'), findsOneWidget);

        // Tap docked chip 'abandon' -> Word 1 accepted, now on Word 2.
        await tester.tap(suggestion0);
        await tester.pump();
        expect(find.bySemanticsLabel('Word 2 of 24'), findsOneWidget);

        // Type 'able' and tap Next -> Word 2 accepted, now on Word 3.
        for (final code in 'able'.codeUnits) {
          await tester.tap(_kbKey('key.$code'));
          await tester.pump();
        }
        await tester.tap(_kbKey('submit'));
        await tester.pump();
        expect(find.bySemanticsLabel('Word 3 of 24'), findsOneWidget);

        // On empty prefix at Word 3, tap Delete -> goes back to Word 2!
        await tester.tap(_kbKey('delete'));
        await tester.pump();
        expect(find.bySemanticsLabel('Word 2 of 24'), findsOneWidget);

        // Type partial prefix 'ab' for Word 2, then tap System escape.
        await tester.tap(_kbKey('key.97'));
        await tester.pump();
        await tester.tap(_kbKey('key.98'));
        await tester.pump();
        await tester.tap(_kbKey('system'));
        await tester.pumpAndSettle();

        // Already-entered Word 1 is preserved (still on Word 2), prefix is cleared,
        // VaultKeyboard is dismissed, and system IME opens.
        expect(find.byType(VaultKeyboard), findsNothing);
        expect(find.bySemanticsLabel('Word 2 of 24'), findsOneWidget);
        final field = tester.widget<VaultSecretTextField>(
          find.byType(VaultSecretTextField),
        );
        expect(field.controller.isEmpty, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
      },
    );

    testWidgets(
      'AppPrivacyHost cover immediately hides hoisted VaultKeyboard',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final native = CredentialOperationActor();
        final privacy = PrivacyCoverController(
          native,
          clearInput: () {},
          released: () {},
        );
        final client = _RecordingPassphraseClient();
        final route = PassphraseAccountRouteController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.terminal.isCompleted) client.terminal.complete(false);
          pref.dispose();
          route.dispose();
          privacy.dispose();
          await native.dispose();
        });

        unawaited(route.run('op-privacy', client));
        route.admit();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: AppPrivacyHost(
              privacy: privacy,
              lockFailure: false,
              child: VaultKeyboardHost(
                preference: pref,
                child: PassphraseAccountScreen(controller: route),
              ),
            ),
          ),
        );
        // Release cold-start privacy cover first so the screen is active.
        native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsOneWidget);

        // Native raises privacy cover -> hoisted keyboard panel disappears at once.
        native.covers.add(const PrivacyCover(2, 1, PrivacyState.locked));
        await tester.pump();
        expect(find.byType(VaultKeyboard), findsNothing);
      },
    );

    testWidgets(
      'modal bottom sheet over RecoveryInputScreen hides hoisted VaultKeyboard, allows tapping sheet buttons, and restores keyboard on dismiss',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final native = ControlledSetupClient();
        final flow = SetupFlowController(native);
        flow.run(RecoveryMode.restore, RecoveryProfile.iosKeychain).ignore();
        await nextMicrotasks();
        native.continueReply = Completer()
          ..complete(native.receipt(SetupFlowPhase.restoreInput));
        await flow.continueFlow();
        final inputClient = _StubRecoveryInputClient();
        bool? sheetResult;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          pref.dispose();
          flow.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            // Mirror production app.dart: VaultKeyboardHost wraps the Navigator.
            builder: (context, child) =>
                VaultKeyboardHost(preference: pref, child: child!),
            home: Builder(
              builder: (pageContext) => RecoveryInputScreen(
                flow: flow,
                frame: flow.publicFrame!,
                onBack: () async {
                  sheetResult = await showVaultDetailsSheet<bool>(
                    pageContext,
                    title: 'Discard what you entered?',
                    closeLabel: 'Keep going',
                    child: Builder(
                      builder: (promptContext) => Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          VaultButton(
                            label: 'Keep going',
                            identifier: 'vault.setup.discard.keep',
                            onPressed: () =>
                                Navigator.of(promptContext).pop(false),
                          ),
                        ],
                      ),
                    ),
                  );
                },
                client: inputClient,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VaultKeyboard), findsOneWidget);
        await tester.tap(_kbKey('key.97')); // 'a'
        await tester.pump();

        // Tap Back to open the modal bottom sheet above RecoveryInputScreen.
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await tester.pumpAndSettle();

        // Hoisted VaultKeyboardPanel is hidden so it never overlays or intercepts
        // the bottom sheet's controls.
        expect(find.byType(VaultKeyboard), findsNothing);
        expect(find.text('Discard what you entered?'), findsOneWidget);

        // Tap 'Keep going' on the modal sheet -> sheet dismisses cleanly.
        await tester.tap(vaultControl('vault.setup.discard.keep'));
        await tester.pumpAndSettle();

        expect(sheetResult, isFalse);
        expect(find.text('Discard what you entered?'), findsNothing);
        // VaultKeyboard restores cleanly and continues typing into the draft.
        expect(find.byType(VaultKeyboard), findsOneWidget);
        await tester.tap(_kbKey('key.98')); // 'b' -> 'ab' -> 'abandon'
        await tester.pump();
        expect(find.text('abandon'), findsOneWidget);
      },
    );

    testWidgets(
      'BIP-39 docked suggestion chips and compact System pill scale cleanly at 2.0x Dynamic Type without clipping',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(375, 812);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(375, 812),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 375,
                  height: VaultKeyboard.height(
                    375,
                    2.0,
                    mode: VaultKeyboardMode.bip39Word,
                  ),
                  child: VaultKeyboard(
                    mode: VaultKeyboardMode.bip39Word,
                    suggestions: const [0, 1, 2],
                    onKey: (_) {},
                    onDelete: () {},
                    onSystemKeyboard: () {},
                    onSuggestion: (_, _) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('abandon'), findsOneWidget);
        expect(find.text('System'), findsOneWidget);

        // Empty suggestions at narrow width & high scale also lay out cleanly.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(260, 812),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 260,
                  height: VaultKeyboard.height(
                    260,
                    2.0,
                    mode: VaultKeyboardMode.bip39Word,
                  ),
                  child: VaultKeyboard(
                    mode: VaultKeyboardMode.bip39Word,
                    suggestions: const [],
                    onKey: (_) {},
                    onDelete: () {},
                    onSystemKeyboard: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'RecoveryInputScreen waits while VaultKeyboardPreference is busy so OS IME never opens prematurely',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final readCompleter = Completer<Map<String, Object?>>();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) => readCompleter.future,
        );
        final pref = VaultKeyboardPreference();
        unawaited(pref.load());
        expect(pref.busy, isTrue);

        final native = ControlledSetupClient();
        final flow = SetupFlowController(native);
        flow.run(RecoveryMode.restore, RecoveryProfile.iosKeychain).ignore();
        await nextMicrotasks();
        native.continueReply = Completer()
          ..complete(native.receipt(SetupFlowPhase.restoreInput));
        await flow.continueFlow();
        final inputClient = _StubRecoveryInputClient();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!readCompleter.isCompleted) {
            readCompleter.complete({'version': 1, 'enabled': true});
          }
          pref.dispose();
          flow.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: RecoveryInputScreen(
                flow: flow,
                frame: flow.publicFrame!,
                onBack: () {},
                client: inputClient,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // While preference read is still in flight, OS IME must not open.
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.byType(VaultKeyboard), findsNothing);

        // Once preference resolves to true, VaultKeyboard opens cleanly and OS
        // IME still never opens.
        readCompleter.complete({'version': 1, 'enabled': true});
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsOneWidget);
        expect(tester.testTextInput.hasAnyClients, isFalse);
      },
    );
  });

  group('VaultKeyboard dismiss & smooth System switch', () {
    testWidgets(
      'PassphraseAccountScreen toolbar Done/check button dismisses Vault keyboard and tapping field re-opens it',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final client = _RecordingPassphraseClient();
        final route = PassphraseAccountRouteController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.terminal.isCompleted) client.terminal.complete(false);
          pref.dispose();
          route.dispose();
        });

        unawaited(route.run('op-passphrase-dismiss', client));
        route.admit();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: PassphraseAccountScreen(controller: route),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VaultKeyboard), findsOneWidget);
        final dismiss = _kbKey('dismiss');
        expect(dismiss, findsOneWidget);
        expect(tester.getSemantics(dismiss).label, 'Hide keyboard');

        // Tap toolbar Done/check button -> Vault keyboard animates down.
        await tester.tap(dismiss);
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsNothing);

        // Tapping Passphrase field re-focuses it and re-opens Vault keyboard.
        await tester.tap(vaultControl('vault.passphraseAccount.primary'));
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsOneWidget);
        expect(tester.testTextInput.hasAnyClients, isFalse);
      },
    );

    testWidgets(
      'PassphraseAccountScreen tapping outside dismisses Vault keyboard',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final client = _RecordingPassphraseClient();
        final route = PassphraseAccountRouteController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.terminal.isCompleted) client.terminal.complete(false);
          pref.dispose();
          route.dispose();
        });

        unawaited(route.run('op-passphrase-outside', client));
        route.admit();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: PassphraseAccountScreen(controller: route),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsOneWidget);

        // Tap outside the fields and keyboard (on the description text).
        await tester.tap(find.textContaining('Not saved on this phone.'));
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsNothing);

        // Tapping Confirm passphrase re-opens the Vault keyboard.
        await tester.tap(vaultControl('vault.passphraseAccount.confirmation'));
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsOneWidget);
      },
    );

    testWidgets(
      'PassphraseAccountScreen System keyboard switch clears both fields and keeps screen state mounted without remount flicker',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final client = _RecordingPassphraseClient();
        final route = PassphraseAccountRouteController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.terminal.isCompleted) client.terminal.complete(false);
          pref.dispose();
          route.dispose();
        });

        unawaited(route.run('op-passphrase-smooth-switch', client));
        route.admit();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: PassphraseAccountScreen(controller: route),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Capture mounted elements/states before switching keyboards.
        final layoutBefore = tester.element(find.byType(VaultKeyboardLayout));
        final scaffoldBefore = tester.element(find.byType(StepScaffold));
        final fieldStatesBefore = tester
            .stateList(find.byType(VaultSecretTextField))
            .toList();

        // Type into both fields.
        await tester.tap(_kbKey('key.97'));
        await tester.pump();
        await tester.tap(vaultControl('vault.passphraseAccount.confirmation'));
        await tester.pump();
        await tester.tap(_kbKey('key.98'));
        await tester.pump();

        // Switch to System keyboard.
        await tester.tap(_kbKey('system'));
        await tester.pumpAndSettle();

        // Security invariant: both fields cleared, VaultKeyboard hidden, OS IME attached.
        expect(find.byType(VaultKeyboard), findsNothing);
        final fields = tester
            .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
            .toList();
        expect(fields[0].controller.isEmpty, isTrue);
        expect(fields[1].controller.isEmpty, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);

        // No remount flicker: layout, StepScaffold, and field states stayed mounted.
        final layoutAfter = tester.element(find.byType(VaultKeyboardLayout));
        final scaffoldAfter = tester.element(find.byType(StepScaffold));
        final fieldStatesAfter = tester
            .stateList(find.byType(VaultSecretTextField))
            .toList();
        expect(identical(layoutAfter, layoutBefore), isTrue);
        expect(identical(scaffoldAfter, scaffoldBefore), isTrue);
        expect(identical(fieldStatesAfter[0], fieldStatesBefore[0]), isTrue);
        expect(identical(fieldStatesAfter[1], fieldStatesBefore[1]), isTrue);
      },
    );

    testWidgets(
      'RecoveryInputScreen toolbar Done/check button dismisses Vault keyboard, re-opens on tap, and System switch keeps screen mounted',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final native = ControlledSetupClient();
        final flow = SetupFlowController(native);
        flow.run(RecoveryMode.restore, RecoveryProfile.iosKeychain).ignore();
        await nextMicrotasks();
        native.continueReply = Completer()
          ..complete(native.receipt(SetupFlowPhase.restoreInput));
        await flow.continueFlow();
        final inputClient = _StubRecoveryInputClient();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          pref.dispose();
          flow.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: RecoveryInputScreen(
                flow: flow,
                frame: flow.publicFrame!,
                onBack: () {},
                client: inputClient,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VaultKeyboard), findsOneWidget);
        // Type 'ab' so BIP-39 suggestions appear alongside the compact dismiss button.
        await tester.tap(_kbKey('key.97'));
        await tester.pump();
        await tester.tap(_kbKey('key.98'));
        await tester.pump();
        expect(find.text('abandon'), findsOneWidget);
        expect(_kbKey('dismiss'), findsOneWidget);

        // Tap dismiss -> Vault keyboard hides.
        await tester.tap(_kbKey('dismiss'));
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsNothing);

        // Tap word input -> Vault keyboard re-opens.
        await tester.tap(vaultControl('vault.recovery.input.word'));
        await tester.pumpAndSettle();
        expect(find.byType(VaultKeyboard), findsOneWidget);

        // Switch to System keyboard -> prefix clears, screen stays mounted.
        final scaffoldBefore = tester.element(find.byType(StepScaffold));
        final fieldStateBefore = tester.state(
          find.byType(VaultSecretTextField),
        );
        await tester.tap(_kbKey('system'));
        await tester.pumpAndSettle();

        expect(find.byType(VaultKeyboard), findsNothing);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(
          identical(tester.element(find.byType(StepScaffold)), scaffoldBefore),
          isTrue,
        );
        expect(
          identical(
            tester.state(find.byType(VaultSecretTextField)),
            fieldStateBefore,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'VaultKeyboardLayout preserves OS IME viewInsets when Vault keyboard is closed so StepFieldReveal reacts on short viewports',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(375, 667);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': false},
        );
        final pref = VaultKeyboardPreference();
        await pref.load();
        final client = _RecordingPassphraseClient();
        final route = PassphraseAccountRouteController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.terminal.isCompleted) client.terminal.complete(false);
          pref.dispose();
          route.dispose();
        });

        unawaited(route.run('op-ime-insets', client));
        route.admit();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: VaultKeyboardHost(
              preference: pref,
              child: PassphraseAccountScreen(controller: route),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VaultKeyboard), findsNothing);
        await tester.tap(vaultControl('vault.passphraseAccount.confirmation'));
        await tester.pump();

        // Simulate OS IME opening after focus on a short viewport.
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();

        final confirmBox = tester.getRect(
          vaultControl('vault.passphraseAccount.confirmation'),
        );
        expect(confirmBox.bottom, lessThanOrEqualTo(667 - 300));
      },
    );
  });
}
