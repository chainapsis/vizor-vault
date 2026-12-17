import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/metal_knob.dart';
import 'package:vizor_vault/core/design/widgets/action_dock.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart' show Dock;
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/approval_caption_visibility.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const compactLargeTextViewport = (
    name: '320-568-200-light',
    size: Size(320, 568),
    textScale: 2.0,
    brightness: Brightness.light,
  );

  setUpAll(loadCaptureFonts);

  Widget subject({
    required String reviewBinding,
    required VoidCallback onCompleted,
    FocusNode? otherFocus,
    bool enabled = true,
    bool currentReviewAppearance = false,
    ApprovalTone tone = ApprovalTone.signing,
  }) => MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: Column(
        children: [
          SizedBox(
            width: 280,
            child: SlideToApprove(
              binding: reviewBinding,
              onCompleted: onCompleted,
              enabled: enabled,
              foundationAppearance: currentReviewAppearance,
              currentReviewAppearance: currentReviewAppearance,
              tone: tone,
              semanticsIdentifier: VaultSemanticIds.reviewApprove,
            ),
          ),
          if (otherFocus != null)
            TextButton(
              focusNode: otherFocus,
              onPressed: () {},
              child: const Text('Other action'),
            ),
        ],
      ),
    ),
  );

  Offset knobCenter(WidgetTester tester) =>
      tester.getCenter(find.byKey(const ValueKey('slide-to-approve-knob')));

  Offset completionPoint(WidgetTester tester) {
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    final knob = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-knob')),
    );
    return Offset(track.right - knob.width / 2 - 4, track.center.dy);
  }

  Future<TestGesture> startSlide(WidgetTester tester, {int pointer = 1}) =>
      tester.startGesture(knobCenter(tester), pointer: pointer);

  for (final brightness in Brightness.values) {
    testWidgets(
      'current review retains native paint and admission in $brightness',
      (tester) async {
        var approvals = 0;
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 342,
                  child: SlideToApprove(
                    foundationAppearance: true,
                    currentReviewAppearance: true,
                    binding: 'current-review',
                    label: 'Slide to send 1 ZEC',
                    presentationLabel: 'Slide to sign',
                    onCompleted: () => approvals++,
                  ),
                ),
              ),
            ),
          ),
        );
        final track = find.byKey(const ValueKey('slide-to-approve-control'));
        final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
        final label = find.byKey(const ValueKey('slide-to-approve-label'));
        final trail = find.byKey(const ValueKey('slide-to-approve-progress'));
        final bounds = tester.getRect(track);
        final colors = tester.element(track).colors;
        expect(bounds.height, 64);
        expect(tester.getSize(knob), const Size.square(56));
        expect(tester.getRect(knob).left, bounds.left + 4);
        expect(tester.getRect(label).center.dx, bounds.center.dx + 26);
        final caption = tester.widget<Text>(label);
        expect(caption.style?.fontSize, 16);
        expect(caption.style?.color, colors.inkSecondary);
        expect(caption.textSpan?.toPlainText(), 'Slide to sign');
        final decoration =
            tester.widget<DecoratedBox>(track).decoration as BoxDecoration;
        expect(decoration.color, colors.surfaceSunken);
        expect(decoration.borderRadius, BorderRadius.circular(28));
        expect(tester.getSize(trail).width, 0);
        expect(
          find.byKey(const ValueKey('slide-to-approve-shimmer')),
          findsNothing,
        );

        final outside = await tester.startGesture(bounds.center);
        await outside.moveTo(bounds.centerRight);
        await outside.up();
        expect(approvals, 0);
        final travel = bounds.width - 64;
        final incomplete = await startSlide(tester);
        await incomplete.moveBy(Offset(travel * .949, 0));
        await tester.pump();
        expect(tester.widget<MetalKnob>(knob).pressed, isFalse);
        final trailDecoration =
            tester
                    .widget<DecoratedBox>(
                      find.descendant(
                        of: trail,
                        matching: find.byType(DecoratedBox),
                      ),
                    )
                    .decoration
                as BoxDecoration;
        expect(
          trailDecoration.color,
          colors.primaryPressed.withValues(alpha: .14),
        );
        expect(find.text('Release to confirm'), findsNothing);
        await incomplete.up();
        await tester.pumpAndSettle();
        expect(approvals, 0);
        expect(tester.getRect(knob).left, bounds.left + 4);

        final complete = await startSlide(tester);
        await complete.moveBy(Offset(travel * .951, 0));
        await complete.up();
        expect(approvals, 1);
        await tester.pumpAndSettle();
        expect(tester.getRect(knob).right, bounds.right - 4);
        expect(tester.widget<MetalKnob>(knob).done, isTrue);
        expect(tester.getSize(trail).width, 0);
        expect(
          tester.getSemantics(find.byType(SlideToApprove)).label,
          'Slide to send 1 ZEC',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(approvals, 1);
        expect(tester.takeException(), isNull);
        semantics.dispose();
      },
    );
  }

  for (final currentReview in [false, true]) {
    testWidgets('review dock selects current appearance $currentReview', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            bottomNavigationBar: ReviewApprovalDock(
              foundationAppearance: true,
              currentReviewAppearance: currentReview,
              showCancel: false,
              binding: 'dock-appearance',
              onCompleted: () {},
              onCancel: () {},
            ),
          ),
        ),
      );
      expect(
        find.byType(VaultActionDock),
        currentReview ? findsOneWidget : findsNothing,
      );
      expect(find.byType(Dock), currentReview ? findsNothing : findsOneWidget);
      expect(
        tester
            .widget<SlideToApprove>(find.byType(SlideToApprove))
            .currentReviewAppearance,
        currentReview,
      );
      final track = tester.getRect(
        find.byKey(const ValueKey('slide-to-approve-control')),
      );
      expect(track.left, currentReview ? 76 : 24);
    });
  }

  testWidgets('current review cancels replaced and backgrounded intents', (
    tester,
  ) async {
    var approvals = 0;
    Widget current(String value) => subject(
      reviewBinding: value,
      currentReviewAppearance: true,
      onCompleted: () => approvals++,
    );
    await tester.pumpWidget(current('review-a'));
    var gesture = await startSlide(tester);
    await gesture.moveTo(completionPoint(tester));
    await tester.pumpWidget(current('review-b'));
    await gesture.up();
    await tester.pump();
    expect(approvals, 0);
    gesture = await startSlide(tester, pointer: 2);
    await gesture.moveTo(completionPoint(tester));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await gesture.up();
    await tester.pump();
    expect(approvals, 0);
    final fresh = await startSlide(tester, pointer: 3);
    await fresh.moveTo(completionPoint(tester));
    await fresh.up();
    await tester.pump();
    expect(approvals, 1);
  });

  testWidgets('current review large caption fits the narrow rounded track', (
    tester,
  ) async {
    configureCaptureViewport(tester, compactLargeTextViewport);
    for (final width in [126.0, 288.0]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: SlideToApprove(
                  binding: 'current-large-caption',
                  foundationAppearance: true,
                  currentReviewAppearance: true,
                  onCompleted: () {},
                ),
              ),
            ),
          ),
        ),
      );
      final track = tester.getRect(
        find.byKey(const ValueKey('slide-to-approve-control')),
      );
      final clip = RRect.fromRectAndRadius(track, const Radius.circular(28));
      final label = find.byKey(const ValueKey('slide-to-approve-label'));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: label, matching: find.byType(RichText)).first,
      );
      expect(
        visibleApprovalCaption(tester.widget<Text>(label)),
        'Slide to sign',
      );
      expect(paragraph.text.style?.fontSize, 16);
      expect(paragraph.textScaler.scale(16), 32);
      expect(paragraph.didExceedMaxLines, isFalse);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: 0,
          extentOffset: paragraph.text.toPlainText().length,
        ),
      );
      expect(boxes, isNotEmpty);
      for (final box in boxes) {
        final rect = box.toRect().shift(paragraph.localToGlobal(Offset.zero));
        for (final corner in [
          rect.topLeft,
          rect.topRight,
          rect.bottomLeft,
          rect.bottomRight,
        ]) {
          expect(
            clip.contains(corner),
            isTrue,
            reason: 'Caption box $rect must fit track $track',
          );
        }
      }
      expect(
        tester.getSize(find.byKey(const ValueKey('slide-to-approve-knob'))),
        const Size.square(56),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'foundation matches the source track and retains exact 95 percent admission',
    (tester) async {
      var approvals = 0;
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 342,
                child: SlideToApprove(
                  foundationAppearance: true,
                  binding: 'foundation-exact',
                  label: 'Slide to send 1 ZEC',
                  onCompleted: () => approvals++,
                ),
              ),
            ),
          ),
        ),
      );
      final track = find.byKey(const ValueKey('slide-to-approve-control'));
      final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
      final label = find.byKey(const ValueKey('slide-to-approve-label'));
      final trail = find.byKey(const ValueKey('slide-to-approve-progress'));
      final bounds = tester.getRect(track);
      expect(bounds.height, 64);
      expect(tester.getSize(knob), const Size.square(64));
      expect(tester.getRect(knob).left, bounds.left);
      expect(tester.getRect(label).center.dx, bounds.center.dx);
      expect(tester.widget<Text>(label).style?.fontSize, 17);
      expect(tester.getSize(trail), const Size(64, 64));
      final bar = tester.widget<DecoratedBox>(trail);
      expect(
        (bar.decoration as ShapeDecoration).color,
        tester.element(track).colors.primary,
      );
      // Starting on the lettering cannot become an approval, even at the end.
      final outside = await tester.startGesture(bounds.center);
      await outside.moveTo(bounds.centerRight);
      await outside.up();
      expect(approvals, 0);
      final travel = bounds.width - 64;
      final incomplete = await startSlide(tester);
      await incomplete.moveBy(Offset(travel * .94, 0));
      await tester.pump();
      expect(tester.widget<MetalKnob>(knob).pressed, isTrue);
      expect(find.text('Release to confirm'), findsNothing);
      await incomplete.up();
      await tester.pumpAndSettle();
      expect(approvals, 0);
      final complete = await startSlide(tester);
      await complete.moveBy(Offset(travel * .951, 0));
      await tester.pump();
      expect(find.text('Release to confirm'), findsNWidgets(2));
      expect(
        tester.getSemantics(find.byType(SlideToApprove)).label,
        'Slide to send 1 ZEC',
      );
      expect(approvals, 0);
      await complete.up();
      await tester.pumpAndSettle();
      expect(approvals, 1);
      expect(tester.getRect(knob).right, bounds.right);
      expect(tester.getSize(trail).width, bounds.width);
      expect(tester.widget<MetalKnob>(knob).done, isTrue);
      expect(
        tester.getSemantics(find.byType(SlideToApprove)),
        isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(approvals, 1);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  for (final width in [320.0, 900.0]) {
    testWidgets(
      'android foundation dock clears navigation with full caption at width $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.android,
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 1000),
                textScaler: TextScaler.linear(width == 320 ? 2 : 1),
                padding: const EdgeInsets.only(bottom: 34),
                viewPadding: const EdgeInsets.only(bottom: 34),
              ),
              child: Scaffold(
                bottomNavigationBar: ReviewApprovalDock(
                  foundationAppearance: true,
                  binding: 'foundation-dock',
                  showCancel: false,
                  label: 'Slide to send 142.22500001 ZEC',
                  summary: const Text('Summary'),
                  onCompleted: () {},
                  onCancel: () {},
                ),
              ),
            ),
          ),
        );
        final track = tester.getRect(
          find.byKey(const ValueKey('slide-to-approve-control')),
        );
        expect(find.byType(Dock), findsOneWidget);
        expect(track.left, 24);
        expect(track.right, width - 24);
        expect(track.bottom, 1000 - 34 - 16);
        expect(find.text('Summary'), findsOneWidget);
        final label = find.byKey(const ValueKey('slide-to-approve-label'));
        final text = tester.widget<Text>(label);
        expect(visibleApprovalCaption(text), 'Slide to send 142.22500001 ZEC');
        expect(text.maxLines, isNull);
        expect(text.overflow, isNull);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: label, matching: find.byType(RichText)).first,
        );
        expect(paragraph.text.style?.fontSize, 17);
        expect(paragraph.didExceedMaxLines, isFalse);
        final labelRect = tester.getRect(label);
        expect(labelRect.center.dx, track.center.dx);
        expect(track.contains(labelRect.topLeft), isTrue);
        expect(track.contains(labelRect.bottomRight), isTrue);
        if (width == 320) {
          expect(track.height, greaterThan(64));
          // A tall resting bar must not expose primary ink around the knob.
          expect(
            tester
                .getSize(
                  find.byKey(const ValueKey('slide-to-approve-progress')),
                )
                .width,
            0,
          );
          expect(
            find.byKey(const ValueKey('expanded-approval-bar-label')),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('dense approval keeps the compact action and X on one row', (
    tester,
  ) async {
    configureCaptureViewport(tester, compactLargeTextViewport, safeArea: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: const Text('Review content'),
          bottomNavigationBar: ReviewApprovalDock(
            binding: 'dense-review',
            label: 'Slide to send 0.002 ZEC',
            compactLabel: 'Send 0.002 ZEC',
            onCompleted: () {},
            onCancel: () {},
          ),
        ),
      ),
    );
    final slide = tester.getRect(find.byType(SlideToApprove));
    final cancel = tester.getRect(
      find.byKey(const ValueKey('review-cancel-request')),
    );
    expect(slide.width, 232);
    expect(cancel.center.dy, closeTo(slide.center.dy, 0.01));
    final label = find.byKey(const ValueKey('slide-to-approve-label'));
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: label, matching: find.byType(RichText)).first,
    );
    expect(
      visibleApprovalCaption(tester.widget<Text>(label)),
      'Slide to send 0.002 ZEC',
    );
    expect(paragraph.textScaler.scale(14), 28);
    expect(tester.takeException(), isNull);
  });

  testWidgets('approval progress replaces the inactive slide inside the dock', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          bottomNavigationBar: ReviewApprovalDock(
            binding: 'waiting-review',
            progressLabel: 'Enter this vault’s PIN or password',
            progressDescription: 'Approving shielding: 0.002 ZEC',
            enabled: false,
            onCompleted: () => fail('progress cannot approve'),
            onCancel: () {},
          ),
        ),
      ),
    );
    expect(find.byType(SlideToApprove), findsNothing);
    expect(
      find.text('Enter this vault’s PIN or password').hitTestable(),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Approving shielding: 0.002 ZEC'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('review-cancel-request')).hitTestable(),
      findsOneWidget,
    );
  });

  for (final tone in ApprovalTone.values) {
    testWidgets(
      '${tone.name} fill paints the complete track height during a drag',
      (tester) async {
        var approvals = 0;
        await tester.pumpWidget(
          subject(
            reviewBinding: 'fill-${tone.name}',
            tone: tone,
            onCompleted: () => approvals++,
          ),
        );
        final track = tester.getRect(
          find.byKey(const ValueKey('slide-to-approve-control')),
        );
        final knob = tester.getRect(
          find.byKey(const ValueKey('slide-to-approve-knob')),
        );
        final gesture = await startSlide(tester);
        await gesture.moveBy(Offset((track.width - knob.width - 8) / 2, 0));
        await tester.pump();
        final progress = tester.getSize(
          find.byKey(const ValueKey('slide-to-approve-progress')),
        );
        expect(progress.height, track.height);
        expect(progress.width, greaterThan(track.width / 2));
        expect(approvals, 0);
        await gesture.cancel();
        await tester.pumpAndSettle();
        expect(approvals, 0);
      },
    );
  }

  testWidgets('drag from the knob to the end completes exactly once', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    final gesture = await startSlide(tester);
    await gesture.moveTo(completionPoint(tester));
    await tester.pump();
    expect(approvals, 0);
    await gesture.up();
    await tester.pump();
    expect(approvals, 1);

    final second = await startSlide(tester, pointer: 2);
    await second.moveTo(completionPoint(tester));
    await second.up();
    await tester.pump();
    expect(approvals, 1);
  });

  testWidgets('right overshoot on release completes once', (tester) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );

    final gesture = await startSlide(tester, pointer: 11);
    await gesture.moveTo(completionPoint(tester));
    await gesture.updateWithCustomEvent(
      PointerUpEvent(
        pointer: 11,
        position: Offset(track.right + 1, track.center.dy),
        kind: PointerDeviceKind.touch,
      ),
    );
    await tester.pumpAndSettle();
    expect(approvals, 1);
  });

  testWidgets('returning below the endpoint before release cancels', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    final gesture = await startSlide(tester, pointer: 12);
    await gesture.moveTo(completionPoint(tester));
    await gesture.updateWithCustomEvent(
      PointerUpEvent(
        pointer: 12,
        position: track.center,
        kind: PointerDeviceKind.touch,
      ),
    );
    await tester.pumpAndSettle();
    expect(approvals, 0);
  });

  for (final tone in ApprovalTone.values) {
    testWidgets('right overshoot during a ${tone.name} drag completes on up', (
      tester,
    ) async {
      var approvals = 0;
      await tester.pumpWidget(
        subject(
          reviewBinding: 'review-a',
          onCompleted: () => approvals++,
          tone: tone,
        ),
      );
      final track = tester.getRect(
        find.byKey(const ValueKey('slide-to-approve-control')),
      );
      final gesture = await startSlide(tester);
      await gesture.moveTo(Offset(track.right + 24, track.center.dy));
      await tester.pump();
      expect(approvals, 0);
      await gesture.up();
      await tester.pump();
      expect(approvals, 1);
    });

    testWidgets(
      'vertical wobble during and after a ${tone.name} drag completes',
      (tester) async {
        var approvals = 0;
        await tester.pumpWidget(
          subject(
            reviewBinding: 'review-a',
            onCompleted: () => approvals++,
            tone: tone,
          ),
        );
        final track = tester.getRect(
          find.byKey(const ValueKey('slide-to-approve-control')),
        );
        final start = knobCenter(tester);
        final travel = completionPoint(tester).dx - start.dx;
        final gesture = await tester.startGesture(start);
        await gesture.moveTo(
          Offset(start.dx + travel * .3, track.center.dy - track.height),
        );
        await gesture.moveTo(
          Offset(start.dx + travel * .7, track.center.dy + track.height),
        );
        await gesture.moveTo(
          Offset(track.right + 20, track.center.dy - track.height * 1.4),
        );
        await tester.pump();
        expect(approvals, 0);
        await gesture.up();
        await tester.pump();
        expect(approvals, 1);
      },
    );
  }

  testWidgets('small start error stays in the knob touch target', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final knob = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-knob')),
    );
    final gesture = await tester.startGesture(
      knob.centerRight + const Offset(6, -16),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    await gesture.moveTo(Offset(track.right + 24, track.center.dy));
    await gesture.up();
    await tester.pump();
    expect(approvals, 1);
  });

  testWidgets('start outside the bounded knob target cannot approve', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final knob = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-knob')),
    );
    final gesture = await tester.startGesture(
      knob.centerRight + const Offset(9, 0),
    );
    await gesture.moveTo(completionPoint(tester) + const Offset(40, 0));
    await gesture.up();
    await tester.pump();
    expect(approvals, 0);
  });

  testWidgets('far vertical movement cancels even if it returns to the end', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    final gesture = await startSlide(tester);
    await gesture.moveTo(
      Offset(track.center.dx, track.center.dy + track.height * 1.5 + 1),
    );
    await gesture.moveTo(completionPoint(tester));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(approvals, 0);
  });

  testWidgets('far vertical release cancels at full horizontal progress', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    final gesture = await startSlide(tester, pointer: 13);
    await gesture.moveTo(completionPoint(tester));
    await gesture.updateWithCustomEvent(
      PointerUpEvent(
        pointer: 13,
        position: Offset(
          track.right + 20,
          track.center.dy - track.height * 1.5 - 1,
        ),
        kind: PointerDeviceKind.touch,
      ),
    );
    await tester.pumpAndSettle();
    expect(approvals, 0);
  });

  testWidgets('release at the vertical tolerance boundary can complete', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    final gesture = await startSlide(tester, pointer: 14);
    await gesture.updateWithCustomEvent(
      PointerUpEvent(
        pointer: 14,
        position: Offset(
          track.right + 20,
          track.center.dy + track.height * 1.5,
        ),
        kind: PointerDeviceKind.touch,
      ),
    );
    await tester.pump();
    expect(approvals, 1);
  });

  testWidgets('a captured mouse drag can cross the visual track edge', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    final gesture = await tester.startGesture(
      knobCenter(tester),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(Offset(track.right + 24, track.top - 12));
    await tester.pump();
    expect(approvals, 0);
    await gesture.up();
    await tester.pump();
    expect(approvals, 1);
  });

  for (final invalid in [
    const Offset(double.nan, 28),
    const Offset(280, double.infinity),
  ]) {
    testWidgets('non-finite movement $invalid cannot resume approval', (
      tester,
    ) async {
      var approvals = 0;
      await tester.pumpWidget(
        subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
      );
      final gesture = await startSlide(tester);
      await gesture.moveTo(invalid);
      await gesture.moveTo(completionPoint(tester));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(approvals, 0);
    });
  }

  testWidgets('track presses cannot begin and incomplete drags spring back', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    final initialKnob = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-knob')),
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('slide-to-approve-progress')))
          .width,
      0,
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );

    var gesture = await tester.startGesture(
      track.centerRight - const Offset(8, 0),
    );
    await gesture.moveTo(completionPoint(tester));
    await gesture.up();
    await tester.pump();
    expect(approvals, 0);

    gesture = await startSlide(tester, pointer: 2);
    await gesture.moveTo(Offset(track.center.dx, track.center.dy));
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const ValueKey('slide-to-approve-knob'))).left,
      greaterThan(initialKnob.left),
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('slide-to-approve-progress')))
          .width,
      greaterThan(0),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(approvals, 0);
    expect(
      tester.getRect(find.byKey(const ValueKey('slide-to-approve-knob'))).left,
      closeTo(initialKnob.left, 0.01),
    );
  });

  testWidgets(
    'binding replacement cancels intent and permits only the new review',
    (tester) async {
      var approvals = 0;
      await tester.pumpWidget(
        subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
      );

      final gesture = await startSlide(tester);
      await gesture.moveTo(completionPoint(tester));
      await tester.pumpWidget(
        subject(reviewBinding: 'review-b', onCompleted: () => approvals++),
      );
      await gesture.up();
      await tester.pump();
      expect(approvals, 0);

      final replacement = await startSlide(tester, pointer: 2);
      await replacement.moveTo(completionPoint(tester));
      await replacement.up();
      await tester.pump();
      expect(approvals, 1);
    },
  );

  testWidgets('background and route coverage cancel a pending slide', (
    tester,
  ) async {
    var approvals = 0;
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SlideToApprove(
            binding: 'review-a',
            onCompleted: () => approvals++,
          ),
        ),
      ),
    );

    var gesture = await startSlide(tester);
    await gesture.moveTo(completionPoint(tester));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await gesture.up();
    await tester.pump();
    expect(approvals, 0);

    gesture = await startSlide(tester, pointer: 2);
    await gesture.moveTo(completionPoint(tester));
    unawaited(
      navigatorKey.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Cover'))),
      ),
    );
    await tester.pumpAndSettle();
    await gesture.up();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(approvals, 0);
  });

  testWidgets('multitouch and focus loss cancel a pending slide', (
    tester,
  ) async {
    var approvals = 0;
    final otherFocus = FocusNode();
    addTearDown(otherFocus.dispose);
    await tester.pumpWidget(
      subject(
        reviewBinding: 'review-a',
        onCompleted: () => approvals++,
        otherFocus: otherFocus,
      ),
    );

    var gesture = await startSlide(tester);
    final second = await tester.startGesture(knobCenter(tester), pointer: 2);
    await gesture.moveTo(completionPoint(tester));
    await gesture.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(approvals, 0);

    gesture = await startSlide(tester, pointer: 3);
    await gesture.moveTo(completionPoint(tester));
    otherFocus.requestFocus();
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(approvals, 0);

    gesture = await startSlide(tester, pointer: 4);
    await gesture.moveTo(completionPoint(tester));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(approvals, 0);
  });

  for (final (name, fraction) in [
    ('past the completion threshold', 1.0),
    ('mid-track', 0.5),
  ]) {
    testWidgets('a canceled slide $name does not seed the next gesture', (
      tester,
    ) async {
      var approvals = 0;
      await tester.pumpWidget(
        subject(
          reviewBinding: 'review-a',
          currentReviewAppearance: true,
          onCompleted: () => approvals++,
        ),
      );
      final rest = knobCenter(tester);
      final end = completionPoint(tester);

      final canceled = await startSlide(tester);
      await canceled.moveTo(
        Offset(rest.dx + (end.dx - rest.dx) * fraction, rest.dy),
      );
      await tester.pump();
      await canceled.cancel();
      // The eased return has barely begun, so the knob is still advanced.
      await tester.pump(const Duration(milliseconds: 10));
      final advanced = knobCenter(tester);
      expect(advanced.dx, greaterThan(rest.dx + 20));

      // Tapping or nudging the advanced knob must not approve.
      final tap = await tester.startGesture(advanced, pointer: 2);
      await tap.up();
      await tester.pump();
      expect(approvals, 0);
      final nudge = await tester.startGesture(advanced, pointer: 3);
      await nudge.moveTo(end);
      await nudge.up();
      await tester.pumpAndSettle();
      expect(approvals, 0);

      // A deliberate slide from the resting knob still approves.
      final fresh = await startSlide(tester, pointer: 4);
      await fresh.moveTo(completionPoint(tester));
      await fresh.up();
      await tester.pump();
      expect(approvals, 1);
    });
  }

  testWidgets('keyboard activation uses current binding and completes once', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    await tester.tap(find.byKey(const ValueKey('slide-to-approve-knob')));
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(approvals, 1);

    await tester.pumpWidget(
      subject(reviewBinding: 'review-b', onCompleted: () => approvals++),
    );
    await tester.tap(find.byKey(const ValueKey('slide-to-approve-knob')));
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Slide to sign');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(approvals, 2);
  });

  testWidgets('assistive activation is explicit, current, and one use', (
    tester,
  ) async {
    var approvals = 0;
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    final control = find.bySemanticsLabel('Slide to sign');
    expect(
      tester.getSemantics(control),
      isSemantics(isButton: true, isEnabled: true, hasTapAction: true),
    );
    tester.semantics.tap(vaultSemanticsControl(VaultSemanticIds.reviewApprove));
    await tester.pump();
    expect(
      tester.getSemantics(control),
      isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
    );
    expect(approvals, 1);
    semantics.dispose();
  });

  testWidgets('disabled control cannot approve', (tester) async {
    var approvals = 0;
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      subject(
        reviewBinding: 'review-a',
        onCompleted: () => approvals++,
        enabled: false,
      ),
    );

    final gesture = await startSlide(tester);
    await gesture.moveTo(completionPoint(tester));
    await gesture.up();
    await tester.pump();
    expect(approvals, 0);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Slide to sign')),
      isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
    );
    semantics.dispose();
  });

  testWidgets('reduced motion resets an incomplete slide immediately', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () {}),
    );
    final initial = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-knob')),
    );
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );

    final gesture = await startSlide(tester);
    await gesture.moveTo(track.center);
    await tester.pump();
    final labelOpacity = tester.widget<Opacity>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('slide-to-approve-label')),
            matching: find.byType(Opacity),
          )
          .first,
    );
    expect(labelOpacity.opacity, lessThan(1));
    expect(labelOpacity.opacity, greaterThanOrEqualTo(0));
    await gesture.up();
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const ValueKey('slide-to-approve-knob'))).left,
      initial.left,
    );
  });

  testWidgets('dock keeps both controls reachable at 320 px and 200 percent', (
    tester,
  ) async {
    configureCaptureViewport(tester, compactLargeTextViewport);
    var cancellations = 0;
    final semantics = tester.ensureSemantics();
    final captureKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: RepaintBoundary(
          key: captureKey,
          child: Scaffold(
            appBar: AppBar(title: const Text('Review send')),
            body: const Center(child: Text('Confirm the payment details.')),
            bottomNavigationBar: ReviewApprovalDock(
              binding: 'review-a',
              onCompleted: () {},
              onCancel: () => cancellations++,
              approvalSemanticsIdentifier: VaultSemanticIds.reviewApprove,
              cancelSemanticsIdentifier: VaultSemanticIds.requestCancel,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      tester.getSize(find.byKey(const ValueKey('review-cancel-request'))),
      const Size.square(48),
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('slide-to-approve-control')))
          .height,
      greaterThanOrEqualTo(80),
    );
    expect(find.text('Slide to sign'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SlideToApprove),
        matching: find.byType(FittedBox),
      ),
      findsNothing,
    );
    final label = find.byKey(const ValueKey('slide-to-approve-label'));
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: label, matching: find.byType(RichText)).first,
    );
    expect(paragraph.textScaler.scale(16), 32);
    expect(
      paragraph.didExceedMaxLines,
      isFalse,
      reason:
          'paragraph=${paragraph.size} track=${tester.getSize(find.byKey(const ValueKey('slide-to-approve-control')))}',
    );
    expect(paragraph.text.style!.fontSize, 16);
    expect(paragraph.size.height, lessThanOrEqualTo(84));
    final knob = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-knob')),
    );
    final labelRect = tester.getRect(label);
    final track = tester.getRect(
      find.byKey(const ValueKey('slide-to-approve-control')),
    );
    expect(labelRect.left, greaterThanOrEqualTo(knob.right));
    expect(track.contains(labelRect.topLeft), isTrue);
    expect(track.contains(labelRect.bottomRight), isTrue);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Cancel request')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    tester.semantics.tap(vaultSemanticsControl(VaultSemanticIds.requestCancel));
    await tester.pump();
    expect(cancellations, 1);
    await captureDesignSurface(
      tester,
      boundaryKey: captureKey,
      scenario: 'slide-to-sign',
      viewport: compactLargeTextViewport,
      primaryControls: const ['Cancel request', 'Slide to sign'],
      evidence: {
        'labelTextScale': paragraph.textScaler.scale(16) / 16,
        'labelLines': 2,
        'trackHeight': track.height,
        'cancelSize': 48,
      },
    );
    semantics.dispose();
  });
  testWidgets(
    'precise caption grows without shrinking and admits the real drag once',
    (tester) async {
      configureCaptureViewport(
        tester,
        (
          name: 'precise-320-200',
          size: const Size(320, 740),
          textScale: 2.0,
          brightness: Brightness.light,
        ),
        safeArea: true,
        devicePixelRatio: 3,
      );
      var approvals = 0;
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              bottomNavigationBar: ReviewApprovalDock(
                binding: 'public-precise-caption',
                showCancel: false,
                label: 'Slide to send 142.22500001 ZEC',
                onCompleted: () {
                  approvals++;
                },
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      final label = find.byKey(const ValueKey('slide-to-approve-label'));
      expect(
        visibleApprovalCaption(tester.widget<Text>(label)),
        'Slide to send 142.22500001 ZEC',
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: label, matching: find.byType(RichText)).first,
      );
      expect(paragraph.text.style!.fontSize, 16);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.textScaler.scale(16), 32);
      final track = tester.getRect(
        find.byKey(const ValueKey('slide-to-approve-control')),
      );
      final captionRect = tester.getRect(label);
      expect(track.contains(captionRect.topLeft), isTrue);
      expect(track.contains(captionRect.bottomRight), isTrue);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'precise-production-slider',
        viewport: (
          name: '320-200-light',
          size: const Size(320, 740),
          textScale: 2.0,
          brightness: Brightness.light,
        ),
        devicePixelRatio: 3,
        primaryControls: const ['Slide to send 142.22500001 ZEC'],
        evidence: const {
          'productionControl': true,
          'nativeAuthenticationExecuted': false,
        },
      );
      final partial = await startSlide(tester);
      await partial.moveTo(Offset(track.center.dx, track.center.dy));
      await partial.up();
      await tester.pumpAndSettle();
      expect(approvals, 0);
      final complete = await startSlide(tester);
      await complete.moveTo(Offset(track.right + 20, track.center.dy + 10));
      await complete.up();
      await tester.pumpAndSettle();
      expect(approvals, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
