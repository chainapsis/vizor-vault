import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';

import 'support/design_capture.dart';

final _caretPoints = <GlobalKey, Offset>{};

// Read the rendered caret, not the implementation's timer or opacity state.
Future<int> _pixel(
  WidgetTester tester,
  GlobalKey boundary, {
  bool beside = false,
}) async {
  // Focus notifications and caret scrolling can schedule the following frame.
  await tester.pump();
  final surface =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  // Sample above the mask dots so a glyph's overhang cannot look like a caret.
  if (find.byType(EditableText).evaluate().isNotEmpty) {
    final editor = tester.widget<EditableText>(find.byType(EditableText));
    final render = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    final selection = editor.controller.selection;
    final caret = render.getLocalRectForCaret(
      TextPosition(offset: selection.isValid ? selection.extentOffset : 0),
    );
    _caretPoints[boundary] = render.localToGlobal(
      caret.topLeft + const Offset(1, 2),
    );
  }
  final point =
      surface.globalToLocal(_caretPoints[boundary]!) +
      (beside ? const Offset(4, 0) : Offset.zero);
  return (await tester.runAsync(() async {
    final image = await surface.toImage();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final color = data.getUint32(
        (point.dy.floor() * image.width + point.dx.floor()) * 4,
      );
      data.buffer.asUint8List().fillRange(0, data.lengthInBytes, 0);
      return color;
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} extra-word caret blinks after keyboard setup',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        const channel = MethodChannel('com.keplr.vizor.vault/keyboard_toolbar');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (_) async => null,
        );
        final input = VaultPasswordController.extraWord();
        final focus = FocusNode();
        final boundary = GlobalKey();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          input.dispose();
          focus.dispose();
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          );
          debugDefaultTargetPlatformOverride = null;
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: RepaintBoundary(
              key: boundary,
              child: Scaffold(
                body: Center(
                  child: VaultSecretTextField(
                    label: 'Extra word',
                    controller: input,
                    enabled: true,
                    focusNode: focus,
                    showPasswordSuggestions: false,
                  ),
                ),
              ),
            ),
          ),
        );
        final background = await _pixel(tester, boundary, beside: true);
        focus.requestFocus();
        await tester.pump();
        await tester.pump();
        final visible = await _pixel(tester, boundary);
        expect(visible, isNot(background));
        await tester.pump(const Duration(milliseconds: 650));
        expect(await _pixel(tester, boundary), background);
        focus.unfocus();
        await tester.pump();
        expect(await _pixel(tester, boundary), background);
      },
    );

    for (final reducedMotion in [false, true]) {
      testWidgets(
        '${platform.name} caret follows platform blink with reduced motion $reducedMotion',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          final input = VaultPasswordController();
          final focus = FocusNode();
          final boundary = GlobalKey();
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            input.dispose();
            focus.dispose();
            debugDefaultTargetPlatformOverride = null;
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: MediaQuery(
                data: MediaQueryData(disableAnimations: reducedMotion),
                child: RepaintBoundary(
                  key: boundary,
                  child: Scaffold(
                    body: Center(
                      child: VaultSecretTextField(
                        label: 'Password',
                        controller: input,
                        enabled: true,
                        focusNode: focus,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          final background = await _pixel(tester, boundary, beside: true);
          expect(await _pixel(tester, boundary), background);
          focus.requestFocus();
          await tester.pump();
          final visible = await _pixel(tester, boundary);
          expect(visible, isNot(background));
          await tester.pump(const Duration(milliseconds: 500));
          expect(
            await _pixel(tester, boundary),
            platform == TargetPlatform.iOS ? visible : background,
          );
          await tester.pump(const Duration(milliseconds: 150));
          expect(await _pixel(tester, boundary), background);
          await tester.pump(const Duration(milliseconds: 350));
          expect(await _pixel(tester, boundary), visible);
          // Flutter's blinking text fields must not keep pumpAndSettle alive.
          await tester.pumpAndSettle(
            const Duration(milliseconds: 100),
            EnginePhase.sendSemanticsUpdate,
            const Duration(seconds: 2),
          );
        },
      );
    }

    testWidgets(
      '${platform.name} typing and cursor movement restart only caret painting',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final input = VaultPasswordController();
        final boundary = GlobalKey();
        final semantics = tester.ensureSemantics();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          input.dispose();
          debugDefaultTargetPlatformOverride = null;
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: RepaintBoundary(
                key: boundary,
                child: Scaffold(
                  body: Center(
                    child: VaultSecretTextField(
                      label: 'Password',
                      controller: input,
                      enabled: true,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.bySemanticsLabel('Password'));
          await tester.pump();
          const fixture = 'PublicFixture1!';
          tester.testTextInput.enterText(fixture);
          await tester.pump();
          final visible = await _pixel(tester, boundary);
          final editor = tester.widget<EditableText>(find.byType(EditableText));
          final inputMessages = tester.testTextInput.log.length;
          final publicNode = tester
              .getSemantics(find.bySemanticsLabel('Password'))
              .getSemanticsData();
          await tester.pump(const Duration(milliseconds: 650));
          expect(await _pixel(tester, boundary), isNot(visible));
          expect(
            tester.widget<EditableText>(find.byType(EditableText)),
            same(editor),
          );
          expect(tester.testTextInput.log.length, inputMessages);
          final afterBlink = tester
              .getSemantics(find.bySemanticsLabel('Password'))
              .getSemanticsData();
          expect(afterBlink.value, isEmpty);
          expect(afterBlink.toString(), publicNode.toString());
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: fixture,
              selection: TextSelection.collapsed(offset: 0),
            ),
          );
          await tester.pump();
          expect(await _pixel(tester, boundary), visible);
          await tester.pump(const Duration(milliseconds: 650));
          tester.testTextInput.enterText('${fixture}2');
          await tester.pump();
          expect(await _pixel(tester, boundary), visible);
        } finally {
          semantics.dispose();
        }
      },
    );

    for (final ending in ['unfocus', 'background', 'dispose']) {
      testWidgets('${platform.name} caret stops on $ending', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final input = VaultPasswordController();
        final focus = FocusNode();
        final boundary = GlobalKey();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          input.dispose();
          focus.dispose();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          debugDefaultTargetPlatformOverride = null;
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: RepaintBoundary(
              key: boundary,
              child: Scaffold(
                body: Center(
                  child: VaultSecretTextField(
                    label: 'Password',
                    controller: input,
                    enabled: true,
                    focusNode: focus,
                  ),
                ),
              ),
            ),
          ),
        );
        focus.requestFocus();
        await tester.pump();
        await _pixel(tester, boundary);
        if (ending == 'unfocus') {
          focus.unfocus();
        } else if (ending == 'background') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        } else {
          await tester.pumpWidget(const SizedBox.shrink());
        }
        await tester.pump();
        if (ending != 'dispose') {
          final background = await _pixel(tester, boundary, beside: true);
          expect(await _pixel(tester, boundary), background);
          await tester.pump(const Duration(milliseconds: 650));
          expect(await _pixel(tester, boundary), background);
          await tester.pump(const Duration(milliseconds: 500));
          expect(await _pixel(tester, boundary), background);
          if (ending == 'unfocus') {
            focus.requestFocus();
            await tester.pump();
            expect(await _pixel(tester, boundary), isNot(background));
            focus.unfocus();
            await tester.pump();
          }
        }
        await tester.pumpAndSettle(
          const Duration(milliseconds: 100),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 2),
        );
        expect(tester.takeException(), isNull);
        // The test binding also rejects any timer left pending at teardown.
      });
    }

    testWidgets('${platform.name} caret pauses with disabled tickers', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      final input = VaultPasswordController();
      final focus = FocusNode();
      final boundary = GlobalKey();
      var tickers = true;
      late StateSetter update;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        input.dispose();
        focus.dispose();
        debugDefaultTargetPlatformOverride = null;
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          home: StatefulBuilder(
            builder: (_, setState) {
              update = setState;
              return TickerMode(
                enabled: tickers,
                child: RepaintBoundary(
                  key: boundary,
                  child: Scaffold(
                    body: Center(
                      child: VaultSecretTextField(
                        label: 'Password',
                        controller: input,
                        enabled: true,
                        focusNode: focus,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      focus.requestFocus();
      await tester.pump();
      final visible = await _pixel(tester, boundary);
      update(() => tickers = false);
      await tester.pump();
      final hidden = await _pixel(tester, boundary);
      // The standard iOS editor freezes its current painted frame when muted.
      expect(hidden, platform == TargetPlatform.iOS ? visible : isNot(visible));
      await tester.pump(const Duration(milliseconds: 650));
      expect(await _pixel(tester, boundary), hidden);
      update(() => tickers = true);
      await tester.pump();
      expect(await _pixel(tester, boundary), visible);
    });
  }
}
