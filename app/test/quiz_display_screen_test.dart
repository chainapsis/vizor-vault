import 'dart:ui' show Tristate, CheckedState;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';
import 'package:vizor_vault/features/recovery/state/quiz_display_controller.dart';

import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/quiz_display_actor.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final size in [
      const Size(320, 640),
      const Size(375, 812),
      const Size(768, 1024),
      const Size(1024, 768),
    ]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('Q public fixture ${platform.name} $size x$scale', (
          tester,
        ) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final semantics = tester.ensureSemantics();
          final native = QuizDisplayActor();
          final quiz = QuizDisplayController(
            client: native,
            initial: quizFrame(),
            isCurrent: () => true,
            cancelNative: native.cancel,
            onFailure: (_) async => fail('valid fixture'),
            onComplete: (_) {},
          );
          await quiz.run();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light)
                  .copyWith(platform: platform),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: RepaintBoundary(
                key: boundary,
                child: QuizDisplayScreen(controller: quiz),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                  .isNotEmpty &&
              ((size.width == 375 && scale == 1) ||
                  (size.width == 320 && scale == 2))) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'quiz-${platform.name}',
              viewport: (
                name: '${size.width.toInt()}-x$scale',
                size: size,
                textScale: scale,
                brightness: Brightness.light,
              ),
              primaryControls: ['vault.quizDisplay.option.1'],
              evidence: {
                'source': 'public synthetic canaries; host render only',
              },
            );
          }
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.ready'),
            findsOneWidget,
          );
          expect(find.text('Select word 1'), findsOneWidget);
          expect(find.byType(EditableText), findsNothing);
          expect(find.byType(SelectableText), findsNothing);
          for (var i = 0; i < 5; i++) {
            final option = find.bySemanticsIdentifier(
              'vault.quizDisplay.option.${i + 1}',
            );
            final data = tester.getSemantics(option).getSemanticsData();
            expect(
              data.label,
              platform == TargetPlatform.iOS
                  ? quizCanaries[i]
                  : 'Option ${i + 1}',
            );
            expect(data.value, isEmpty);
            expect(data.hint, isEmpty);
            expect(data.tooltip, isEmpty);
            expect(data.flagsCollection.isEnabled, Tristate.none);
            expect(data.flagsCollection.isSelected, Tristate.none);
            expect(data.flagsCollection.isChecked, CheckedState.none);
            expect(data.hasAction(SemanticsAction.tap), isTrue);
          }
          expect(tester.takeException(), isNull);
          final owner = quiz.choices!;
          quiz.retire();
          await tester.pump();
          expect(owner.disposed, isTrue);
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.option.1'),
            findsNothing,
          );
          for (final canary in quizCanaries) {
            expect(find.text(canary), findsNothing);
          }
          await tester.pumpWidget(const SizedBox());
          quiz.dispose();
          await native.dispose();
          semantics.dispose();
        });
      }
    }
    for (final feedback in QuizFeedback.values) {
      testWidgets(
        'Q ${platform.name} ${feedback.name} feedback changes paint without option AX state',
        (tester) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          final semantics = tester.ensureSemantics();
          final native = QuizDisplayActor()..feedback = feedback;
          final quiz = QuizDisplayController(
            client: native,
            initial: quizFrame(),
            isCurrent: () => true,
            cancelNative: native.cancel,
            onFailure: (_) async => fail('valid feedback'),
            onComplete: (_) {},
          );
          await quiz.run();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light)
                  .copyWith(platform: platform),
              home: QuizDisplayScreen(controller: quiz),
            ),
          );
          await tester.pumpAndSettle();
          final option = find.bySemanticsIdentifier(
            'vault.quizDisplay.option.1',
          );
          final before = tester.getSemantics(option).getSemanticsData();
          await tester.tap(option);
          await tester.pump();
          await tester.tap(option);
          await tester.pump();
          expect(native.answers, 1);
          final after = tester.getSemantics(option).getSemanticsData();
          expect(after.label, before.label);
          expect(after.value, before.value);
          expect(after.hint, before.hint);
          expect(after.tooltip, before.tooltip);
          expect(after.flagsCollection, before.flagsCollection);
          expect(after.actions, before.actions);
          expect(quiz.answer?.feedback, feedback);
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.feedback'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.ready'),
            findsNothing,
          );
          await quiz.close();
          await tester.pump();
          await tester.pumpWidget(const SizedBox());
          quiz.dispose();
          await native.dispose();
          semantics.dispose();
        },
      );
    }
  }
}
