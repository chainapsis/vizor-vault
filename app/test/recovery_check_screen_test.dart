import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/settings/native/recovery_check_client.dart';
import 'package:vizor_vault/features/settings/screens/recovery_check_screen.dart';
import 'package:vizor_vault/features/settings/screens/settings_screen.dart';
import 'package:vizor_vault/features/setup/model/recovery_dictionary.dart';
import 'package:vizor_vault/features/setup/widgets/recovery_entered_words_sheet.dart';

import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard_presence.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/credential_operation_actor.dart';
import 'support/vault_semantic_finders.dart';

class _FakeRecoveryCheckClient implements RecoveryCheckClient {
  final submitted = <List<int>>[];
  final observedPayloads = <RecoveryWordsPayload>[];
  Future<RecoveryCheckOutcome> Function(RecoveryWordsPayload payload)? handler;

  @override
  Future<RecoveryCheckOutcome> verify(RecoveryWordsPayload payload) {
    observedPayloads.add(payload);
    final copy = <int>[];
    payload.borrow(copy.addAll);
    submitted.add(copy);
    if (handler != null) return handler!(payload);
    return Future.value(RecoveryCheckOutcome.matched);
  }
}

bool _isPayloadDisposed(RecoveryWordsPayload payload) {
  try {
    payload.borrow((_) {});
    return false;
  } on CredentialFailure catch (error) {
    return error.code == CredentialFailureCode.payloadConsumed;
  }
}

Future<void> _enterWords(WidgetTester tester, {int count = 24}) async {
  for (var i = 0; i < count; i++) {
    final field = tester.widget<VaultSecretTextField>(
      find.byType(VaultSecretTextField),
    );
    field.controller.replaceRecoveryPrefix(recoveryDictionary[i]);
    field.onSubmitted!();
    await tester.pump();
  }
}

