import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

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
    'fixed dock clears the native trailing control without losing viewport height',
    (tester) async {
      await _mount(
        tester,
        Column(
          children: [
            const TextField(),
            Dock(
              children: [
                TextButton(
                  key: const ValueKey('submit'),
                  onPressed: () {},
                  child: const Text('Continue'),
                ),
              ],
            ),
          ],
        ),
      );
      await tester.enterText(find.byType(TextField), 'public');
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      final dock = tester.element(find.byType(Dock));
      expect(VaultKeyboardToolbar.trailingSpaceOf(dock), 64);
      expect(
        tester.getRect(find.byKey(const ValueKey('submit'))).right,
        lessThanOrEqualTo(375 - 11 - 48 - 12),
      );
      expect(tester.getSize(find.byType(Scaffold)).height, 812);
      expect(
        MediaQuery.viewInsetsOf(tester.element(find.byType(Scaffold))).bottom,
        300,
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
    expect(calls, isEmpty);
  });
}
