import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/keyboard_geometry_fixture.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/keyboard_toolbar');
const _fixture = 'PublicFixture1!';

Future<void> _dismiss(WidgetTester tester) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _channel.name,
    const StandardMethodCodec().encodeMethodCall(const MethodCall('dismiss')),
    (_) {},
  );
  await tester.pumpAndSettle();
}

Future<void> _visibility(
  WidgetTester tester,
  Map<String, Object> fields,
) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _channel.name,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('visibility', fields),
    ),
    (_) {},
  );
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

  testWidgets('extra-word suggestions stay suppressed with dismiss available', (
    tester,
  ) async {
    final input = VaultPasswordController.extraWord(), focus = FocusNode();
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
      hasLength(1),
    );
    expect(tester.testTextInput.setClientArgs!['autofill'], isNull);
    final updates = calls.where((call) => call.method == 'update');
    expect(updates.last.arguments['visible'], isTrue);
    expect(updates.last.arguments['hideAccessories'], isFalse);
    tester.testTextInput.enterText('Public fixture');
    await tester.pump();
    await _dismiss(tester);
    expect(focus.hasFocus, isFalse);
    expect(
      input.isEmpty,
      isFalse,
      reason: 'Dismiss does not submit or erase input',
    );
  });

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
      final input = VaultPasswordController.extraWord(), focus = FocusNode();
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
              label: 'Extra word',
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
      final primary = VaultPasswordController.extraWord(),
          confirmation = VaultPasswordController.extraWord();
      final first = FocusNode(), second = FocusNode();
      for (final value in [primary, confirmation, first, second]) {
        addTearDown(value.dispose);
      }
      await _mount(
        tester,
        Column(
          children: [
            VaultSecretTextField(
              label: 'Extra word',
              controller: primary,
              focusNode: first,
              enabled: true,
              showPasswordSuggestions: false,
              showKeyboardDismissAction: false,
            ),
            VaultSecretTextField(
              label: 'Confirm extra word',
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
    final input = VaultPasswordController.extraWord(), focus = FocusNode();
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
            label: 'Extra word',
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
    final input = VaultPasswordController.extraWord();
    addTearDown(input.dispose);
    await _mount(
      tester,
      VaultSecretTextField(
        label: 'Extra word',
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

  testWidgets(
    'dismiss stays hidden until the announced keyboard endpoint settles',
    (tester) async {
      final input = TextEditingController();
      addTearDown(input.dispose);
      await _mount(tester, TextField(controller: input));
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      for (final inset in [75.0, 150.0, 225.0, 299.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pump();
        expect(calls.last.arguments['visible'], false);
      }
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['visible'], true);
      await announceKeyboardFrame(tester, startInset: 300, endInset: 344);
      await tester.pump();
      expect(calls.last.arguments['visible'], false);
      tester.view.viewInsets = const FakeViewPadding(bottom: 344);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['visible'], true);
      await announceKeyboardFrame(tester, startInset: 344, endInset: 0);
      await tester.pump();
      expect(calls.last.arguments['visible'], false);
    },
  );

  testWidgets('dismiss preserves editable draft and does not submit', (
    tester,
  ) async {
    final input = TextEditingController();
    addTearDown(input.dispose);
    var submitted = false;
    await _mount(
      tester,
      TextField(
        controller: input,
        maxLines: 3,
        keyboardType: TextInputType.multiline,
        onSubmitted: (_) => submitted = true,
      ),
    );
    await tester.enterText(find.byType(TextField), 'public\ndraft');
    await tester.pumpAndSettle();
    expect(calls.last.arguments['visible'], false);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {
      'visible': true,
      'dark': false,
      'hideAccessories': false,
    });
    expect(tester.getSize(find.byType(Scaffold)).height, 812);
    expect(
      MediaQuery.viewInsetsOf(tester.element(find.byType(Scaffold))).bottom,
      300,
    );
    await _dismiss(tester);
    expect(input.text, 'public\ndraft');
    expect(submitted, false);
    expect(tester.testTextInput.isVisible, false);
    expect(calls.last.arguments['visible'], false);
  });

  testWidgets(
    'password set and confirmation dismiss without retirement or value transport',
    (tester) async {
      final primary = VaultPasswordController(),
          confirmation = VaultPasswordController();
      final primaryFocus = FocusNode(), confirmationFocus = FocusNode();
      for (final value in [
        primary,
        confirmation,
        primaryFocus,
        confirmationFocus,
      ]) {
        addTearDown(value.dispose);
      }
      var submitted = 0;
      await _mount(
        tester,
        Column(
          children: [
            VaultSecretTextField(
              label: 'Password',
              controller: primary,
              focusNode: primaryFocus,
              enabled: true,
              onSubmitted: () => submitted++,
            ),
            VaultSecretTextField(
              label: 'Confirm password',
              controller: confirmation,
              focusNode: confirmationFocus,
              enabled: true,
              onSubmitted: () => submitted++,
            ),
          ],
        ),
        dark: true,
      );
      primaryFocus.requestFocus();
      await tester.pumpAndSettle();
      tester.testTextInput.enterText(_fixture);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(calls.last.arguments, {
        'visible': true,
        'dark': true,
        'hideAccessories': false,
      });
      await _dismiss(tester);
      expect(primary.length, _fixture.length);
      expect(tester.testTextInput.hasAnyClients, false);
      confirmationFocus.requestFocus();
      await tester.pumpAndSettle();
      tester.testTextInput.enterText(_fixture);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['visible'], true);
      await _dismiss(tester);
      expect(confirmation.length, _fixture.length);
      primaryFocus.requestFocus();
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('${_fixture}2');
      await tester.pumpAndSettle();
      expect(
        primary.length,
        _fixture.length + 1,
        reason: 'Dismiss must not seal the owner',
      );
      expect(submitted, 0);
      expect(tester.testTextInput.setClientArgs!['obscureText'], true);
      expect(find.byType(EditableText), findsNothing);
      expect(find.text(_fixture), findsNothing);
      for (final call in calls) {
        if (call.method == 'attachKeyboardFrame') {
          expect(call.arguments, isNull);
          continue;
        }
        expect(call.method, 'update');
        expect((call.arguments as Map).keys.toSet(), {
          'visible',
          'dark',
          'hideAccessories',
        });
        expect(
          (call.arguments as Map).values.every((value) => value is bool),
          true,
        );
      }
    },
  );

  testWidgets(
    'password lifecycle retirement still clears and never reopens old input',
    (tester) async {
      final input = VaultPasswordController();
      final focus = FocusNode();
      addTearDown(input.dispose);
      addTearDown(focus.dispose);
      await _mount(
        tester,
        VaultSecretTextField(
          label: 'Password',
          controller: input,
          focusNode: focus,
          enabled: true,
        ),
      );
      focus.requestFocus();
      await tester.pumpAndSettle();
      tester.testTextInput.enterText(_fixture);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['visible'], true);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(input.isEmpty, true);
      expect(calls.last.arguments['visible'], false);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['visible'], false);
      expect(tester.testTextInput.hasAnyClients, false);
    },
  );

  testWidgets(
    'opted-out fields reapply policy when focus moves with the keyboard open',
    (tester) async {
      final primary = VaultPasswordController.extraWord();
      final confirmation = VaultPasswordController.extraWord();
      final primaryFocus = FocusNode(), confirmationFocus = FocusNode();
      for (final value in [
        primary,
        confirmation,
        primaryFocus,
        confirmationFocus,
      ]) {
        addTearDown(value.dispose);
      }
      await _mount(
        tester,
        Column(
          children: [
            VaultSecretTextField(
              label: 'Extra word',
              controller: primary,
              focusNode: primaryFocus,
              enabled: true,
              showPasswordSuggestions: false,
              showKeyboardDismissAction: false,
            ),
            VaultSecretTextField(
              label: 'Confirm extra word',
              controller: confirmation,
              focusNode: confirmationFocus,
              enabled: true,
              showPasswordSuggestions: false,
              showKeyboardDismissAction: false,
            ),
          ],
        ),
      );
      primaryFocus.requestFocus();
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('aban');
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      final before = calls.where((call) => call.method == 'update').length;
      confirmationFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'update').length,
        greaterThan(before),
      );
      expect(calls.last.arguments, {
        'visible': false,
        'dark': false,
        'hideAccessories': true,
      });
      expect(tester.testTextInput.setClientArgs!['autofill'], isNull);
      expect(primary.length, 4);
      expect(confirmation.isEmpty, true);
    },
  );

  for (final (name, create, hide)
      in <(String, VaultPasswordController Function(), bool)>[
        ('password', VaultPasswordController.new, false),
        ('extra word', VaultPasswordController.extraWord, true),
      ]) {
    testWidgets(
      '$name keeps Flutter autofill disabled with its explicit accessory choice',
      (tester) async {
        final input = create();
        final focus = FocusNode();
        addTearDown(input.dispose);
        addTearDown(focus.dispose);
        await _mount(
          tester,
          VaultSecretTextField(
            label: name,
            controller: input,
            focusNode: focus,
            enabled: true,
            showPasswordSuggestions: !hide,
            showKeyboardDismissAction: !hide,
          ),
        );
        focus.requestFocus();
        await tester.pumpAndSettle();
        tester.testTextInput.enterText('aban');
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(tester.testTextInput.setClientArgs!['autofill'], isNull);
        expect(tester.testTextInput.setClientArgs!['obscureText'], true);
        expect(calls.last.arguments, {
          'visible': !hide,
          'dark': false,
          'hideAccessories': hide,
        });
        await _visibility(tester, {
          'visible': true,
          'left': 300.0,
          'top': 450.0,
          'width': 48.0,
          'height': 48.0,
        });
        expect(
          find.bySemanticsLabel('Done'),
          hide ? findsNothing : findsOneWidget,
        );
        expect(input.isEmpty, false);
      },
    );
  }

  testWidgets('sheet text input uses the global native dismiss bridge', (
    tester,
  ) async {
    await _mount(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            builder: (_) => const TextField(),
          ),
          child: const Text('Edit name'),
        ),
      ),
    );
    await tester.tap(find.text('Edit name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Public name');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(calls.last.arguments['visible'], true);
    await _dismiss(tester);
    expect(find.text('Public name'), findsOneWidget);
  });

  for (final type in [TextInputType.text, TextInputType.none]) {
    testWidgets(
      'read-only or keyboardless input cannot use a stale inset: $type',
      (tester) async {
        await _mount(
          tester,
          TextField(readOnly: type == TextInputType.text, keyboardType: type),
        );
        await tester.tap(find.byType(TextField));
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(calls.last.arguments['visible'], false);
      },
    );
  }

  testWidgets('custom PIN keypad never receives a system dismiss control', (
    tester,
  ) async {
    await _mount(
      tester,
      VaultPinKeypad(
        onDigit: (_) {},
        onDelete: () {},
        enabled: true,
        autofocus: true,
      ),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(calls.last.arguments['visible'], false);
    expect(tester.testTextInput.hasAnyClients, false);
  });

  testWidgets(
    'toolbar visibility preserves full-width actions and viewport height',
    (tester) async {
      await _mount(
        tester,
        Column(
          children: [
            const TextField(),
            Dock(
              children: [
                SizedBox(
                  key: const ValueKey('submit'),
                  width: double.infinity,
                  child: TextButton(
                    onPressed: () {},
                    child: const Text('Continue'),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
      final before = tester.getRect(find.byKey(const ValueKey('submit')));
      expect(before.left, 24);
      expect(before.right, 375 - 24);
      await tester.enterText(find.byType(TextField), 'public');
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      final visible = tester.getRect(find.byKey(const ValueKey('submit')));
      expect(visible.left, before.left);
      expect(visible.right, before.right);
      expect(calls.last.arguments['visible'], true);
      expect(tester.getSize(find.byType(Scaffold)).height, 812);
      expect(
        MediaQuery.viewInsetsOf(tester.element(find.byType(Scaffold))).bottom,
        300,
      );
      await _dismiss(tester);
      expect(
        tester.getRect(find.byKey(const ValueKey('submit'))).width,
        before.width,
      );
    },
  );

  testWidgets('Android keeps its existing system keyboard behavior', (
    tester,
  ) async {
    await _mount(tester, const TextField(), platform: TargetPlatform.android);
    await tester.enterText(find.byType(TextField), 'public');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(calls.map((call) => call.method), ['attachKeyboardFrame']);
    expect(calls.single.arguments, isNull);
  });

  testWidgets(
    'native visible geometry exposes one value-free dismiss action above private semantics',
    (tester) async {
      final input = VaultPasswordController();
      final focus = FocusNode();
      addTearDown(input.dispose);
      addTearDown(focus.dispose);
      final semantics = tester.ensureSemantics();
      try {
        await _mount(
          tester,
          BlockSemantics(
            child: VaultSecretTextField(
              label: 'Password',
              controller: input,
              focusNode: focus,
              enabled: true,
            ),
          ),
        );
        focus.requestFocus();
        await tester.pumpAndSettle();
        tester.testTextInput.enterText(_fixture);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsIdentifier('vault.keyboard.dismiss'),
          findsNothing,
        );
        await _visibility(tester, {
          'visible': true,
          'left': 316.0,
          'top': 448.0,
          'width': 48.0,
          'height': 48.0,
        });
        final control = find.bySemanticsIdentifier('vault.keyboard.dismiss');
        expect(control, findsOneWidget);
        expect(tester.getRect(control), const Rect.fromLTWH(316, 448, 48, 48));
        final node = tester.getSemantics(control);
        expect(node.getSemanticsData().value, isEmpty);
        expect(node.getSemanticsData().label, 'Done');
        tester
            .renderObject(find.byType(Scaffold))
            .owner!
            .semanticsOwner!
            .performAction(node.id, SemanticsAction.tap);
        await tester.pumpAndSettle();
        expect(input.length, _fixture.length);
        expect(tester.testTextInput.hasAnyClients, false);
        expect(control, findsNothing);
        focus.requestFocus();
        await tester.pumpAndSettle();
        tester.testTextInput.enterText('${_fixture}2');
        await tester.pumpAndSettle();
        expect(input.length, _fixture.length + 1);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'native hide and invalid or offscreen geometry cannot leave a ghost dismiss action',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _mount(tester, const TextField());
        await tester.enterText(find.byType(TextField), 'public');
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        final control = find.bySemanticsIdentifier('vault.keyboard.dismiss');
        await _visibility(tester, {
          'visible': true,
          'left': 316.0,
          'top': 448.0,
          'width': 48.0,
          'height': 48.0,
        });
        expect(control, findsOneWidget);
        await _visibility(tester, {'visible': false});
        expect(control, findsNothing);
        for (final fields in <Map<String, Object>>[
          {
            'visible': true,
            'left': double.nan,
            'top': 448.0,
            'width': 48.0,
            'height': 48.0,
          },
          {
            'visible': true,
            'left': 400.0,
            'top': 448.0,
            'width': 48.0,
            'height': 48.0,
          },
          {
            'visible': true,
            'left': 316.0,
            'top': 448.0,
            'width': 96.0,
            'height': 48.0,
          },
        ]) {
          await _visibility(tester, fields);
          expect(control, findsNothing);
        }
      } finally {
        semantics.dispose();
      }
    },
  );
}
