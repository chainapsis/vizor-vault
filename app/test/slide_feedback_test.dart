import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'support/design_capture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'foundation shimmer repeats without advancing approval and stops when hidden',
    (tester) async {
      final previous = SlideToApprove.debugDisableShimmer;
      SlideToApprove.debugDisableShimmer = false;
      addTearDown(() => SlideToApprove.debugDisableShimmer = previous);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var approvals = 0;
      var progress = 0.0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: false),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 342,
                  child: SlideToApprove(
                    foundationAppearance: true,
                    binding: 'shimmer-facts',
                    onProgressChanged: (value) => progress = value,
                    onCompleted: () => approvals++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('slide-to-approve-shimmer')),
        findsOneWidget,
      );
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pump(const Duration(milliseconds: 2200));
      expect(tester.hasRunningAnimations, isTrue);
      expect(progress, 0);
      expect(approvals, 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 3));
      expect(tester.hasRunningAnimations, isFalse);
      expect(progress, 0);
      expect(approvals, 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
  for (final variant in [
    (tone: ApprovalTone.signing, brightness: Brightness.light, alpha: .16),
    (tone: ApprovalTone.destructive, brightness: Brightness.light, alpha: .20),
    (tone: ApprovalTone.signing, brightness: Brightness.dark, alpha: .12),
  ]) {
    testWidgets(
      'trail and label track the knob ${variant.tone.name} ${variant.brightness.name}',
      (tester) async {
        final view = (
          name: '390-${variant.brightness.name}',
          size: const Size(390, 844),
          textScale: 1.0,
          brightness: variant.brightness,
        );
        configureCaptureViewport(
          tester,
          view,
          safeArea: true,
          devicePixelRatio: 3,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);
        final boundary = GlobalKey();
        var approvals = 0;
        var progress = 0.0;
        final label = variant.tone == ApprovalTone.destructive
            ? 'Slide to remove'
            : 'Slide to send 0.0001 ZEC';
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              theme: buildAppTheme(variant.brightness),
              home: Scaffold(
                body: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: SlideToApprove(
                        binding: 'public-feedback',
                        label: label,
                        tone: variant.tone,
                        onProgressChanged: (value) => progress = value,
                        onCompleted: () => approvals++,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final track = find.byKey(const ValueKey('slide-to-approve-control'));
        final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
        final trail = find.byKey(const ValueKey('slide-to-approve-progress'));
        final caption = find.byKey(const ValueKey('slide-to-approve-label'));
        double opacity() => tester
            .widget<Opacity>(
              find.ancestor(of: caption, matching: find.byType(Opacity)).first,
            )
            .opacity;
        expect(tester.getSize(trail).width, 0);
        expect(opacity(), 1);
        final travel =
            tester.getSize(track).width - tester.getSize(knob).width - 8;
        final gesture = await tester.startGesture(tester.getCenter(knob));
        await gesture.moveBy(Offset(travel * .4, 0));
        await tester.pump();
        expect(progress, closeTo(.4, .0001));
        expect(opacity(), closeTo(1 / 3, .0001));
        final bounds = tester.getRect(trail);
        expect(bounds.left, tester.getRect(track).left);
        expect(bounds.right, closeTo(tester.getRect(knob).right, .001));
        expect(bounds.height, tester.getSize(track).height);
        final paint = tester.widget<DecoratedBox>(
          find.descendant(of: trail, matching: find.byType(DecoratedBox)),
        );
        final knobPaint = tester.widget<DecoratedBox>(knob);
        final knobColor = (knobPaint.decoration as BoxDecoration).color!;
        expect(
          (paint.decoration as BoxDecoration).color,
          knobColor.withValues(alpha: variant.alpha),
        );
        expect(approvals, 0);
        final semantics = tester.ensureSemantics();
        expect(tester.getSemantics(find.bySemanticsLabel(label)).label, label);
        expect(
          tester.getSemantics(find.bySemanticsLabel(label)).hint,
          ScreenCopy.slideApprovalHint,
        );
        semantics.dispose();
        if (const bool.fromEnvironment('VAULT_SLIDE_FEEDBACK_CAPTURE')) {
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'slide-feedback-${variant.tone.name}',
            viewport: view,
            devicePixelRatio: 3,
            primaryControls: [label],
            evidence: {
              'componentOnly': true,
              'progress': progress,
              'trailAlpha': variant.alpha,
              'labelOpacity': opacity(),
              'knobRightEqualsTrailRight': true,
              'hostOnly': true,
              'gestureHeld': true,
              'completionCalls': approvals,
            },
          );
        }
        await gesture.moveBy(Offset(travel * .2, 0));
        await tester.pump();
        expect(opacity(), closeTo(0, .0001));
        await gesture.moveBy(Offset(-travel * .2, 0));
        await tester.pump();
        final beforeReturn = tester.getSize(trail).width;
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.getSize(trail).width, lessThan(beforeReturn));
        expect(tester.getSize(trail).width, greaterThan(0));
        expect(approvals, 0);
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.getSize(trail).width, 0);
        expect(opacity(), 1);
      },
    );
  }

  testWidgets('reduced motion keeps the trail absent and label unchanged', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    var approvals = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 358,
              child: SlideToApprove(
                binding: 'reduced',
                onCompleted: () => approvals++,
              ),
            ),
          ),
        ),
      ),
    );
    final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
    final track = find.byKey(const ValueKey('slide-to-approve-control'));
    final trail = find.byKey(const ValueKey('slide-to-approve-progress'));
    final label = find.byKey(const ValueKey('slide-to-approve-label'));
    final start = tester.getCenter(knob);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(
      Offset(
        (tester.getSize(track).width - tester.getSize(knob).width - 8) * .4,
        0,
      ),
    );
    await tester.pump();
    expect(tester.getCenter(knob).dx, greaterThan(start.dx));
    expect(tester.getSize(trail).width, 0);
    expect(
      tester
          .widget<Opacity>(
            find.ancestor(of: label, matching: find.byType(Opacity)).first,
          )
          .opacity,
      closeTo(1 - .4 / .6, .001),
    );
    await gesture.up();
    await tester.pump();
    expect(tester.getCenter(knob), start);
    expect(approvals, 0);
  });
}
