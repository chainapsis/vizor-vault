import 'dart:async';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/ui/app_theme.dart';
import 'package:haze/ui/hold_to_approve.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Widget subject({
    required String reviewBinding,
    required VoidCallback onCompleted,
    FocusNode? otherFocus,
  }) => MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          HoldToApprove(binding: reviewBinding, onCompleted: onCompleted),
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

  testWidgets('short pointer intent cancels without approval', (tester) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1199));
    expect(approvals, 0);
    expect(find.text('Release to cancel'), findsOneWidget);
    expect(
      tester
          .widget<FractionallySizedBox>(
            find.byKey(const ValueKey('hold-to-approve-progress')),
          )
          .widthFactor,
      greaterThan(0.9),
    );
    await gesture.up();
    await tester.pump();

    expect(approvals, 0);
    expect(find.text('Hold to sign'), findsOneWidget);
    expect(
      tester
          .widget<FractionallySizedBox>(
            find.byKey(const ValueKey('hold-to-approve-progress')),
          )
          .widthFactor,
      0,
    );
  });

  testWidgets('fills with the seal and draws the held label on it', (
    tester,
  ) async {
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () {}),
    );
    final context = tester.element(find.byType(HoldToApprove));
    const clipKey = ValueKey('hold-to-approve-progress-label-clip');
    const overlayKey = ValueKey('hold-to-approve-progress-label');
    final idleHeight = tester
        .getSize(find.byKey(const ValueKey('hold-to-approve-control')))
        .height;
    final idleClip = tester.widget<ClipRect>(find.byKey(clipKey));
    expect(
      idleClip.clipper!.getClip(tester.getSize(find.byKey(clipKey))).width,
      0,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    final fill = tester.widget<ColoredBox>(
      find.descendant(
        of: find.byKey(const ValueKey('hold-to-approve-progress')),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(fill.color, context.seal);
    final overlay = tester.widget<RichText>(find.byKey(overlayKey));
    expect(overlay.text.toPlainText(), 'Release to cancel');
    expect(overlay.text.style?.color, context.onSeal);
    final base = tester.widget<Text>(find.text('Release to cancel'));
    expect(base.style?.color, Theme.of(context).colorScheme.onPrimary);
    expect(
      tester.getRect(find.byKey(overlayKey)),
      tester.getRect(find.text('Release to cancel')),
    );
    final clipSize = tester.getSize(find.byKey(clipKey));
    final clip = tester
        .widget<ClipRect>(find.byKey(clipKey))
        .clipper!
        .getClip(clipSize);
    final progress = tester.getRect(
      find.byKey(const ValueKey('hold-to-approve-progress')),
    );
    expect(clip.width, closeTo(progress.width, 1));
    expect(clip.width, closeTo(clipSize.width / 2, 2));
    expect(
      tester
          .getSize(find.byKey(const ValueKey('hold-to-approve-control')))
          .height,
      idleHeight,
    );

    await gesture.up();
    await tester.pump();
    expect(
      tester
          .widget<ClipRect>(find.byKey(clipKey))
          .clipper!
          .getClip(tester.getSize(find.byKey(clipKey)))
          .width,
      0,
    );
  });

  testWidgets('continuous hold completes exactly once after 1200 ms', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final controlSize = tester.getSize(
      find.byKey(const ValueKey('hold-to-approve-control')),
    );
    final progressSize = tester.getSize(
      find.byKey(const ValueKey('hold-to-approve-progress')),
    );
    expect(progressSize.width, closeTo((controlSize.width - 8) / 2, 1));
    expect(progressSize.height, closeTo(controlSize.height - 8, 0.1));
    await tester.pump(const Duration(milliseconds: 599));
    expect(approvals, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(approvals, 1);
    await tester.pump(const Duration(seconds: 2));
    await gesture.up();
    await tester.pump();
    expect(approvals, 1);
  });

  testWidgets('pointer interruption and binding replacement cancel intent', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    var gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await gesture.moveTo(const Offset(-10, -10));
    await tester.pump(const Duration(seconds: 1));
    expect(approvals, 0);
    await gesture.cancel();

    gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(
      subject(reviewBinding: 'review-b', onCompleted: () => approvals++),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(approvals, 0);
    await gesture.cancel();
  });

  testWidgets('scroll drag cancels a hold inside scrollable review content', (
    tester,
  ) async {
    var approvals = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              const SizedBox(height: 300),
              HoldToApprove(
                binding: 'review-a',
                onCompleted: () => approvals++,
              ),
              const SizedBox(height: 600),
            ],
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      greaterThan(0),
    );
    expect(find.text('Hold to sign'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(approvals, 0);
    await gesture.cancel();
  });

  testWidgets(
    'opaque route coverage cancels hold while control stays mounted',
    (tester) async {
      var approvals = 0;
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          home: Scaffold(
            body: HoldToApprove(
              binding: 'review-a',
              onCompleted: () => approvals++,
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(HoldToApprove)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      unawaited(
        navigatorKey.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Cover')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HoldToApprove, skipOffstage: false), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(approvals, 0);
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('Hold to sign'), findsOneWidget);
      await gesture.cancel();
    },
  );

  testWidgets('secondary pointer button cannot begin approval', (tester) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 1200));
    expect(approvals, 0);
    expect(find.text('Hold to sign'), findsOneWidget);
    await gesture.up();
  });

  testWidgets('focus, lifecycle and route loss cancel incomplete intent', (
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

    var gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    otherFocus.requestFocus();
    await tester.pump(const Duration(seconds: 1));
    expect(approvals, 0);
    await gesture.cancel();

    gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 1));
    expect(approvals, 0);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await gesture.cancel();

    gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(approvals, 0);
    await gesture.cancel();
  });

  testWidgets('keyboard requires the same held activation key', (tester) async {
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );
    await tester.tap(find.byType(HoldToApprove));
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(seconds: 1));
    expect(approvals, 0);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(approvals, 1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(approvals, 1);
  });

  testWidgets('assistive activation is explicit and one use', (tester) async {
    var approvals = 0;
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    final node = tester.getSemantics(find.bySemanticsLabel('Hold to sign'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.tap(find.semantics.byLabel('Hold to sign'));
    await tester.pump();
    expect(approvals, 1);
    tester.semantics.tap(find.semantics.byLabel('Hold to sign'));
    await tester.pump();
    expect(approvals, 1);
    semantics.dispose();
  });

  testWidgets('reduced motion keeps the security hold duration', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    var approvals = 0;
    await tester.pumpWidget(
      subject(reviewBinding: 'review-a', onCompleted: () => approvals++),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToApprove)),
    );
    await tester.pump(const Duration(milliseconds: 1199));
    expect(approvals, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(approvals, 1);
    await gesture.up();
  });
}
