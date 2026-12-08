import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final extra in [false, true]) {
      testWidgets(
        '${platform.name} standard input moves its cursor and blocks export/history actions extra=$extra',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          final input = extra
              ? VaultPasswordController.extraWord()
              : VaultPasswordController();
          final focus = FocusNode();
          final semantics = tester.ensureSemantics();
          final clipboardCalls = <String>[];
          var submissions = 0;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async {
              if (call.method.startsWith('Clipboard.')) {
                clipboardCalls.add(call.method);
              }
              return null;
            },
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            input.dispose();
            focus.dispose();
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            );
            debugDefaultTargetPlatformOverride = null;
          });
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                home: Scaffold(
                  body: Padding(
                    padding: const EdgeInsets.all(24),
                    child: VaultSecretTextField(
                      label: 'Password',
                      controller: input,
                      focusNode: focus,
                      enabled: true,
                      showPasswordSuggestions: !extra,
                      onSubmitted: () => submissions++,
                    ),
                  ),
                ),
              ),
            );
            expect(find.byType(TextField), findsOneWidget);
            expect(find.text('Password'), findsOneWidget);
            await tester.tap(find.bySemanticsLabel('Password'));
            await tester.pump();
            tester.testTextInput.enterText('PublicFixture1!');
            await tester.pump();
            expect(find.text('Password'), findsNothing);
            final beforeLineBreak = input.value;
            tester.testTextInput.updateEditingValue(
              TextEditingValue(
                text: '${beforeLineBreak.text}\n',
                selection: TextSelection.collapsed(
                  offset: beforeLineBreak.text.length + 1,
                ),
              ),
            );
            await tester.pump();
            expect(input.value.text == beforeLineBreak.text, isTrue);
            expect(submissions, 0);
            for (final revealed in [false, true]) {
              if (revealed) {
                await tester.tap(find.bySemanticsLabel('Show password'));
                await tester.pump();
              }
              final editor = tester.state<EditableTextState>(
                find.byType(EditableText),
              );
              final render = editor.renderEditable;
              final target = editor.renderEditable.localToGlobal(
                const Offset(3, 10),
              );
              await tester.tapAt(target);
              await tester.pump();
              expect(input.selection.extentOffset, lessThan(input.length));
              if (platform == TargetPlatform.iOS) {
                input.selection = const TextSelection.collapsed(offset: 0);
                await tester.pump();
                editor.updateFloatingCursor(
                  RawFloatingCursorPoint(
                    state: FloatingCursorDragState.Start,
                    offset: Offset.zero,
                  ),
                );
                editor.updateFloatingCursor(
                  RawFloatingCursorPoint(
                    state: FloatingCursorDragState.Update,
                    offset: const Offset(50, 0),
                  ),
                );
                editor.updateFloatingCursor(
                  RawFloatingCursorPoint(
                    state: FloatingCursorDragState.End,
                    offset: Offset.zero,
                  ),
                );
                await tester.pumpAndSettle();
                expect(input.selection.extentOffset, greaterThan(0));
              }
              final before = input.value;
              input.selection = const TextSelection(
                baseOffset: 0,
                extentOffset: 3,
              );
              await tester.pump();
              final control = platform == TargetPlatform.iOS
                  ? LogicalKeyboardKey.metaLeft
                  : LogicalKeyboardKey.controlLeft;
              await tester.sendKeyDownEvent(control);
              for (final key in [
                LogicalKeyboardKey.keyC,
                LogicalKeyboardKey.keyX,
                LogicalKeyboardKey.keyV,
                LogicalKeyboardKey.keyZ,
              ]) {
                await tester.sendKeyEvent(key);
              }
              await tester.sendKeyUpEvent(control);
              for (final selector in [
                'copy:',
                'cut:',
                'paste:',
                'undo:',
                'redo:',
              ]) {
                editor.performSelector(selector);
              }
              await tester.pump();
              expect(
                clipboardCalls.where(
                  (method) => method != 'Clipboard.hasStrings',
                ),
                isEmpty,
              );
              expect(input.value.text == before.text, isTrue);
              expect(
                tester
                    .getSemantics(find.bySemanticsLabel('Password'))
                    .getSemanticsData()
                    .value,
                isEmpty,
              );
              expect(render.attached, isTrue);
            }
            final fields = tester.widget<TextField>(find.byType(TextField));
            expect(fields.autocorrect, isFalse);
            expect(fields.enableSuggestions, isFalse);
            expect(fields.enableIMEPersonalizedLearning, isFalse);
            expect(fields.contextMenuBuilder, isNull);
            expect(
              fields.autofillHints,
              platform == TargetPlatform.iOS && extra
                  ? [AutofillHints.oneTimeCode]
                  : isNull,
            );
            input.retire();
            await tester.pump();
            expect(input.isEmpty, isTrue);
            expect(find.byType(EditableText), findsNothing);
            expect(
              find.byWidgetPredicate(
                (widget) => widget is UndoHistory<TextEditingValue>,
              ),
              findsNothing,
            );
            expect(tester.testTextInput.hasAnyClients, isFalse);
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
    for (final scale in [1.0, 2.0, 3.0]) {
      testWidgets(
        '${platform.name} placeholder and submitted mask retain geometry at ${scale}x',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          tester.view
            ..devicePixelRatio = 1
            ..physicalSize = const Size(375, 812);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          final input = VaultPasswordController.extraWord();
          final focus = FocusNode();
          var retired = false;
          late StateSetter update;
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            input.dispose();
            focus.dispose();
            tester.view.reset();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
            debugDefaultTargetPlatformOverride = null;
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: StatefulBuilder(
                      builder: (_, state) {
                        update = state;
                        return retired
                            ? const VaultRetiredSecretField(
                                label: 'Confirm extra word',
                                obscuredLength: 3,
                              )
                            : VaultSecretTextField(
                                label: 'Confirm extra word',
                                controller: input,
                                focusNode: focus,
                                enabled: true,
                              );
                      },
                    ),
                  ),
                ),
              ),
            ),
          );
          final field = find.byType(VaultSecretTextField);
          final bounds = tester.getRect(field);
          final eye = tester.getRect(find.byIcon(VaultIcons.eye));
          final placeholder = tester.getRect(find.text('Confirm extra word'));
          expect(
            bounds.contains(placeholder.topLeft) &&
                bounds.contains(placeholder.bottomRight),
            isTrue,
          );
          expect(placeholder.center.dy, closeTo(eye.center.dy, .01));
          focus.requestFocus();
          await tester.pump();
          expect(find.text('Confirm extra word'), findsOneWidget);
          tester.testTextInput.enterText('A1!');
          await tester.pump();
          expect(find.text('Confirm extra word'), findsNothing);
          expect(tester.getRect(field), bounds);
          final editor = tester.state<EditableTextState>(
            find.byType(EditableText),
          );
          final line =
              editor.renderEditable.localToGlobal(Offset.zero) &
              editor.renderEditable.size;
          expect(line.center.dy, closeTo(eye.center.dy, .01));
          input.retire();
          update(() => retired = true);
          await tester.pump();
          expect(tester.getRect(find.byType(VaultRetiredSecretField)), bounds);
          final mask = tester.getRect(find.text('•••'));
          expect(mask.top, closeTo(line.top, .01));
          expect(mask.height, closeTo(line.height, .01));
          expect(tester.getRect(find.byIcon(VaultIcons.eye)), eye);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
