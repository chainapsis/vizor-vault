import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_dismiss_dock.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';

import 'support/keyboard_geometry_fixture.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/keyboard_toolbar');

Future<void> _dismiss(WidgetTester tester) async {
  tester
      .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
      .onDismiss();
  await tester.pumpAndSettle();
}

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  TargetPlatform platform = TargetPlatform.iOS,
  bool dark = false,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(375, 812);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(dark ? Brightness.dark : Brightness.light),
      builder: (context, child) => VaultKeyboardToolbar(child: child!),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
  await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
  await tester.pump();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <MethodCall>[];
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    calls.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
  });

  testWidgets(
    'passphrase-account suggestions stay suppressed with dismiss available',
    (tester) async {
      final input = VaultPasswordController.passphraseAccount(),
          focus = FocusNode();
      addTearDown(input.dispose);
      addTearDown(focus.dispose);
      await _mount(
        tester,
        VaultSecretTextField(
          label: 'Extra word',
          controller: input,
          focusNode: focus,
          enabled: true,
          showPasswordSuggestions: false,
        ),
      );
      focus.requestFocus();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'prepareSecretInput'),
        isEmpty,
      );
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.testTextInput.setClientArgs!['obscureText'], isFalse);
      expect(tester.testTextInput.setClientArgs!['enableSuggestions'], isFalse);
      expect(tester.testTextInput.setClientArgs!['autofill'], isNull);
      expect(
        tester
            .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
            .enabled,
        isTrue,
      );
      expect(calls.any((call) => call.method == 'update'), isFalse);
      tester.testTextInput.enterText('Public fixture');
      await tester.pump();
      await _dismiss(tester);
      expect(focus.hasFocus, isFalse);
      expect(
        input.isEmpty,
        isFalse,
        reason: 'Dismiss does not submit or erase input',
      );
    },
  );

  testWidgets(
    'shown dismiss stays steady through an open keyboard resize and field switch',
    (tester) async {
      final first = FocusNode(), second = FocusNode();
      final primary = VaultPasswordController(),
          confirmation = VaultPasswordController();
      for (final value in [first, second, primary, confirmation]) {
        addTearDown(value.dispose);
      }
      await _mount(
        tester,
        Column(
          children: [
            VaultSecretTextField(
              label: 'Password',
              controller: primary,
              enabled: true,
              focusNode: first,
            ),
            VaultSecretTextField(
              label: 'Confirm password',
              controller: confirmation,
              enabled: true,
              focusNode: second,
            ),
          ],
        ),
      );
      first.requestFocus();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      void staysShown() {
        final state = tester.widget<KeyboardDismissScope>(
          find.byType(KeyboardDismissScope),
        );
        expect(state.progress, 1);
        expect(state.enabled, isTrue);
      }

      staysShown();
      second.requestFocus();
      await announceKeyboardFrame(tester, startInset: 300, endInset: 273);
      await tester.pump(const Duration(milliseconds: 16));
      staysShown();
      tester.view.viewInsets = const FakeViewPadding(bottom: 273);
      await tester.pump(const Duration(milliseconds: 16));
      staysShown();
      await announceKeyboardFrame(tester, startInset: 273, endInset: 300);
      await tester.pump(const Duration(milliseconds: 16));
      staysShown();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump(const Duration(milliseconds: 16));
      staysShown();
      await announceKeyboardFrame(tester, startInset: 300, endInset: 0);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        tester
            .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
            .progress,
        1,
        reason: 'Closing geometry has not moved yet',
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 150);
      await tester.pump();
      expect(
        tester
            .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
            .progress,
        lessThan(1),
      );
    },
  );

  testWidgets('an opted-out input cancels a pending dismiss reversal', (
    tester,
  ) async {
    final first = FocusNode(), imported = FocusNode();
    final password = VaultPasswordController(),
        word = VaultPasswordController.passphraseAccount();
    for (final value in [first, imported, password, word]) {
      addTearDown(value.dispose);
    }
    await _mount(
      tester,
      Column(
        children: [
          VaultSecretTextField(
            label: 'Password',
            controller: password,
            focusNode: first,
            enabled: true,
          ),
          VaultSecretTextField(
            label: 'Recovery input',
            controller: word,
            focusNode: imported,
            enabled: true,
            showKeyboardDismissAction: false,
          ),
        ],
      ),
    );
    first.requestFocus();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await _dismiss(tester);
    expect(
      tester
          .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
          .progress,
      1,
    );
    imported.requestFocus();
    await tester.pumpAndSettle();
    final state = tester.widget<KeyboardDismissScope>(
      find.byType(KeyboardDismissScope),
    );
    expect(state.progress, 0);
    expect(state.enabled, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final (resized, paintResizeFirst) in [
    (const Size(1366, 1024), true),
    (const Size(700, 1024), false),
  ]) {
    testWidgets('window resize clears the previous keyboard floor $resized', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final focus = FocusNode();
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1024, 1366)
        ..viewPadding = const FakeViewPadding(top: 50, bottom: 34)
        ..padding = const FakeViewPadding(top: 50, bottom: 34);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        focus.dispose();
        tester.view.reset();
        debugDefaultTargetPlatformOverride = null;
      });
      const footer = ValueKey('resize-footer');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (_, child) => VaultKeyboardToolbar(child: child!),
          home: StepScaffold(
            title: 'Public input',
            showBack: false,
            animateContent: false,
            content: [TextField(focusNode: focus)],
            actions: [
              VaultButton(key: footer, label: 'Continue', onPressed: () {}),
            ],
          ),
        ),
      );
      focus.requestFocus();
      await announceKeyboardFrame(tester, startInset: 0, endInset: 400);
      tester.view
        ..padding = const FakeViewPadding(top: 50)
        ..viewInsets = const FakeViewPadding(bottom: 400);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(footer)).bottom, 1366 - 400 - 12);
      tester.view.physicalSize = resized;
      if (paintResizeFirst) await tester.pump();
      await announceKeyboardFrame(tester, startInset: 400, endInset: 300);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(
        tester.getRect(find.byKey(footer)).bottom,
        resized.height - 300 - 12,
      );
      expect(
        find.bySemanticsIdentifier('vault.keyboard.dismiss'),
        findsOneWidget,
      );
      await announceKeyboardFrame(tester, startInset: 300, endInset: 273);
      tester.view.viewInsets = const FakeViewPadding(bottom: 273);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(footer)).bottom,
        resized.height - 300 - 12,
        reason:
            'A field accessory change still keeps this window\'s settled floor',
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final exit in ['unfocused', 'disabled', 'replaced', 'backgrounded']) {
    testWidgets('pending secure keyboard never shows after $exit', (
      tester,
    ) async {
      final ready = Completer<void>();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
        call,
      ) async {
        calls.add(call);
        if (call.method == 'prepareSecretInput') await ready.future;
        return null;
      });
      final input = VaultPasswordController.recoveryWord(), focus = FocusNode();
      addTearDown(input.dispose);
      addTearDown(focus.dispose);
      var enabled = true;
      late StateSetter rebuild;
      await _mount(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return VaultSecretTextField(
              label: 'Word 1',
              controller: input,
              focusNode: focus,
              enabled: enabled,
              showPasswordSuggestions: false,
              showKeyboardDismissAction: false,
            );
          },
        ),
      );
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'prepareSecretInput'),
        hasLength(1),
      );
      expect(tester.testTextInput.setClientArgs!['autofill'], isNull);
      expect(tester.testTextInput.isVisible, false);
      switch (exit) {
        case 'unfocused':
          focus.unfocus();
        case 'disabled':
          rebuild(() => enabled = false);
        case 'replaced':
          await tester.pumpWidget(const SizedBox.shrink());
        case 'backgrounded':
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      }
      await tester.pumpAndSettle();
      ready.complete();
      await tester.pumpAndSettle();
      expect(
        tester.testTextInput.log.where(
          (call) => call.method == 'TextInput.show',
        ),
        isEmpty,
      );
      expect(tester.testTextInput.isVisible, false);
    });
  }

  testWidgets(
    'open keyboard focus replacement ignores the outgoing preparation',
    (tester) async {
      final pending = <Completer<void>>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
        call,
      ) async {
        calls.add(call);
        if (call.method == 'prepareSecretInput') {
          final ready = Completer<void>();
          pending.add(ready);
          await ready.future;
        }
        return null;
      });
      final primary = VaultPasswordController.recoveryWord(),
          confirmation = VaultPasswordController.recoveryWord();
      final first = FocusNode(), second = FocusNode();
      for (final value in [primary, confirmation, first, second]) {
        addTearDown(value.dispose);
      }
      await _mount(
        tester,
        Column(
          children: [
            VaultSecretTextField(
              label: 'Word 1',
              controller: primary,
              focusNode: first,
              enabled: true,
              showPasswordSuggestions: false,
              showKeyboardDismissAction: false,
            ),
            VaultSecretTextField(
              label: 'Word 2',
              controller: confirmation,
              focusNode: second,
              enabled: true,
              showPasswordSuggestions: false,
              showKeyboardDismissAction: false,
            ),
          ],
        ),
      );
      first.requestFocus();
      await tester.pumpAndSettle();
      pending.single.complete();
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('demo');
      second.requestFocus();
      await tester.pumpAndSettle();
      expect(pending, hasLength(2));
      final shown = tester.testTextInput.log
          .where((call) => call.method == 'TextInput.show')
          .length;
      first.requestFocus();
      await tester.pumpAndSettle();
      expect(pending, hasLength(3));
      pending[1].complete();
      await tester.pumpAndSettle();
      expect(
        tester.testTextInput.log.where(
          (call) => call.method == 'TextInput.show',
        ),
        hasLength(shown),
      );
      pending[2].complete();
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, true);
      expect(primary.length, 4);
      expect(confirmation.length, 0);
    },
  );

  testWidgets('secure reconfiguration prepares a fresh client before show', (
    tester,
  ) async {
    final pending = <Completer<void>>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'prepareSecretInput') {
        final ready = Completer<void>();
        pending.add(ready);
        await ready.future;
      }
      return null;
    });
    final input = VaultPasswordController.recoveryWord(), focus = FocusNode();
    addTearDown(input.dispose);
    addTearDown(focus.dispose);
    var action = TextInputAction.next;
    late StateSetter rebuild;
    await _mount(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return VaultSecretTextField(
            label: 'Word 1',
            controller: input,
            focusNode: focus,
            enabled: true,
            showPasswordSuggestions: false,
            showKeyboardDismissAction: false,
            textInputAction: action,
          );
        },
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    pending.single.complete();
    await tester.pumpAndSettle();
    tester.testTextInput.enterText('demo');
    final shown = tester.testTextInput.log
        .where((call) => call.method == 'TextInput.show')
        .length;
    rebuild(() => action = TextInputAction.done);
    await tester.pumpAndSettle();
    expect(pending, hasLength(2));
    expect(
      tester.testTextInput.setClientArgs!['inputAction'],
      'TextInputAction.done',
    );
    expect(
      tester.testTextInput.log.where((call) => call.method == 'TextInput.show'),
      hasLength(shown),
    );
    pending.last.complete();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, true);
    expect(input.length, 4);
  });

  testWidgets('failed secure preparation retries on the next field tap', (
    tester,
  ) async {
    var attempts = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'prepareSecretInput' && ++attempts == 1) {
        throw PlatformException(code: 'unavailable');
      }
      return null;
    });
    final input = VaultPasswordController.recoveryWord();
    addTearDown(input.dispose);
    await _mount(
      tester,
      VaultSecretTextField(
        label: 'Word 1',
        controller: input,
        enabled: true,
        showPasswordSuggestions: false,
        showKeyboardDismissAction: false,
      ),
    );
    await tester.tap(find.byType(VaultSecretTextField));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(tester.testTextInput.isVisible, false);
    expect(tester.testTextInput.hasAnyClients, false);
    await tester.tap(find.byType(VaultSecretTextField));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(tester.testTextInput.isVisible, true);
  });
}
