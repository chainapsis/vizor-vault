import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/design_capture.dart';

// Public, synthetic input markers only. No wallet credentials or recovery data.
const _fixture = 'PublicFixture1!';

String _semanticText(WidgetTester tester) {
  final output = StringBuffer();
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    output.write('${data.label}|${data.value}|${data.hint}\n');
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(
    tester
        .renderObject(find.byType(Scaffold))
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!,
  );
  return output.toString();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final events = <dynamic>[];
  final clipboardCalls = <String>[];
  var nativeCalls = 0;
  const native = MethodChannel('com.keplr.vizor.vault/native');
  late GlobalKey boundary;
  late CaptureViewport viewport;

  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  setUp(() {
    events.clear();
    clipboardCalls.clear();
    nativeCalls = 0;
    binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(
      SystemChannels.accessibility,
      (message) async {
        events.add(message);
        return null;
      },
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (_) async {
      nativeCalls++;
      throw StateError('Unwired widget called native');
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method.startsWith('Clipboard.')) {
          clipboardCalls.add(call.method);
        }
        return null;
      },
    );
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(
      SystemChannels.accessibility,
      null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(native, null);
    debugDefaultTargetPlatformOverride = null;
    expect(nativeCalls, 0);
  });

  Future<void> mount(
    WidgetTester tester,
    TargetPlatform platform,
    Widget child, {
    double width = 375,
    double scale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    viewport = (
      name: '${platform.name}-${width.toInt()}-$scale-${brightness.name}',
      size: Size(width, 812),
      textScale: scale,
      brightness: brightness,
    );
    configureCaptureViewport(tester, viewport);
    await binding.setSurfaceSize(viewport.size);
    addTearDown(() => binding.setSurfaceSize(null));
    boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness, platform: platform),
        home: RepaintBoundary(
          key: boundary,
          child: Scaffold(
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  TextEditingValue activeValue(WidgetTester tester) => tester
      .widgetList<EditableText>(find.byType(EditableText))
      .singleWhere((editor) => editor.focusNode.hasFocus)
      .controller
      .value;

  String paintedValue(WidgetTester tester) =>
      find.byType(EditableText).evaluate().isEmpty
      ? ''
      : tester
            .state<EditableTextState>(find.byType(EditableText))
            .renderEditable
            .text!
            .toPlainText();

  Future<void> type(WidgetTester tester, [String text = _fixture]) async {
    await tester.tap(find.byType(VaultSecretTextField));
    await tester.pump();
    expect(tester.testTextInput.hasAnyClients, isTrue);
    tester.testTextInput.enterText(text);
    await tester.pump();
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} static PIN identifiers activate only public key roles',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final digits = <int>[];
        var deletes = 0;
        var enabled = true;
        late StateSetter update;
        try {
          await mount(
            tester,
            platform,
            StatefulBuilder(
              builder: (_, setState) {
                update = setState;
                return VaultPinKeypad(
                  enabled: enabled,
                  canDelete: true,
                  onDigit: digits.add,
                  onDelete: () => deletes++,
                );
              },
            ),
          );
          for (var i = 0; i < 10; i++) {
            final role = 'vault.credential.pin.key.$i';
            final finder = find.bySemanticsIdentifier(role);
            expect(finder, findsOneWidget);
            final data = tester.getSemantics(finder).getSemanticsData();
            expect(data.identifier, role);
            expect(data.label, '$i');
            expect(data.value, isEmpty);
          }
          final owner = tester
              .renderObject(find.byType(Scaffold))
              .owner!
              .semanticsOwner!;
          final zero = tester.getSemantics(
            find.bySemanticsIdentifier('vault.credential.pin.key.0'),
          );
          owner.performAction(zero.id, SemanticsAction.tap);
          final delete = tester.getSemantics(
            find.bySemanticsIdentifier('vault.credential.pin.delete'),
          );
          owner.performAction(delete.id, SemanticsAction.tap);
          expect(digits, [0]);
          expect(deletes, 1);
          expect(tester.testTextInput.hasAnyClients, isFalse);
          expect(
            events.where(
              (dynamic event) =>
                  event is Map &&
                  ['tap', 'focus', 'selected'].contains(event['type']),
            ),
            isEmpty,
          );
          update(() => enabled = false);
          await tester.pump();
          expect(
            tester
                .getSemantics(
                  find.bySemanticsIdentifier('vault.credential.pin.key.0'),
                )
                .getSemanticsData()
                .hasAction(SemanticsAction.tap),
            isFalse,
          );
          expect(
            tester
                .getSemantics(
                  find.bySemanticsIdentifier('vault.credential.pin.delete'),
                )
                .getSemanticsData()
                .value,
            isEmpty,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      '${platform.name} password identifier keeps value excluded and secure input unchanged',
      (tester) async {
        const role = 'vault.test.credential.password';
        final input = VaultPasswordController();
        final semantics = tester.ensureSemantics();
        try {
          await mount(
            tester,
            platform,
            VaultSecretTextField(
              label: 'Password',
              controller: input,
              enabled: true,
              identifier: role,
            ),
          );
          final finder = find.bySemanticsIdentifier(role);
          expect(finder, findsOneWidget);
          final owner = tester
              .renderObject(find.byType(Scaffold))
              .owner!
              .semanticsOwner!;
          owner.performAction(
            tester.getSemantics(finder).id,
            SemanticsAction.tap,
          );
          await tester.pump();
          expect(tester.testTextInput.hasAnyClients, isTrue);
          tester.testTextInput.enterText(_fixture);
          await tester.pump();
          final data = tester.getSemantics(finder).getSemanticsData();
          expect(data.identifier, role);
          expect(data.label, 'Password');
          expect(data.value, isEmpty);
          expect(_semanticText(tester), isNot(contains(_fixture)));
          expect(input.length, _fixture.length);
          final config = tester.testTextInput.setClientArgs!;
          expect(config['obscureText'], isTrue);
          expect(config['autofill'], isNull);
          expect(config['enableSuggestions'], isFalse);
          expect(config['autocorrect'], isFalse);
          expect(config['enableIMEPersonalizedLearning'], isFalse);
          final bytes = input.takeBytes();
          bytes.fillRange(0, bytes.length, 0);
          await tester.pump();
          expect(
            tester.getSemantics(finder).getSemanticsData().identifier,
            role,
          );
          expect(tester.getSemantics(finder).getSemanticsData().value, isEmpty);
          expect(tester.testTextInput.hasAnyClients, isFalse);
        } finally {
          await tester.pumpWidget(const SizedBox());
          input.dispose();
          semantics.dispose();
        }
      },
    );

    for (final brightness in Brightness.values) {
      testWidgets(
        '${platform.name} ${brightness.name} PIN restores native empty slots and raised keys',
        (tester) async {
          final shadows = debugDisableShadows;
          debugDisableShadows = false;
          addTearDown(() => debugDisableShadows = shadows);
          await mount(
            tester,
            platform,
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                VaultPinDots(length: 2),
                SizedBox(height: 24),
                VaultPinKeypad(
                  enabled: true,
                  canDelete: true,
                  onDigit: _ignoreDigit,
                  onDelete: _ignoreDelete,
                ),
              ],
            ),
            brightness: brightness,
          );
          final dots = tester.getRect(find.byType(VaultPinDots));
          // These solid colors are sampled from the accepted design/native role.
          expect(
            await _pixel(
              tester,
              boundary,
              Offset(dots.left + 71, dots.center.dy),
            ),
            brightness == Brightness.light
                ? const Color(0xffe1e1e1)
                : const Color(0xff393e3e),
          );
          final key = tester.getRect(
            find.ancestor(
              of: find.text('1'),
              matching: find.byType(InkResponse),
            ),
          );
          final shadow = await _pixel(
            tester,
            boundary,
            Offset(key.center.dx, key.bottom + 4),
          );
          final background = await _pixel(tester, boundary, const Offset(1, 1));
          expect(
            shadow.toARGB32() == background.toARGB32(),
            brightness == Brightness.dark,
          );
          final deleteKey = find.byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.identifier == 'vault.credential.pin.delete',
          );
          final delete = tester.getRect(deleteKey);
          expect(find.text('⌫'), findsNothing);
          if (platform == TargetPlatform.iOS) {
            final image = find.descendant(
              of: deleteKey,
              matching: find.byType(Image),
            );
            expect(tester.getSize(image), const Size(107 / 3, 88 / 3));
          } else {
            expect(
              find.descendant(of: deleteKey, matching: find.byType(Image)),
              findsNothing,
            );
          }
          expect(
            (await _pixel(
              tester,
              boundary,
              Offset(delete.center.dx, delete.bottom + 4),
            )).toARGB32(),
            background.toARGB32(),
          );
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        '${platform.name} ${brightness.name} error outline preserves password input and focus',
        (tester) async {
          final input = VaultPasswordController();
          final focus = FocusNode();
          addTearDown(input.dispose);
          addTearDown(focus.dispose);
          var error = false;
          late StateSetter update;
          await mount(
            tester,
            platform,
            StatefulBuilder(
              builder: (_, setState) {
                update = setState;
                return VaultSecretTextField(
                  label: 'Confirm password',
                  controller: input,
                  focusNode: focus,
                  enabled: true,
                  error: error,
                );
              },
            ),
            brightness: brightness,
          );
          await type(tester);
          final field = find.descendant(
            of: find.byType(VaultSecretTextField),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Container && widget.decoration is ShapeDecoration,
            ),
          );
          final bounds = tester.getRect(field);
          final clients = tester.testTextInput.log
              .where((call) => call.method == 'TextInput.setClient')
              .length;
          update(() => error = true);
          await tester.pump();
          final c = tester.element(find.byType(VaultSecretTextField)).colors;
          expect(
            await _pixel(
              tester,
              boundary,
              Offset(bounds.center.dx, bounds.top + 1),
            ),
            c.danger,
          );
          expect(focus.hasFocus, isTrue);
          expect(input.length, _fixture.length);
          expect(activeValue(tester).text, _fixture);
          expect(tester.testTextInput.hasAnyClients, isTrue);
          expect(tester.testTextInput.setClientArgs!['obscureText'], isTrue);
          expect(tester.getRect(field), bounds);
          update(() => error = false);
          await tester.pump();
          expect(
            await _pixel(
              tester,
              boundary,
              Offset(bounds.center.dx, bounds.top + 1),
            ),
            c.ink,
          );
          expect(focus.hasFocus, isTrue);
          expect(input.length, _fixture.length);
          expect(
            tester.testTextInput.log
                .where((call) => call.method == 'TextInput.setClient')
                .length,
            clients,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '${platform.name} live rule guidance reads current input without transferring it',
      (tester) async {
        final input = VaultPasswordController();
        const empty = (
          length: false,
          letter: false,
          digit: false,
          symbol: false,
        );
        var notified = empty;
        var disposed = false;
        try {
          await mount(
            tester,
            platform,
            VaultSecretTextField(
              label: 'Password',
              controller: input,
              enabled: true,
              onChanged: () => notified = input.rules,
            ),
          );
          expect(input.rules, empty);
          await type(tester, 'Public1');
          expect(notified, (
            length: false,
            letter: true,
            digit: true,
            symbol: false,
          ));
          tester.testTextInput.enterText('Public1!');
          await tester.pump();
          expect(input.rules, (
            length: true,
            letter: true,
            digit: true,
            symbol: true,
          ));
          expect(notified, input.rules);
          expect(input.length, 8);
          expect(tester.testTextInput.hasAnyClients, isTrue);
          tester.testTextInput.enterText('12345678');
          await tester.pump();
          expect(input.rules, (
            length: true,
            letter: false,
            digit: true,
            symbol: false,
          ));
          tester.testTextInput.enterText('!!!!!!!!');
          await tester.pump();
          expect(input.rules, (
            length: true,
            letter: false,
            digit: false,
            symbol: true,
          ));
          input.clear();
          expect(input.rules, empty);
          tester.testTextInput.enterText('A' * 64);
          await tester.pump();
          expect(input.rules, (
            length: true,
            letter: true,
            digit: false,
            symbol: false,
          ));
          final bytes = input.takeBytes();
          expect(bytes.length, 64);
          bytes.fillRange(0, bytes.length, 0);
          expect(input.rules, empty);
          input.dispose();
          disposed = true;
          expect(input.rules, empty);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          if (!disposed) input.dispose();
        }
      },
    );

    for (final visibility in ['masked', 'shown', 'hidden again']) {
      testWidgets(
        '${platform.name} editing-key deletion works while $visibility',
        (tester) async {
          const sample = 'Public123!';
          final input = VaultPasswordController();
          var changes = 0;
          try {
            await mount(
              tester,
              platform,
              VaultSecretTextField(
                label: 'Password',
                controller: input,
                enabled: true,
                onChanged: () => changes++,
              ),
            );
            await type(tester, sample);
            if (visibility != 'masked') {
              await tester.tap(find.bySemanticsLabel('Show password'));
              await tester.pump();
            }
            if (visibility == 'hidden again') {
              await tester.tap(find.bySemanticsLabel('Hide password'));
              await tester.pump();
            }
            final before = changes;
            for (var i = 0; i < 5; i++) {
              if (platform == TargetPlatform.iOS) {
                // Stock iOS EditableText forwards hardware deletion to the IME.
                tester.testTextInput.updateEditingValue(
                  TextEditingValue(
                    text: sample.substring(0, sample.length - i - 1),
                    selection: TextSelection.collapsed(
                      offset: sample.length - i - 1,
                    ),
                  ),
                );
              } else {
                await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
              }
            }
            await tester.pump();
            expect(input.length, 5);
            expect(changes - before, 5);
            expect(activeValue(tester).selection.baseOffset, 5);
            final bytes = input.takeBytes();
            try {
              expect(bytes, sample.substring(0, 5).codeUnits);
            } finally {
              bytes.fillRange(0, bytes.length, 0);
            }
          } finally {
            await tester.pumpWidget(const SizedBox());
            input.dispose();
          }
        },
      );
    }

    testWidgets(
      '${platform.name} editing-key deletion honors platform edits and selection',
      (tester) async {
        const sample = 'Public123!';
        final input = VaultPasswordController();
        var changes = 0;
        try {
          await mount(
            tester,
            platform,
            VaultSecretTextField(
              label: 'Password',
              controller: input,
              enabled: true,
              onChanged: () => changes++,
            ),
          );
          await type(tester, sample);
          // IMEs may send complete replacement values instead of edit keys.
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'Public123',
              selection: TextSelection.collapsed(offset: 9),
            ),
          );
          await tester.pump();
          expect(input.length, 9);
          await tester.tap(find.bySemanticsLabel('Show password'));
          await tester.pump();
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'Public123',
              selection: TextSelection(baseOffset: 2, extentOffset: 6),
            ),
          );
          final before = changes;
          if (platform == TargetPlatform.iOS) {
            tester.testTextInput.updateEditingValue(
              const TextEditingValue(
                text: 'Pu123',
                selection: TextSelection.collapsed(offset: 2),
              ),
            );
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
          }
          await tester.pump();
          expect(input.length, 5);
          expect(changes - before, 1);
          expect(activeValue(tester).text, 'Pu123');
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'Pu123',
              selection: TextSelection.collapsed(offset: 0),
            ),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
          expect(input.length, 5, reason: 'Backspace at the start is a no-op');
          if (platform == TargetPlatform.iOS) {
            tester.testTextInput.updateEditingValue(
              const TextEditingValue(
                text: '123',
                selection: TextSelection.collapsed(offset: 0),
              ),
            );
          } else {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.delete);
            await tester.sendKeyRepeatEvent(LogicalKeyboardKey.delete);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.delete);
          }
          await tester.pump();
          expect(input.length, 3);
          expect(activeValue(tester).text, '123');
          await tester.tap(find.bySemanticsLabel('Hide password'));
          await tester.pump();
          // A masked IME replacement must still work after key-based edits.
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: '12',
              selection: TextSelection.collapsed(offset: 2),
            ),
          );
          await tester.pump();
          expect(input.length, 2);
          final bytes = input.takeBytes();
          try {
            expect(bytes, '12'.codeUnits);
            await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
            expect(input.isEmpty, isTrue);
            expect(tester.testTextInput.hasAnyClients, isFalse);
          } finally {
            bytes.fillRange(0, bytes.length, 0);
          }
        } finally {
          await tester.pumpWidget(const SizedBox());
          input.dispose();
        }
      },
    );

    testWidgets(
      '${platform.name} deliberate Show/Hide preserves password input privacy',
      (tester) async {
        final input = VaultPasswordController();
        final semantics = tester.ensureSemantics();
        try {
          await mount(
            tester,
            platform,
            SelectionArea(
              child: VaultSecretTextField(
                label: 'Password',
                controller: input,
                enabled: true,
              ),
            ),
          );
          await type(tester);
          expect(paintedValue(tester), isNot(_fixture));
          final show = tester.getSemantics(
            find.bySemanticsLabel('Show password'),
          );
          tester
              .renderObject(find.byType(Scaffold))
              .owner!
              .semanticsOwner!
              .performAction(show.id, SemanticsAction.tap);
          await tester.pump();
          expect(find.text(_fixture), findsOneWidget);
          expect(_semanticText(tester), isNot(contains(_fixture)));
          expect(
            SelectionContainer.maybeOf(tester.element(find.text(_fixture))),
            isNull,
          );
          expect(tester.testTextInput.setClientArgs!['obscureText'], isFalse);
          await tester.tap(find.bySemanticsLabel('Hide password'));
          await tester.pump();
          expect(paintedValue(tester), isNot(_fixture));
          await tester.tap(find.bySemanticsLabel('Show password'));
          await tester.pump();
          final bytes = input.takeBytes();
          bytes.fillRange(0, bytes.length, 0);
          await tester.pump();
          expect(paintedValue(tester), isNot(_fixture));
          expect(find.bySemanticsLabel('Show password'), findsOneWidget);
          expect(tester.testTextInput.hasAnyClients, isFalse);
        } finally {
          await tester.pumpWidget(const SizedBox());
          input.dispose();
          semantics.dispose();
        }
      },
    );

    testWidgets(
      '${platform.name} Next retains first field and transfers do not clear its successor',
      (tester) async {
        final first = VaultPasswordController();
        final second = VaultPasswordController();
        final firstFocus = FocusNode();
        final secondFocus = FocusNode();
        addTearDown(first.dispose);
        addTearDown(second.dispose);
        addTearDown(firstFocus.dispose);
        addTearDown(secondFocus.dispose);
        await mount(
          tester,
          platform,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              VaultSecretTextField(
                label: 'Password',
                controller: first,
                enabled: true,
                focusNode: firstFocus,
                textInputAction: TextInputAction.next,
                onSubmitted: secondFocus.requestFocus,
              ),
              VaultSecretTextField(
                label: 'Confirm password',
                controller: second,
                enabled: true,
                focusNode: secondFocus,
              ),
            ],
          ),
        );
        await tester.tap(find.byType(VaultSecretTextField).first);
        await tester.pump();
        tester.testTextInput.enterText(_fixture);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pump();
        expect(secondFocus.hasFocus, isTrue);
        expect(first.length, _fixture.length);
        tester.testTextInput.enterText('PublicConfirm2!');
        await tester.pump();
        final firstBytes = first.takeBytes();
        firstBytes.fillRange(0, firstBytes.length, 0);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(activeValue(tester).text, 'PublicConfirm2!');
        expect(second.length, 15);
        final secondBytes = second.takeBytes();
        secondBytes.fillRange(0, secondBytes.length, 0);
        await tester.pump();
        expect(first.isEmpty && second.isEmpty, isTrue);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${platform.name} action changes take effect on the next standard connection',
      (tester) async {
        final first = VaultPasswordController();
        final second = VaultPasswordController();
        addTearDown(first.dispose);
        addTearDown(second.dispose);
        var action = TextInputAction.next;
        late StateSetter update;
        await mount(
          tester,
          platform,
          StatefulBuilder(
            builder: (_, setState) {
              update = setState;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VaultSecretTextField(
                    label: 'Password',
                    controller: first,
                    enabled: true,
                    textInputAction: action,
                  ),
                  VaultSecretTextField(
                    label: 'Confirm password',
                    controller: second,
                    enabled: true,
                  ),
                ],
              );
            },
          ),
        );
        await tester.tap(find.byType(VaultSecretTextField).first);
        await tester.pump();
        tester.testTextInput.enterText(_fixture);
        update(() => action = TextInputAction.done);
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(
          tester.testTextInput.setClientArgs!['inputAction'],
          'TextInputAction.next',
        );
        expect(first.length, _fixture.length);
        tester.testTextInput.enterText('PublicAfterChange2!');
        expect(first.length, 'PublicAfterChange2!'.length);
        await tester.tap(find.byType(VaultSecretTextField).last);
        await tester.pump();
        tester.testTextInput.enterText('PublicConfirm2!');
        update(() => action = TextInputAction.go);
        await tester.pump();
        expect(
          tester.testTextInput.setClientArgs!['inputAction'],
          'TextInputAction.done',
        );
        expect(activeValue(tester).text, 'PublicConfirm2!');
        expect(second.length, 15);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${platform.name} Done without an admitted submission keeps editing',
      (tester) async {
        final input = VaultPasswordController();
        addTearDown(input.dispose);
        var actions = 0;
        await mount(
          tester,
          platform,
          VaultSecretTextField(
            label: 'Password',
            controller: input,
            enabled: true,
            onSubmitted: () => actions++,
          ),
        );
        await type(tester, 'Short');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(actions, 1);
        expect(input.length, 5);
        expect(tester.testTextInput.hasAnyClients, isTrue);
      },
    );

    testWidgets(
      '${platform.name} password config confines history and disables autofill and prediction',
      (tester) async {
        final input = VaultPasswordController();
        addTearDown(input.dispose);
        await mount(
          tester,
          platform,
          VaultSecretTextField(
            label: 'Password',
            controller: input,
            enabled: true,
          ),
        );
        await type(tester);
        final config = tester.testTextInput.setClientArgs!;
        expect(config['obscureText'], isTrue);
        expect(config['autocorrect'], isFalse);
        expect(config['enableSuggestions'], isFalse);
        expect(config['enableIMEPersonalizedLearning'], isFalse);
        expect(config['enableInlinePrediction'], isFalse);
        expect(config['enableInteractiveSelection'], isTrue);
        expect(config['smartDashesType'], '0');
        expect(config['smartQuotesType'], '0');
        expect(config['autofill'], isNull);
        expect(
          config['inputType'],
          containsPair(
            'name',
            platform == TargetPlatform.android
                ? 'TextInputType.text'
                : 'TextInputType.visiblePassword',
          ),
        );
        expect(find.byType(EditableText), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is UndoHistory<TextEditingValue>,
          ),
          findsOneWidget,
        );
        expect(paintedValue(tester), isNot(_fixture));
        expect(input.length, _fixture.length);
      },
    );

    testWidgets(
      '${platform.name} disabled password cannot attach or collect input',
      (tester) async {
        final input = VaultPasswordController();
        addTearDown(input.dispose);
        await mount(
          tester,
          platform,
          VaultSecretTextField(
            label: 'Password',
            controller: input,
            enabled: false,
          ),
        );
        await tester.tap(find.byType(VaultSecretTextField));
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(input.isEmpty, isTrue);
      },
    );

    for (final reveal in ['masked', 'shown', 'hidden']) {
      testWidgets(
        '${platform.name} focused password purpose semantics stay value-free when $reveal',
        (tester) async {
          final semantics = tester.ensureSemantics();
          final input = VaultPasswordController();
          try {
            await mount(
              tester,
              platform,
              VaultSecretTextField(
                label: 'Password',
                controller: input,
                enabled: true,
                identifier: 'fixture.password',
              ),
            );
            final node = tester.getSemantics(find.bySemanticsLabel('Password'));
            final data = node.getSemanticsData();
            expect(data.value, isEmpty);
            tester
                .renderObject(find.byType(Scaffold))
                .owner!
                .semanticsOwner!
                .performAction(node.id, SemanticsAction.tap);
            await tester.pump();
            expect(tester.testTextInput.hasAnyClients, isTrue);
            tester.testTextInput.enterText(_fixture);
            await tester.pump();
            for (final label in [
              if (reveal != 'masked') 'Show password',
              if (reveal == 'hidden') 'Hide password',
            ]) {
              final control = tester.getSemantics(find.bySemanticsLabel(label));
              tester
                  .renderObject(find.byType(Scaffold))
                  .owner!
                  .semanticsOwner!
                  .performAction(control.id, SemanticsAction.tap);
              await tester.pump();
            }
            final active = tester
                .getSemantics(find.bySemanticsLabel('Password'))
                .getSemanticsData();
            // iOS delegates a focused text-field node to the native input view,
            // whose value can bypass an empty Dart semantics value.
            expect(active.flagsCollection.isTextField, isFalse);
            expect(active.flagsCollection.isButton, isTrue);
            expect(active.flagsCollection.isFocused, ui.Tristate.isTrue);
            expect(active.hasAction(SemanticsAction.tap), isTrue);
            expect(active.identifier, 'fixture.password');
            expect(active.value, isEmpty);
            expect(
              tester.testTextInput.setClientArgs!['obscureText'],
              reveal != 'shown',
            );
            expect(_semanticText(tester), isNot(contains(_fixture)));
          } finally {
            await tester.pumpWidget(const SizedBox());
            input.dispose();
            semantics.dispose();
          }
        },
      );
    }

    testWidgets(
      '${platform.name} rejects oversized/non-ASCII input without repair',
      (tester) async {
        final input = VaultPasswordController();
        addTearDown(input.dispose);
        await mount(
          tester,
          platform,
          VaultSecretTextField(
            label: 'Password',
            controller: input,
            enabled: true,
          ),
        );
        await type(tester);
        for (final invalid in ['A' * 65, ' public1! ', 'Public1!é']) {
          tester.testTextInput.enterText(invalid);
          await tester.pump();
          expect(input.length, _fixture.length);
          expect(activeValue(tester).text, _fixture);
        }
        final bytes = input.takeBytes();
        expect(bytes, _fixture.codeUnits);
        bytes.fillRange(0, bytes.length, 0);
      },
    );

    testWidgets(
      '${platform.name} submission transfers once and rejects late editor input',
      (tester) async {
        final input = VaultPasswordController();
        addTearDown(input.dispose);
        Uint8List? submitted;
        await mount(
          tester,
          platform,
          VaultSecretTextField(
            label: 'Password',
            controller: input,
            enabled: true,
            onSubmitted: () => submitted = input.takeBytes(),
          ),
        );
        await type(tester);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(submitted, _fixture.codeUnits);
        submitted!.fillRange(0, submitted!.length, 0);
        expect(input.isEmpty, isTrue);
        expect(input.takeBytes(), isEmpty);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        await tester.tap(find.byType(VaultSecretTextField));
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isFalse);
      },
    );

    testWidgets(
      '${platform.name} clear then undo/redo cannot restore old input',
      (tester) async {
        final input = VaultPasswordController();
        addTearDown(input.dispose);
        await mount(
          tester,
          platform,
          VaultSecretTextField(
            label: 'Password',
            controller: input,
            enabled: true,
          ),
        );
        await type(tester);
        await tester.pump(const Duration(milliseconds: 700));
        input.clear();
        await tester.pump();
        final modifier = platform == TargetPlatform.iOS
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(modifier);
        final editor = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        editor.performSelector('undo:');
        editor.performSelector('redo:');
        await tester.pump(const Duration(seconds: 1));
        expect(input.isEmpty, isTrue);
        expect(activeValue(tester).text, isEmpty);
        expect(tester.testTextInput.editingState!['composingBase'], -1);
        expect(tester.testTextInput.editingState!['selectionBase'], 0);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is UndoHistory<TextEditingValue>,
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('${platform.name} copy cut paste never access clipboard', (
      tester,
    ) async {
      final input = VaultPasswordController();
      addTearDown(input.dispose);
      await mount(
        tester,
        platform,
        VaultSecretTextField(
          label: 'Password',
          controller: input,
          enabled: true,
        ),
      );
      await type(tester);
      final modifier = platform == TargetPlatform.iOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      for (final key in [
        LogicalKeyboardKey.keyA,
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyX,
        LogicalKeyboardKey.keyV,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.sendKeyUpEvent(modifier);
      expect(
        clipboardCalls.where((call) => call != 'Clipboard.hasStrings'),
        isEmpty,
      );
      expect(input.length, _fixture.length);
    });

    testWidgets(
      '${platform.name} long password scrolls the caret without restoring offsets',
      (tester) async {
        final input = VaultPasswordController();
        addTearDown(input.dispose);
        await mount(
          tester,
          platform,
          VaultSecretTextField(
            label: 'Password',
            controller: input,
            enabled: true,
          ),
          width: 320,
        );
        await type(tester, 'A' * 64);
        await tester.pumpAndSettle();
        final scroll = tester
            .state<ScrollableState>(
              find.descendant(
                of: find.byType(EditableText),
                matching: find.byType(Scrollable),
              ),
            )
            .position;
        expect(scroll.keepScrollOffset, isFalse);
        expect(scroll.pixels, greaterThan(0));
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: 'A' * 64,
            selection: const TextSelection.collapsed(offset: 0),
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();
        expect(scroll.pixels, 0);
        input.clear();
        await tester.pump();
        expect(input.isEmpty, isTrue);
      },
    );

    testWidgets(
      '${platform.name} platform close keeps the mounted draft without reattaching or closing its successor',
      (tester) async {
        final first = VaultPasswordController();
        final second = VaultPasswordController();
        addTearDown(first.dispose);
        addTearDown(second.dispose);
        var current = first;
        late StateSetter update;
        await mount(
          tester,
          platform,
          StatefulBuilder(
            builder: (_, setState) {
              update = setState;
              return VaultSecretTextField(
                label: 'Password',
                controller: current,
                enabled: true,
              );
            },
          ),
        );
        await type(tester);
        final oldClient =
            (tester.testTextInput.log
                    .lastWhere((call) => call.method == 'TextInput.setClient')
                    .arguments
                as List<dynamic>)[0];
        tester.testTextInput.closeConnection();
        await tester.pump();
        expect(first.length, _fixture.length);
        tester.testTextInput.log.clear();
        await _platformTextCall(
          tester,
          'TextInputClient.requestExistingInputState',
          null,
        );
        expect(
          tester.testTextInput.log.where(
            (call) => call.method == 'TextInput.setClient',
          ),
          isEmpty,
        );
        update(() => current = second);
        await tester.pump();
        await type(tester);
        await _platformTextCall(tester, 'TextInputClient.onConnectionClosed', [
          oldClient,
        ]);
        await _platformTextCall(tester, 'TextInputClient.updateEditingState', [
          oldClient,
          const TextEditingValue(text: 'LatePublic3!').toJSON(),
        ]);
        expect(second.length, _fixture.length);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(activeValue(tester).text, _fixture);
        expect(tester.takeException(), isNull);
      },
    );

    for (final interruption in [
      'disable',
      'background',
      'replace',
      'remove',
      'dispose-first',
    ]) {
      testWidgets(
        '${platform.name} $interruption clears input and closes keyboard',
        (tester) async {
          final input = VaultPasswordController();
          final replacement = VaultPasswordController();
          addTearDown(() {
            if (interruption != 'dispose-first') input.dispose();
          });
          addTearDown(replacement.dispose);
          var enabled = true;
          var current = input;
          late StateSetter update;
          await mount(
            tester,
            platform,
            StatefulBuilder(
              builder: (_, setState) {
                update = setState;
                return VaultSecretTextField(
                  label: 'Password',
                  controller: current,
                  enabled: enabled,
                );
              },
            ),
          );
          await type(tester);
          switch (interruption) {
            case 'disable':
              update(() => enabled = false);
            case 'background':
              binding.handleAppLifecycleStateChanged(
                AppLifecycleState.inactive,
              );
              binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
              binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
            case 'replace':
              update(() => current = replacement);
            case 'dispose-first':
              input.dispose();
              await tester.pumpWidget(const SizedBox());
            case 'remove':
              await tester.pumpWidget(const SizedBox());
          }
          await tester.pump();
          expect(input.isEmpty, isTrue);
          expect(tester.testTextInput.hasAnyClients, isFalse);
          if (interruption == 'background') {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            await tester.pump();
            await tester.tap(find.byType(VaultSecretTextField));
            await tester.pump();
            expect(tester.testTextInput.hasAnyClients, isFalse);
          }
          if (interruption == 'replace') {
            await type(tester, 'NewPublic2!');
            expect(replacement.length, 11);
            expect(input.isEmpty, isTrue);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '${platform.name} PIN uses feedback-off keys and no text connection',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final digits = <int>[];
        var deletes = 0;
        try {
          await mount(
            tester,
            platform,
            VaultPinKeypad(
              enabled: true,
              autofocus: true,
              canDelete: true,
              onDigit: digits.add,
              onDelete: () => deletes++,
            ),
          );
          for (final key in tester.widgetList<InkResponse>(
            find.byType(InkResponse),
          )) {
            expect(key.enableFeedback, isFalse);
            expect(key.canRequestFocus, isFalse);
          }
          await tester.tap(find.text('1'));
          final node = tester.getSemantics(find.bySemanticsLabel('2'));
          tester
              .renderObject(find.byType(Scaffold))
              .owner!
              .semanticsOwner!
              .performAction(node.id, SemanticsAction.tap);
          final focus = tester.widget<Focus>(
            find
                .ancestor(
                  of: find.byType(LayoutBuilder).last,
                  matching: find.byType(Focus),
                )
                .first,
          );
          // One value-free parent focus handles physical keys; keys never focus.
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
          await tester.sendKeyEvent(LogicalKeyboardKey.numpad4);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
          expect(focus.includeSemantics, isFalse);
          expect(digits, [1, 2, 3, 4]);
          expect(deletes, 1);
          expect(tester.testTextInput.hasAnyClients, isFalse);
          expect(
            events.where(
              (dynamic event) =>
                  event is Map &&
                  ['tap', 'focus', 'selected'].contains(event['type']),
            ),
            isEmpty,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets('${platform.name} disabled PIN has no callbacks', (
      tester,
    ) async {
      var calls = 0;
      await mount(
        tester,
        platform,
        VaultPinKeypad(
          enabled: false,
          canDelete: true,
          onDigit: (_) => calls++,
          onDelete: () => calls++,
        ),
      );
      await tester.tap(find.text('1'));
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.identifier == 'vault.credential.pin.delete',
        ),
      );
      expect(calls, 0);
      expect(tester.testTextInput.hasAnyClients, isFalse);
    });

    for (final brightness in Brightness.values) {
      for (final widthScale in [(375.0, 1.0), (320.0, 2.0), (768.0, 1.0)]) {
        testWidgets(
          '${platform.name} ${brightness.name} password ${widthScale.$1}/${widthScale.$2} public fixture',
          (tester) async {
            final input = VaultPasswordController();
            addTearDown(input.dispose);
            await mount(
              tester,
              platform,
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const VaultCredentialHeading(
                    instruction: 'Enter your password',
                    headline: 'To sign 1.25 ZEC',
                  ),
                  const SizedBox(height: 36),
                  VaultSecretTextField(
                    label: 'Password',
                    controller: input,
                    enabled: true,
                  ),
                ],
              ),
              width: widthScale.$1,
              scale: widthScale.$2,
              brightness: brightness,
            );
            await type(tester);
            expect(paintedValue(tester), isNot(_fixture));
            if (widthScale.$2 == 1) {
              expect(
                tester
                    .state<EditableTextState>(find.byType(EditableText))
                    .renderEditable
                    .localToGlobal(Offset.zero)
                    .dx,
                closeTo(
                  tester.getRect(find.byType(VaultSecretTextField)).left +
                      16 +
                      VaultStroke.outline,
                  1,
                ),
              );
            }
            expect(tester.takeException(), isNull);
            expect(paintedValue(tester), '•' * _fixture.length);
            if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                .isNotEmpty) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'signing-password-widgets',
                viewport: viewport,
                primaryControls: const [],
                evidence: const {
                  'scope': 'Unwired widget; obscured synthetic PublicFixture marker only; not native/OS protection evidence',
                },
              );
            }
          },
        );
        testWidgets(
          '${platform.name} ${brightness.name} signing ${widthScale.$1}/${widthScale.$2} public fixture',
          (tester) async {
            await mount(
              tester,
              platform,
              const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VaultCredentialHeading(
                    instruction: 'Enter your PIN',
                    headline: 'To sign 21,000,000.12345678 ZEC',
                  ),
                  SizedBox(height: 28),
                  VaultPinDots(length: 0),
                  SizedBox(height: 24),
                  VaultPinKeypad(
                    enabled: false,
                    onDigit: _ignoreDigit,
                    onDelete: _ignoreDelete,
                  ),
                ],
              ),
              width: widthScale.$1,
              scale: widthScale.$2,
              brightness: brightness,
            );
            expect(tester.takeException(), isNull);
            expect(
              tester.getRect(find.text('Enter your PIN')).bottom,
              lessThan(
                tester
                    .getRect(find.text('To sign 21,000,000.12345678 ZEC'))
                    .top,
              ),
            );
            final headingContext = tester.element(
              find.byType(VaultCredentialHeading),
            );
            expect(
              tester.widget<Text>(find.text('Enter your PIN')).style!.fontSize,
              headingContext.type.titleSmall.fontSize,
            );
            expect(
              tester
                  .widget<Text>(find.text('To sign 21,000,000.12345678 ZEC'))
                  .style!
                  .fontSize,
              headingContext.type.title.fontSize,
            );
            if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                .isNotEmpty) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'signing-pin-widgets',
                viewport: viewport,
                primaryControls: const [],
                evidence: const {
                  'scope': 'Unwired public widget specimen, not native admission or device protection evidence',
                },
              );
            }
          },
        );
      }
    }
  }
}

void _ignoreDigit(int _) {}
void _ignoreDelete() {}

Future<void> _platformTextCall(
  WidgetTester tester,
  String method,
  Object? arguments,
) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.textInput.name,
    SystemChannels.textInput.codec.encodeMethodCall(
      MethodCall(method, arguments),
    ),
    (_) {},
  );
  await tester.pump();
}

Future<Color> _pixel(
  WidgetTester tester,
  GlobalKey boundary,
  Offset point,
) async => (await tester.runAsync(() async {
  final render =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await render.toImage();
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final offset = (point.dy.round() * image.width + point.dx.round()) * 4;
  final color = Color.fromARGB(
    data.getUint8(offset + 3),
    data.getUint8(offset),
    data.getUint8(offset + 1),
    data.getUint8(offset + 2),
  );
  image.dispose();
  return color;
}))!;
