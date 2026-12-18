import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'support/design_capture.dart';

/// How far the knob has travelled, from 0 to 1.
double _progress(WidgetTester tester) {
  final track = tester.getRect(
    find.byKey(const ValueKey('slide-to-approve-control')),
  );
  final knob = tester.getRect(
    find.byKey(const ValueKey('slide-to-approve-knob')),
  );
  return (knob.left - track.left) / (track.width - knob.width);
}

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
                    binding: 'shimmer-facts',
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
      expect(_progress(tester), 0);
      expect(approvals, 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 3));
      expect(tester.hasRunningAnimations, isFalse);
      expect(_progress(tester), 0);
      expect(approvals, 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
  for (final variant in [
    (tone: ApprovalTone.signing, brightness: Brightness.light),
    (tone: ApprovalTone.destructive, brightness: Brightness.light),
    (tone: ApprovalTone.signing, brightness: Brightness.dark),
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
        final rest = tester.getSize(knob).width;
        expect(tester.getSize(trail).width, rest);
        final travel = tester.getSize(track).width - rest;
        final gesture = await tester.startGesture(tester.getCenter(knob));
        await gesture.moveBy(Offset(travel * .4, 0));
        await tester.pump();
        expect(_progress(tester), closeTo(.4, .0001));
        final bounds = tester.getRect(trail);
        expect(bounds.left, tester.getRect(track).left);
        expect(bounds.right, closeTo(tester.getRect(knob).right, .001));
        expect(bounds.height, tester.getSize(track).height);
        final paint = tester.widget<DecoratedBox>(trail);
        final scheme = buildAppTheme(variant.brightness).colorScheme;
        expect(
          (paint.decoration as ShapeDecoration).color,
          variant.tone == ApprovalTone.destructive
              ? scheme.error
              : scheme.primary,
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
              'progress': _progress(tester),
              'knobRightEqualsTrailRight': true,
              'hostOnly': true,
              'gestureHeld': true,
              'completionCalls': approvals,
            },
          );
        }
        final beforeReturn = tester.getSize(trail).width;
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.getSize(trail).width, lessThan(beforeReturn));
        expect(tester.getSize(trail).width, greaterThan(rest));
        expect(approvals, 0);
        await tester.pumpAndSettle();
        expect(tester.getSize(trail).width, rest);
      },
    );
  }

  testWidgets('reduced motion keeps the trail under the knob', (tester) async {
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
    final start = tester.getCenter(knob);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(
      Offset(
        (tester.getSize(track).width - tester.getSize(knob).width) * .4,
        0,
      ),
    );
    await tester.pump();
    expect(tester.getCenter(knob).dx, greaterThan(start.dx));
    expect(
      tester.getRect(trail).right,
      closeTo(tester.getRect(knob).right, .001),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getCenter(knob), start);
    expect(approvals, 0);
  });
}