Future<void> _mountHost(
  WidgetTester tester, {
  required AppController controller,
  required _FakeRecoveryCheckClient checkClient,
  PrivacyCoverController? privacy,
  bool openSettings = false,
  VaultKeyboardPreference? keyboard,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  Widget home;
  if (openSettings) {
    home = SettingsScreen(
      controller: controller,
      recoveryCheckClient: checkClient,
    );
  } else {
    home = Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => RecoveryCheckScreen(
                  controller: controller,
                  client: checkClient,
                ),
              ),
            ),
            child: const Text('Open check'),
          ),
        ),
      ),
    );
  }
  Widget app = MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: home,
    builder: keyboard == null
        ? null
        : (context, child) =>
              VaultKeyboardHost(preference: keyboard, child: child!),
  );
  if (privacy != null) {
    app = AppPrivacyScope(privacy: privacy, child: app);
  }
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
  if (!openSettings) {
    await tester.tap(find.text('Open check'));
    await tester.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Settings opens Check secret passphrase for base vault', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    final client = _FakeRecoveryCheckClient();
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await _mountHost(
      tester,
      controller: rig.app,
      checkClient: client,
      openSettings: true,
    );

    final row = vaultControl(VaultSemanticIds.settingsRecoveryCheck);
    await Scrollable.ensureVisible(tester.element(row), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(vaultControl(VaultSemanticIds.screenRecoveryCheck), findsOneWidget);
    expect(find.text('Check secret passphrase'), findsOneWidget);

    // Immediate back when 0 words entered pops cleanly to Settings.
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await tester.pumpAndSettle();
    expect(vaultControl(VaultSemanticIds.screenSettings), findsOneWidget);
  });

  testWidgets('matching 24 words shows ok ResultBadge and Done pops screen', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    final client = _FakeRecoveryCheckClient();
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await _mountHost(tester, controller: rig.app, checkClient: client);

    await _enterWords(tester);
    await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckSubmit));
    await tester.pumpAndSettle();

    expect(client.submitted, hasLength(1));
    expect(client.submitted.single, hasLength(48));
    expect(_isPayloadDisposed(client.observedPayloads.single), isTrue);
    expect(vaultControl(VaultSemanticIds.recoveryCheckResult), findsOneWidget);
    expect(find.text('Secret passphrase matches'), findsOneWidget);
    expect(
      tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
      ResultTone.ok,
    );

    await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckDone));
    await tester.pumpAndSettle();
    expect(find.text('Open check'), findsOneWidget);
  });

  testWidgets(
    'mismatched 24 words shows warn ResultBadge and Check again resets clean',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      final client = _FakeRecoveryCheckClient()
        ..handler = (_) async => RecoveryCheckOutcome.mismatch;
      await rig.app.refreshInventory();
      await _mountHost(tester, controller: rig.app, checkClient: client);

      await _enterWords(tester);
      await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckSubmit));
      await tester.pumpAndSettle();

      expect(find.text('Doesn’t match this vault'), findsOneWidget);
      expect(
        tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
        ResultTone.warn,
      );

      await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckRetry));
      await tester.pumpAndSettle();
      expect(
        vaultControl(VaultSemanticIds.screenRecoveryCheck),
        findsOneWidget,
      );
      expect(find.byType(VaultSecretTextField), findsOneWidget);
    },
  );

  testWidgets(
    'invalidWords keeps draft editable via View entered and allows resubmission',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      var attempts = 0;
      final client = _FakeRecoveryCheckClient()
        ..handler = (_) async => ++attempts == 1
            ? RecoveryCheckOutcome.invalidWords
            : RecoveryCheckOutcome.matched;
      await rig.app.refreshInventory();
      await _mountHost(tester, controller: rig.app, checkClient: client);

      await _enterWords(tester);
      await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckSubmit));
      await tester.pumpAndSettle();

      expect(
        find.text('Invalid secret passphrase. Review your words.'),
        findsOneWidget,
      );
      await tester.tap(vaultControl('vault.recovery.input.viewEntered'));
      await tester.pumpAndSettle();
      expect(find.byType(RecoveryEnteredWordsSheet), findsOneWidget);

      // Scroll to word 24 inside the entered-words sheet, tap to edit it, and replace with a valid word.
      final word24 = find.descendant(
        of: find.byType(RecoveryEnteredWordsSheet),
        matching: find.text('24'),
      );
      await tester.ensureVisible(word24);
      await tester.pumpAndSettle();
      await tester.tap(word24);
      await tester.pumpAndSettle();
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[102]);
      field.onSubmitted!();
      await tester.pump();

      await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckSubmit));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('Secret passphrase matches'), findsOneWidget);
    },
  );

  testWidgets(
    'back with entered words requires discard confirmation and clears on Discard',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      final client = _FakeRecoveryCheckClient();
      await rig.app.refreshInventory();
      await _mountHost(tester, controller: rig.app, checkClient: client);

      await _enterWords(tester, count: 3);
      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await tester.pumpAndSettle();

      expect(find.text('Discard what you entered?'), findsOneWidget);
      await tester.tap(vaultControl('vault.recovery_check.discard.keep'));
      await tester.pumpAndSettle();
      expect(
        vaultControl(VaultSemanticIds.screenRecoveryCheck),
        findsOneWidget,
      );

      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await tester.pumpAndSettle();
      await tester.tap(vaultControl('vault.recovery_check.discard.confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Open check'), findsOneWidget);
    },
  );

  testWidgets(
    'background lifecycle and privacy selection-epoch change immediately erase in-flight payload and close',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final rig = RetirementRig();
      final credentials = CredentialOperationActor();
      final privacy = PrivacyCoverController(credentials, clearInput: () {});
      addTearDown(() async {
        privacy.dispose();
        await credentials.dispose();
        await rig.dispose();
      });
      const initial = PrivacyCover(1, 1, PrivacyState.open);
      credentials.covers.add(initial);
      await tester.pump();
      await privacy.acknowledgeFrame(initial);
      expect(privacy.covered, isFalse);

      final pending = Completer<RecoveryCheckOutcome>();
      final client = _FakeRecoveryCheckClient()
        ..handler = (_) => pending.future;
      await rig.app.refreshInventory();
      await _mountHost(
        tester,
        controller: rig.app,
        checkClient: client,
        privacy: privacy,
      );

      await _enterWords(tester);
      await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckSubmit));
      await tester.pump();
      expect(_isPayloadDisposed(client.observedPayloads.single), isFalse);

      // Pausing the app retires the in-flight payload immediately without waiting for native.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      expect(_isPayloadDisposed(client.observedPayloads.single), isTrue);
      expect(find.text('Open check'), findsOneWidget);

      pending.complete(RecoveryCheckOutcome.matched);
      await tester.pumpAndSettle();
      expect(find.byType(ResultBadge), findsNothing);

      // Re-open and test selectionEpoch change closes immediately as well.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open check'));
      await tester.pumpAndSettle();
      await _enterWords(tester, count: 2);
      const nextSelection = PrivacyCover(2, 2, PrivacyState.open);
      credentials.covers.add(nextSelection);
      await tester.pump();
      await privacy.acknowledgeFrame(nextSelection);
      await tester.pumpAndSettle();
      expect(find.text('Open check'), findsOneWidget);
    },
  );

  testWidgets(
    'Vault keyboard accepts a suggestion and discards partial input on back',
    (tester) async {
      final rig = RetirementRig();
      final preference = VaultKeyboardPreference();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        preference.dispose();
        await rig.dispose();
      });
      await rig.app.refreshInventory();
      await _mountHost(
        tester,
        controller: rig.app,
        checkClient: _FakeRecoveryCheckClient(),
        keyboard: preference,
      );
      await tester.tap(find.byType(VaultSecretTextField));
      await tester.pumpAndSettle();
      expect(
        tester.widget<VaultKeyboard>(find.byType(VaultKeyboard)).mode,
        VaultKeyboardMode.bip39Word,
      );
      Future<void> press(String id) async {
        await tester.tap(vaultControl(id));
        await tester.pumpAndSettle();
      }

      await press('${VaultSemanticIds.vaultKeyboard}.key.97');
      await press('vault.recovery.input.suggestion.0');
      final field = find.byType(VaultSecretTextField);
      expect(tester.widget<VaultSecretTextField>(field).recoveryPosition, 2);
      await press('${VaultSemanticIds.vaultKeyboard}.delete');
      await press('${VaultSemanticIds.vaultKeyboard}.key.97');
      final editor = tester.widget<VaultSecretTextField>(field).controller;
      expect(editor.length, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press('vault.recovery_check.discard.confirm');
      expect(editor.isEmpty, isTrue);
      expect(find.text('Open check'), findsOneWidget);
    },
  );

  testWidgets(
    'lock revokes a pending check and a late reply cannot reopen it',
    (tester) async {
      final rig = RetirementRig();
      final credentials = CredentialOperationActor();
      final privacy = PrivacyCoverController(credentials, clearInput: () {});
      addTearDown(() async {
        privacy.dispose();
        await credentials.dispose();
        await rig.dispose();
      });
      const initial = PrivacyCover(1, 1, PrivacyState.open);
      credentials.covers.add(initial);
      await tester.pump();
      await privacy.acknowledgeFrame(initial);
      final pending = Completer<RecoveryCheckOutcome>();
      final client = _FakeRecoveryCheckClient()
        ..handler = (_) => pending.future;
      await rig.app.refreshInventory();
      await _mountHost(
        tester,
        controller: rig.app,
        checkClient: client,
        privacy: privacy,
      );
      await _enterWords(tester);
      final submit = vaultControl(VaultSemanticIds.recoveryCheckSubmit);
      await tester.tap(submit);
      await tester.tap(submit);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(client.submitted, hasLength(1));
      expect(find.byType(RecoveryCheckScreen), findsOneWidget);
      credentials.covers.add(const PrivacyCover(2, 1, PrivacyState.locked));
      await tester.pumpAndSettle();
      expect(_isPayloadDisposed(client.observedPayloads.single), isTrue);
      pending.complete(RecoveryCheckOutcome.matched);
      await tester.pumpAndSettle();
      expect(find.text('Open check'), findsOneWidget);
      expect(find.byType(ResultBadge), findsNothing);
    },
  );

  for (final code in [
    'vault_inactive',
    'vault_storage',
    'vault_cancelled',
    'vault_unavailable',
  ]) {
    testWidgets('$code erases the payload without resubmitting', (
      tester,
    ) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      final client = _FakeRecoveryCheckClient()
        ..handler = (_) async => throw NativeFailure(code);
      await rig.app.refreshInventory();
      await _mountHost(tester, controller: rig.app, checkClient: client);
      await _enterWords(tester);
      await tester.tap(vaultControl(VaultSemanticIds.recoveryCheckSubmit));
      await tester.pumpAndSettle();
      expect(client.submitted, hasLength(1));
      expect(_isPayloadDisposed(client.observedPayloads.single), isTrue);
      expect(find.text('All 24 words entered.'), findsNothing);
      expect(find.byType(ResultBadge), findsNothing);
      if (code == 'vault_storage') {
        expect(
          tester
              .widget<VaultSecretTextField>(find.byType(VaultSecretTextField))
              .recoveryPosition,
          1,
        );
      } else {
        expect(find.text('Open check'), findsOneWidget);
      }
    });
  }
}
