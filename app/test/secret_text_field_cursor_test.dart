import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';

import 'support/design_capture.dart';
import 'support/ime_composition.dart';

TextInputClient _client(WidgetTester tester) =>
    tester.state(find.byType(VaultSecretTextField)) as TextInputClient;
TextEditingValue _value(WidgetTester tester) =>
    _client(tester).currentTextEditingValue!;
int _sent(WidgetTester tester) => tester.testTextInput.log
    .where((call) => call.method == 'TextInput.setEditingState')
    .length;

Offset _position(WidgetTester tester, String painted, int offset) {
  final finder = find.text(painted);
  final text = tester.widget<Text>(finder);
  final painter = TextPainter(
    text: TextSpan(text: painted, style: text.style),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(tester.element(finder)),
  )..layout();
  try {
    return tester.getTopLeft(finder) +
        Offset(
          painter.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dx,
          painter.height / 2,
        );
  } finally {
    painter.dispose();
  }
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  Future<VaultPasswordController> mount(
    WidgetTester tester,
    TargetPlatform platform,
    String purpose, {
    double scale = 1,
    bool useVaultKeyboard = false,
    VoidCallback? backspace,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final controller = switch (purpose) {
      'extra' => VaultPasswordController.passphraseAccount(),
      'recovery' => VaultPasswordController.recoveryWord(),
      _ => VaultPasswordController(),
    };
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      debugDefaultTargetPlatformOverride = null;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: VaultSecretTextField(
                  label: 'Password',
                  controller: controller,
                  enabled: true,
                  useVaultKeyboard: useVaultKeyboard,
                  onEmptyBackspace: backspace,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(VaultSecretTextField));
    await tester.pump();
    return controller;
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('$platform app password keeps secure input', (tester) async {
      await mount(tester, platform, 'password');
      final config = tester.testTextInput.setClientArgs!;
      expect(config['obscureText'], isTrue);
      expect(
        config['inputType'],
        (platform == TargetPlatform.iOS
                ? TextInputType.visiblePassword
                : TextInputType.text)
            .toJson(),
      );
    });

    if (platform == TargetPlatform.iOS) {
      testWidgets(
        'iOS passphrase allows an IME edit but no lasting selection',
        (tester) async {
          await mount(tester, platform, 'extra');
          tester.testTextInput.enterText('안ㄴ');
          await tester.pump();
          final client = _client(tester);
          final selected = _value(tester).copyWith(
            selection: const TextSelection(baseOffset: 0, extentOffset: 2),
          );
          final before = _sent(tester);
          client.updateEditingValue(selected);
          expect(_sent(tester), before);
          client.updateEditingValue(
            const TextEditingValue(
              selection: TextSelection.collapsed(offset: 0),
            ),
          );
          tester.testTextInput.enterText('안');
          tester.testTextInput.enterText('안녀');
          await tester.pump();
          expect(_value(tester).text, '안녀');
          expect(_sent(tester), before);
          client.updateEditingValue(
            _value(tester).copyWith(selection: selected.selection),
          );
          await tester.pump();
          expect(
            _value(tester).selection,
            const TextSelection.collapsed(offset: 2),
          );
          expect(_sent(tester), before + 1);
          expect(find.text('••'), findsOneWidget);
          expect(find.text('안녀'), findsNothing);
        },
      );
    }

    for (final (label, steps, expected) in const [
      ('Korean', hangulSequence, '한글'),
      ('Japanese', japaneseSequence, '日本'),
      ('Chinese', chineseSequence, '中文'),
      ('accented', accentedSequence, 'éá'),
    ]) {
      testWidgets(
        // Inject Dart editing values. KoreanKeyboardTests in AppFlowUITests.swift
        // exercises replacement ranges with the UIKit software keyboard.
        'Dart passphrase editor accepts $label composing values without echo ($platform policy)',
        (tester) async {
          final controller = await mount(tester, platform, 'extra');
          await composeImeSequence(tester, () => _value(tester), steps);
          final config = tester.testTextInput.setClientArgs!;
          expect(config['inputType'], TextInputType.text.toJson());
          expect(config['obscureText'], platform == TargetPlatform.android);
          expect(find.text('•' * controller.length), findsOneWidget);
          expect(find.text(expected), findsNothing);
          expect(config['autocorrect'], isFalse);
          expect(config['enableSuggestions'], isFalse);
          expect(config['enableInlinePrediction'], isFalse);
          expect(
            config['enableInteractiveSelection'],
            platform == TargetPlatform.iOS,
          );
          expect(config['enableIMEPersonalizedLearning'], isFalse);
          expect(config['autofill'], isNull);
          final bytes = controller.takeBytes();
          try {
            expect(bytes, utf8.encode(expected));
          } finally {
            bytes.fillRange(0, bytes.length, 0);
          }
          expect(controller.isEmpty, isTrue);
          expect(tester.testTextInput.hasAnyClients, isFalse);
        },
      );
    }

    testWidgets(
      '$platform repeated edits skip rebuilds but corrections still sync',
      (tester) async {
        final controller = await mount(tester, platform, 'extra');
        tester.testTextInput.enterText('한');
        await tester.pump();
        final mask = tester.widget<Text>(find.text('•'));
        final initial = _sent(tester);
        var notifications = 0;
        controller.addListener(() => notifications++);
        tester.testTextInput.updateEditingValue(_value(tester));
        await tester.pump();
        expect(notifications, 0);
        expect(tester.widget<Text>(find.text('•')), same(mask));
        final composing = _value(tester)
            .copyWith(composing: const TextRange(start: 0, end: 1));
        tester.testTextInput.updateEditingValue(composing);
        await tester.pump();
        expect(controller.isComposing, isTrue);
        expect(notifications, 1);
        expect(tester.widget<Text>(find.text('•')), same(mask));
        expect(_sent(tester), initial);
        _client(tester).updateEditingValue(
          composing.copyWith(
            selection: const TextSelection.collapsed(offset: 2),
          ),
        );
        expect(_value(tester), composing);
        expect(_sent(tester), initial + 1);
        expect(notifications, 1);
      },
    );

    testWidgets(
      '$platform Vault keyboard keeps the caret in view without an IME',
      (tester) async {
        final controller = await mount(
          tester,
          platform,
          'password',
          scale: 2,
          useVaultKeyboard: true,
        );
        final viewport = find.descendant(
          of: find.byType(VaultSecretTextField),
          matching: find.byType(SingleChildScrollView),
        );
        final caret = find.descendant(
          of: viewport,
          matching: find.byType(Positioned),
        );
        Future<void> expectCaretVisible() async {
          await tester.pump();
          await tester.pump();
          final bounds = tester.getRect(viewport);
          final cursor = tester.getRect(caret);
          expect(cursor.left, greaterThanOrEqualTo(bounds.left - 0.01));
          expect(cursor.right, lessThanOrEqualTo(bounds.right + 0.01));
          expect(tester.testTextInput.hasAnyClients, isFalse);
        }

        for (var i = 0; i < 60; i++) {
          expect(controller.editPassword(0x57), isTrue);
        }
        await expectCaretVisible();
        await tester.tap(find.bySemanticsLabel('Show password'));
        await expectCaretVisible();
        expect(controller.editPassword(0x57), isTrue);
        await expectCaretVisible();
        expect(controller.editPassword(null), isTrue);
        await expectCaretVisible();
      },
    );

    for (final purpose in ['password', 'extra', 'recovery']) {
      for (final revealed in [false, true]) {
        testWidgets('$platform $purpose tap and held drag, reveal $revealed', (
          tester,
        ) async {
          await mount(tester, platform, purpose, scale: 1.4);
          final fixture = purpose == 'recovery' ? 'abandon' : 'Public123!';
          tester.testTextInput.enterText(fixture);
          await tester.pump();
          if (revealed && purpose != 'recovery') {
            await tester.tap(find.bySemanticsLabel('Show password'));
            await tester.pump();
          }
          final painted = revealed || purpose == 'recovery'
              ? fixture
              : '•' * fixture.length;
          final bounds = tester.getRect(find.byType(VaultSecretTextField));
          await tester.tapAt(_position(tester, painted, 2));
          await tester.pump();
          expect(
            _value(tester).selection,
            const TextSelection.collapsed(offset: 2),
          );
          expect(tester.testTextInput.isVisible, isTrue);
          final gesture = await tester.startGesture(
            _position(tester, painted, 3),
          );
          await tester.pump(
            kLongPressTimeout + const Duration(milliseconds: 1),
          );
          await gesture.moveTo(_position(tester, painted, 5));
          await tester.pump();
          await gesture.up();
          expect(
            _value(tester).selection,
            const TextSelection.collapsed(offset: 5),
          );
          expect(_value(tester).composing, TextRange.empty);
          expect(tester.getRect(find.byType(VaultSecretTextField)), bounds);
          expect(find.byType(EditableText), findsNothing);
          expect(find.byType(SelectableRegion), findsNothing);
          expect(find.text('Copy'), findsNothing);
          if (purpose != 'recovery') {
            await tester.tap(
              find.bySemanticsLabel(
                revealed ? 'Hide password' : 'Show password',
              ),
            );
            await tester.pump();
            expect(_value(tester).selection.extentOffset, 5);
          }
        });
      }

      testWidgets(
        '$platform $purpose accepted keyboard values are not echoed',
        (tester) async {
          var backspaces = 0;
          await mount(tester, platform, purpose, backspace: () => backspaces++);
          final initial = _sent(tester);
          final fixture = purpose == 'recovery' ? 'abandon' : 'Public123!';
          tester.testTextInput.enterText(fixture);
          await tester.pump();
          expect(_sent(tester), initial);
          final upstream = _value(tester).copyWith(
            selection: _value(tester).selection
                .copyWith(affinity: TextAffinity.upstream, isDirectional: true),
          );
          tester.testTextInput.updateEditingValue(upstream);
          await tester.pump();
          expect(_value(tester), upstream);
          expect(_sent(tester), initial);
          tester.testTextInput.updateEditingValue(upstream);
          await tester.pump();
          expect(_sent(tester), initial);
          await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
          expect(_sent(tester), initial + 1);
          expect(_value(tester).text.length, fixture.length - 1);
          if (purpose == 'recovery') {
            tester.testTextInput.enterText('');
            final before = _sent(tester);
            tester.testTextInput.updateEditingValue(_value(tester));
            expect(backspaces, 1);
            expect(_sent(tester), before);
          }
        },
      );
    }

    testWidgets(
      '$platform plain horizontal swipe scrolls without moving caret',
      (tester) async {
        await mount(tester, platform, 'password');
        tester.testTextInput.enterText('A' * 64);
        await tester.pumpAndSettle();
        final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
        final original = scroll.position.pixels;
        final caret = _value(tester).selection;
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(120, 0),
        );
        await tester.pumpAndSettle();
        expect(scroll.position.pixels, lessThan(original));
        expect(_value(tester).selection, caret);
      },
    );
  }

  for (final revealed in [false, true]) {
    testWidgets(
      'floating cursor previews graphemes and commits once, reveal $revealed',
      (tester) async {
        final controller = await mount(tester, TargetPlatform.iOS, 'extra');
        const fixture = 'A😀e\u0301Z';
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: fixture,
            selection: TextSelection.collapsed(offset: 0),
            composing: TextRange(start: 0, end: 1),
          ),
        );
        await tester.pump();
        if (revealed) {
          await tester.tap(find.bySemanticsLabel('Show password'));
          await tester.pump();
        }
        final painted = revealed ? fixture : '•' * fixture.length;
        final first = _position(tester, painted, 0);
        final end = _position(tester, painted, fixture.length);
        final sent = _sent(tester);
        final original = _value(tester);
        final client = _client(tester);
        client.updateFloatingCursor(
          RawFloatingCursorPoint(
            state: FloatingCursorDragState.Start,
            offset: Offset.zero,
          ),
        );
        // Overshoot the right edge, then reverse immediately by one character.
        client.updateFloatingCursor(
          RawFloatingCursorPoint(
            state: FloatingCursorDragState.Update,
            offset: const Offset(10000, 0),
          ),
        );
        await tester.pump();
        final caret = find.descendant(
          of: find.byType(VaultSecretTextField),
          matching: find.byWidgetPredicate(
            (w) => w is SizedBox && w.width == 2 && w.key is GlobalKey,
          ),
        );
        expect(tester.getTopLeft(caret).dx, closeTo(end.dx, 1));
        final reversal = end.dx - _position(tester, painted, 5).dx;
        client.updateFloatingCursor(
          RawFloatingCursorPoint(
            state: FloatingCursorDragState.Update,
            offset: Offset(10000 - reversal, 0),
          ),
        );
        await tester.pump();
        expect(
          tester.getTopLeft(caret).dx,
          closeTo(_position(tester, painted, 5).dx, 1),
        );
        expect(_value(tester), original);
        expect(_sent(tester), sent);
        client.updateFloatingCursor(
          RawFloatingCursorPoint(state: FloatingCursorDragState.End),
        );
        await tester.pump();
        expect(
          _value(tester).selection,
          const TextSelection.collapsed(offset: 5),
        );
        expect(controller.isComposing, isFalse);
        expect(_sent(tester), sent + 1);
        // A tap into a surrogate/combining sequence must land on a whole cluster.
        await tester.tapAt(_position(tester, painted, 2));
        await tester.pump();
        expect([1, 3], contains(_value(tester).selection.extentOffset));
        await tester.tapAt(_position(tester, painted, 4));
        await tester.pump();
        expect([3, 5], contains(_value(tester).selection.extentOffset));
        // Left-edge overshoot must also discard its excess distance.
        client.updateFloatingCursor(
          RawFloatingCursorPoint(
            state: FloatingCursorDragState.Start,
            offset: Offset.zero,
          ),
        );
        client.updateFloatingCursor(
          RawFloatingCursorPoint(
            state: FloatingCursorDragState.Update,
            offset: const Offset(-10000, 0),
          ),
        );
        client.updateFloatingCursor(
          RawFloatingCursorPoint(
            state: FloatingCursorDragState.Update,
            offset: Offset(
              -10000 + _position(tester, painted, 1).dx - first.dx,
              0,
            ),
          ),
        );
        client.updateFloatingCursor(
          RawFloatingCursorPoint(state: FloatingCursorDragState.End),
        );
        expect(_value(tester).selection.extentOffset, 1);
      },
    );
  }

  for (final purpose in ['extra', 'recovery']) {
    testWidgets(
      'rejected $purpose edit ends stale composition and rolls back once',
      (tester) async {
        final controller = await mount(tester, TargetPlatform.iOS, purpose);
        final fixture = purpose == 'extra' ? 'Public' : 'abandon';
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: fixture,
            selection: TextSelection.collapsed(offset: fixture.length),
            composing: TextRange(start: 0, end: fixture.length),
          ),
        );
        expect(controller.isComposing, isTrue);
        final before = _sent(tester);
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: purpose == 'extra' ? 'a' * 1025 : 'INVALID',
            selection: const TextSelection.collapsed(offset: 0),
          ),
        );
        expect(_value(tester).text, fixture);
        expect(controller.isComposing, isFalse);
        expect(_sent(tester), before + 1);
        expect(tester.testTextInput.editingState!['composingBase'], -1);
      },
    );
  }

  testWidgets(
    'floating cursor follows revealed right-to-left glyph positions',
    (tester) async {
      await mount(tester, TargetPlatform.iOS, 'extra');
      const fixture = 'ابجد';
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: fixture,
          selection: TextSelection.collapsed(offset: 0),
        ),
      );
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Show password'));
      await tester.pump();
      final movement =
          _position(tester, fixture, 3).dx - _position(tester, fixture, 0).dx;
      final client = _client(tester);
      client.updateFloatingCursor(
        RawFloatingCursorPoint(
          state: FloatingCursorDragState.Start,
          offset: Offset.zero,
        ),
      );
      client.updateFloatingCursor(
        RawFloatingCursorPoint(
          state: FloatingCursorDragState.Update,
          offset: Offset(movement, 0),
        ),
      );
      expect(_value(tester).selection.extentOffset, 0);
      client.updateFloatingCursor(
        RawFloatingCursorPoint(state: FloatingCursorDragState.End),
      );
      expect(_value(tester).selection.extentOffset, 3);
    },
  );
}
