import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/app/navigation/presentation_activity_observer.dart';

class ActivityRecorder implements PresentationActivityClient {
  int calls = 0;
  bool fail = false;

  @override
  Future<void> noteUserActivity() async {
    calls++;
    if (fail) throw const NativeFailure('vault_unavailable');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger = binding.defaultBinaryMessenger;

  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  tearDown(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    messenger.setMockMethodCallHandler(channel, null);
  });

  Widget app(ActivityRecorder service) => MaterialApp(
    home: PresentationActivityObserver(
      service: service,
      child: Semantics(
        key: const ValueKey('activity-target'),
        label: 'Action',
        button: true,
        onTap: () {},
        child: const SizedBox.expand(),
      ),
    ),
  );

  testWidgets('real input renews without consuming pointer or key actions', (
    tester,
  ) async {
    final service = ActivityRecorder();
    await tester.pumpWidget(app(service));
    final gesture = await tester.startGesture(const Offset(100, 100));
    await gesture.moveBy(const Offset(0, 40));
    await gesture.up();
    expect(service.calls, 3);
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(100, 100),
        scrollDelta: Offset(0, 30),
      ),
    );
    expect(service.calls, 4);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    expect(service.calls, 6);
    await tester.pump(const Duration(seconds: 121));
    expect(service.calls, 6);
    await tester.pumpWidget(app(service));
    expect(service.calls, 6);
  });

  testWidgets('deliberate semantics count but focus and visibility do not', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final service = ActivityRecorder();
    await tester.pumpWidget(app(service));
    final node = tester.getSemantics(
      find.byKey(const ValueKey('activity-target')),
    );
    void action(ui.SemanticsAction type) =>
        binding.platformDispatcher.onSemanticsActionEvent!(
          ui.SemanticsActionEvent(
            type: type,
            viewId: tester.view.viewId,
            nodeId: node.id,
          ),
        );

    action(ui.SemanticsAction.didGainAccessibilityFocus);
    action(ui.SemanticsAction.didLoseAccessibilityFocus);
    action(ui.SemanticsAction.focus);
    action(ui.SemanticsAction.showOnScreen);
    expect(service.calls, 0);
    action(ui.SemanticsAction.tap);
    action(ui.SemanticsAction.scrollDown);
    expect(service.calls, 2);
    await tester.pump();
    semantics.dispose();
  });

  testWidgets(
    'background, resume and disposal never acquire or renew a grant',
    (tester) async {
      final service = ActivityRecorder();
      await tester.pumpWidget(app(service));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.tapAt(const Offset(100, 100));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      expect(service.calls, 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(service.calls, 0);
      await tester.tapAt(const Offset(100, 100));
      expect(service.calls, 2);
      await tester.pumpWidget(const SizedBox());
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      expect(service.calls, 2);
    },
  );

  testWidgets('failed renewal does not retry or interrupt the actual action', (
    tester,
  ) async {
    final service = ActivityRecorder()..fail = true;
    await tester.pumpWidget(app(service));
    await tester.tapAt(const Offset(100, 100));
    await tester.pump(const Duration(seconds: 121));
    expect(service.calls, 2);
    expect(tester.takeException(), isNull);
  });

  test('activity bridge sends no event payload or wallet data', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {'version': 1, 'status': 'noted'};
    });
    await const PlatformPresentationActivityClient().noteUserActivity();
    expect(calls.single.method, 'notePresentationActivity');
    expect(calls.single.arguments, {'version': 1});
  });

  test('malformed activity acknowledgments are rejected', () async {
    for (final reply in <Object?>[
      null,
      {},
      {'version': 1.0, 'status': 'noted'},
      {'version': 2, 'status': 'noted'},
      {'version': 1, 'status': 'active'},
      {'version': 1, 'status': 'noted', 'extra': true},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        const PlatformPresentationActivityClient().noteUserActivity(),
        throwsA(isA<NativeFailure>()),
      );
    }
  });
}
