import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/scan_completion_motion.dart';
import 'package:vault/ui/shared_scan_layout.dart';

class _ScanRig {
  final key = GlobalKey<RequestScanCompletionState>();
  final identity = Object();
  late ScanCompletionVisual visual;
  RequestPhase phase = RequestPhase.scanning;
  String operation = 'selected-operation';
  bool reduced = false;
  bool ready = false;

  Future<void> mount(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: RequestScanCompletion(
          key: key,
          operationId: operation,
          scanHandle: 'selected-handle',
          phase: phase,
          reviewIdentity: phase == RequestPhase.reviewing ? identity : null,
          scanBuilder: (value) {
            visual = value;
            return const SizedBox(key: ValueKey('scan'));
          },
          contentBuilder: (presentationReady) {
            ready = presentationReady;
            return const SizedBox(key: ValueKey('review'));
          },
        ),
      ),
    ),
  );

  Future<void> receive(WidgetTester tester) async {
    phase = RequestPhase.verifying;
    await mount(tester);
    visual.onProgressComplete();
    await tester.pump();
  }

  Future<void> verify(WidgetTester tester) async {
    phase = RequestPhase.reviewing;
    await mount(tester);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final haptics = <Object?>[];
  setUp(() {
    haptics.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments);
        }
        return null;
      },
    );
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });

  testWidgets('verification then circle then stroke gates one success haptic', (
    tester,
  ) async {
    final rig = _ScanRig();
    await rig.mount(tester);
    await rig.receive(tester);
    await rig.verify(tester);
    expect(haptics, isEmpty, reason: 'Ring completion is not verification.');
    await tester.pump(const Duration(milliseconds: 90));
    expect(rig.visual.strokeWidth, closeTo(7, .01));
    expect(rig.visual.checkVisible, isFalse);
    await tester.pump(const Duration(milliseconds: 91));
    expect(rig.visual.checkVisible, isTrue);
    expect(rig.visual.checkScale, closeTo(.6, .001));
    expect(rig.visual.checkStrokeProgress, 0);
    expect(haptics, isEmpty);
    await tester.pump(const Duration(milliseconds: 120));
    expect(rig.visual.checkScale, greaterThan(1));
    expect(rig.visual.backdropProgress, closeTo(.75, .001));
    expect(haptics, isEmpty);
    await tester.pump(const Duration(milliseconds: 121));
    expect(rig.visual.checkScale, closeTo(1, .001));
    expect(rig.visual.checkStrokeProgress, 0);
    expect(haptics, ['HapticFeedbackType.successNotification']);
    await tester.pump(const Duration(milliseconds: 100));
    expect(rig.visual.checkStrokeProgress, closeTo(.5, .001));
    await tester.pump(const Duration(milliseconds: 101));
    expect(rig.visual.checkStrokeProgress, 1);
    await rig.mount(tester);
    rig.visual.onProgressComplete();
    await tester.pump(const Duration(milliseconds: 299));
    expect(find.byKey(const ValueKey('scan')), findsOneWidget);
    expect(find.byKey(const ValueKey('review')), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('scan')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 81));
    expect(find.byKey(const ValueKey('scan')), findsNothing);
    expect(find.byKey(const ValueKey('review')), findsOneWidget);
    expect(rig.key.currentState!.approvalReady, isFalse);
    await tester.pump(const Duration(milliseconds: 221));
    expect(rig.key.currentState!.approvalReady, isTrue);
    expect(haptics, ['HapticFeedbackType.successNotification']);
  });

  testWidgets('delayed verification fades shade and corners before success', (
    tester,
  ) async {
    final rig = _ScanRig();
    await rig.mount(tester);
    await rig.receive(tester);
    await tester.pump(const Duration(milliseconds: 299));
    expect(rig.visual.verifyingOverlay, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(rig.visual.verifyingOverlay, isTrue);
    await tester.pump(const Duration(milliseconds: 80));
    expect(rig.visual.backdropProgress, closeTo(.5, .001));
    await tester.pump(const Duration(milliseconds: 80));
    expect(rig.visual.backdropProgress, 1);
    expect(rig.visual.checkVisible, isFalse);
    expect(haptics, isEmpty);
    await rig.verify(tester);
    expect(rig.visual.verifyingOverlay, isFalse);
    expect(rig.visual.backdropProgress, 1);
    expect(rig.visual.checkVisible, isTrue);
    await tester.pump(const Duration(milliseconds: 241));
    expect(haptics, ['HapticFeedbackType.successNotification']);
    await tester.pumpWidget(const SizedBox());
  });

  for (final exit in ['failure', 'cancel', 'owner replacement', 'inactive']) {
    testWidgets('$exit before check stroke leaves no delayed success', (
      tester,
    ) async {
      final rig = _ScanRig();
      await rig.mount(tester);
      await rig.receive(tester);
      await rig.verify(tester);
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 120));
      expect(rig.visual.checkVisible, isTrue);
      expect(haptics, isEmpty);
      switch (exit) {
        case 'failure':
          rig.phase = RequestPhase.blocked;
          await rig.mount(tester);
        case 'cancel':
          await tester.pumpWidget(const SizedBox());
        case 'owner replacement':
          rig.operation = 'replacement-operation';
          rig.phase = RequestPhase.scanning;
          await rig.mount(tester);
        case 'inactive':
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          await tester.pump();
      }
      await tester.pump(const Duration(seconds: 2));
      expect(haptics, isEmpty);
      if (exit == 'inactive') {
        expect(find.byKey(const ValueKey('scan')), findsNothing);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(haptics, isEmpty);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('ring closure followed by verification failure has no haptic', (
    tester,
  ) async {
    final rig = _ScanRig();
    await rig.mount(tester);
    await rig.receive(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(rig.visual.checkVisible, isFalse);
    rig.phase = RequestPhase.blocked;
    await rig.mount(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(haptics, isEmpty);
  });

  for (final changeDuringCircle in [false, true]) {
    testWidgets(
      'reduced motion is instant with one success ($changeDuringCircle)',
      (tester) async {
        final rig = _ScanRig()..reduced = !changeDuringCircle;
        await rig.mount(tester);
        await rig.receive(tester);
        expect(haptics, isEmpty);
        await rig.verify(tester);
        if (changeDuringCircle) {
          await tester.pump(const Duration(milliseconds: 180));
          await tester.pump(const Duration(milliseconds: 80));
          expect(haptics, isEmpty);
          rig.reduced = true;
          await rig.mount(tester);
        }
        expect(rig.visual.checkScale, 1);
        expect(rig.visual.checkStrokeProgress, 1);
        expect(rig.visual.backdropProgress, 1);
        await tester.pump();
        expect(rig.key.currentState!.approvalReady, isTrue);
        expect(haptics, ['HapticFeedbackType.successNotification']);
        await rig.mount(tester);
        await tester.pump(const Duration(seconds: 2));
        expect(haptics, ['HapticFeedbackType.successNotification']);
      },
    );
  }

  testWidgets('direct review does not invent a success animation or haptic', (
    tester,
  ) async {
    final rig = _ScanRig()..phase = RequestPhase.reviewing;
    await rig.mount(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('review')), findsOneWidget);
    expect(rig.key.currentState!.approvalReady, isTrue);
    expect(haptics, isEmpty);
  });

  for (final (checking, success, reduced, scale) in [
    (false, false, false, 1.0),
    (true, false, false, 1.0),
    (false, true, false, 1.0),
    (false, true, true, 2.0),
  ]) {
    testWidgets(
      'viewport status and verified mark ($checking/$success/$reduced)',
      (tester) async {
        final semantics = tester.ensureSemantics();

        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final visual = ScanCompletionVisual(
          owner: ('operation', 'handle'),
          received: true,
          verifyingOverlay: checking,
          checkVisible: success,
          checkScale: 1,
          checkStrokeProgress: .5,
          backdropProgress: checking || success ? 1 : 0,
          strokeWidth: 5,
          onProgressComplete: () {},
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(320, 740),
                textScaler: TextScaler.linear(scale),
                disableAnimations: reduced,
              ),
              child: SharedScanPresentation(
                camera: const ColoredBox(color: Colors.black),
                message: 'Receiving request',
                progress: 1,
                completionVisual: visual,
                onCancel: () async {},
              ),
            ),
          ),
        );
        await tester.pump();
        final label = success
            ? ScreenCopy.requestReceived
            : checking
            ? ScreenCopy.checkingRequest
            : ScreenCopy.receivingRequestLabel;
        expect(find.text(label), findsOneWidget);
        expect(find.text('100%'), findsOneWidget);
        expect(find.bySemanticsLabel('$label · 100%'), findsOneWidget);
        expect(
          tester
              .widget<Opacity>(
                find.byKey(const ValueKey('scan-completion-corners')),
              )
              .opacity,
          checking || success ? 0 : 1,
        );
        if (checking) {
          expect(
            tester.getSize(
              find.byKey(const ValueKey('shared-scan-verifying-indicator')),
            ),
            const Size.square(32),
          );
        }
        if (success) {
          expect(
            tester.getSize(
              find.byKey(const ValueKey('scan-verification-check')),
            ),
            const Size.square(72),
          );
          final painter =
              tester
                      .widget<CustomPaint>(
                        find.byKey(
                          const ValueKey('scan-verification-check-stroke'),
                        ),
                      )
                      .painter!
                  as ScanSuccessCheckPainter;
          expect(painter.progress, .5);
        }
        expect(tester.takeException(), isNull);
        semantics.dispose();
        expect(
          haptics,
          isEmpty,
          reason: 'Presentation alone cannot grant success.',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final reduced in [false, true]) {
    testWidgets(
      'status crossfade keeps camera geometry and current semantics ($reduced)',
      (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Widget subject({required bool checking, required bool success}) =>
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: MediaQuery(
                data: MediaQueryData(
                  size: const Size(320, 740),
                  textScaler: TextScaler.linear(2),
                  disableAnimations: reduced,
                ),
                child: SharedScanPresentation(
                  camera: const ColoredBox(color: Colors.black),
                  message: 'Receiving request',
                  progress: 1,
                  onCancel: () async {},
                  completionVisual: ScanCompletionVisual(
                    owner: ('operation', 'handle'),
                    received: true,
                    verifyingOverlay: checking,
                    checkVisible: success,
                    checkScale: 1,
                    checkStrokeProgress: 1,
                    backdropProgress: checking || success ? 1 : 0,
                    strokeWidth: 5,
                    onProgressComplete: () {},
                  ),
                ),
              ),
            );
        await tester.pumpWidget(subject(checking: false, success: false));
        await tester.pump();
        final camera = tester.getRect(
          find.byKey(const ValueKey('scan-viewport-square')),
        );
        await tester.pumpWidget(subject(checking: true, success: false));
        final switcher = tester.widget<AnimatedSwitcher>(
          find.byKey(const ValueKey('shared-scan-message-slot')),
        );
        expect(
          switcher.duration,
          reduced ? Duration.zero : const Duration(milliseconds: 140),
        );
        expect(
          find.bySemanticsLabel('Checking request · 100%'),
          findsOneWidget,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('scan-viewport-square'))),
          camera,
        );
        await tester.pump(const Duration(milliseconds: 141));
        expect(find.text('Receiving request'), findsNothing);
        await tester.pumpWidget(subject(checking: false, success: true));
        expect(
          find.bySemanticsLabel('Request received · 100%'),
          findsOneWidget,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('scan-viewport-square'))),
          camera,
        );
        await tester.pump(const Duration(milliseconds: 141));
        expect(find.text('Checking request'), findsNothing);
        expect(find.text('Request received'), findsOneWidget);
        expect(tester.takeException(), isNull);
        semantics.dispose();
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
