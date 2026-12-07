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
    expect(calls.last.arguments, {'visible': true, 'dark': false});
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
      expect(calls.last.arguments, {'visible': true, 'dark': true});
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
        expect((call.arguments as Map).keys.toSet(), {'visible', 'dark'});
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
