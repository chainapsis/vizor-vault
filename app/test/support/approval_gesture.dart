import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// Leaves the visual track while retaining the same deliberate pointer drag.
Future<TestGesture> dragApprovalPastVisualTrack(WidgetTester tester) async {
  final track = tester.getRect(
    find.byKey(const ValueKey('slide-to-approve-control')),
  );
  final knob = tester.getCenter(
    find.byKey(const ValueKey('slide-to-approve-knob')),
  );
  final gesture = await tester.startGesture(knob + const Offset(4, -6));
  await gesture.moveTo(Offset(track.center.dx, track.top - 16));
  await gesture.moveTo(Offset(track.right - 24, track.bottom + 18));
  await gesture.moveTo(Offset(track.right + 20, track.center.dy - 36));
  await tester.pump();
  return gesture;
}
