import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/animation.dart';
import 'package:vizor_vault/features/home/motion/unlock_motion.dart';

void main() {
  testWidgets('relocking dissolves the seated key without delaying Home', (
    tester,
  ) async {
    final unlock = AnimationController(vsync: tester, value: 1);
    final insert = AnimationController.unbounded(vsync: tester, value: 1);
    final present = AnimationController(vsync: tester, value: 1);
    final keyExit = AnimationController(vsync: tester);
    addTearDown(() {
      unlock.dispose();
      insert.dispose();
      present.dispose();
      keyExit.dispose();
    });
    final done = UnlockMotion.relock(
      unlock: unlock,
      insert: insert,
      present: present,
      keyExit: keyExit,
      duration: const Duration(milliseconds: 320),
      isCurrent: () => true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(unlock.value, inExclusiveRange(0, 1));
    expect(keyExit.value, inExclusiveRange(0, 1));
    expect(insert.value, 1);
    expect(present.value, 1);
    await tester.pump(const Duration(milliseconds: 161));
    await tester.pump();
    expect(unlock.value, 0);
    expect(insert.value, 1);
    expect(keyExit.value, inExclusiveRange(0, 1));
    await tester.runAsync(() => Future<void>.value());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(insert.value, 0);
    expect(keyExit.value, 1);
    expect(present.value, inExclusiveRange(0, 1));
    await tester.pump(const Duration(milliseconds: 161));
    await done;
    expect(insert.value, 0);
    expect(present.value, 0);
  });
  testWidgets(
    'a new unlock reverses the current pose without a stale withdrawal',
    (tester) async {
      final unlock = AnimationController(
        vsync: tester,
        value: 1,
        duration: const Duration(milliseconds: 320),
      );
      final insert = AnimationController.unbounded(vsync: tester, value: 1);
      final present = AnimationController(vsync: tester, value: 1);
      final keyExit = AnimationController(vsync: tester);
      var current = true;
      final old = UnlockMotion.relock(
        unlock: unlock,
        insert: insert,
        present: present,
        keyExit: keyExit,
        duration: const Duration(milliseconds: 320),
        isCurrent: () => current,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final interrupted = unlock.value;
      current = false;
      UnlockMotion.restoreKey(insert: insert, keyExit: keyExit);
      final forward = unlock.forward();
      expect(unlock.value, interrupted);
      await tester.pumpAndSettle();
      await forward;
      await old;
      expect(keyExit.value, 0);
      expect(unlock.value, 1);
      expect(insert.value, 1);
      expect(present.value, 1);
      unlock.dispose();
      insert.dispose();
      present.dispose();
      keyExit.dispose();
    },
  );
  testWidgets(
    'reduced-motion and visibility retirement settle every exit ticker immediately',
    (tester) async {
      final unlock = AnimationController(vsync: tester, value: 1);
      final insert = AnimationController.unbounded(vsync: tester, value: 1);
      final present = AnimationController(vsync: tester, value: 1);
      final keyExit = AnimationController(vsync: tester);
      var current = true;
      final old = UnlockMotion.relock(
        unlock: unlock,
        insert: insert,
        present: present,
        keyExit: keyExit,
        duration: const Duration(milliseconds: 320),
        isCurrent: () => current,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      current = false;
      UnlockMotion.retire(
        unlock: unlock,
        insert: insert,
        present: present,
        keyExit: keyExit,
      );
      expect(keyExit.value, 1);
      expect(
        [unlock, insert, present, keyExit].any((c) => c.isAnimating),
        isFalse,
      );
      await old;
      await tester.pump(const Duration(seconds: 1));
      expect(unlock.value, 0);
      expect(insert.value, 0);
      expect(present.value, 0);
      unlock.dispose();
      insert.dispose();
      present.dispose();
      keyExit.dispose();
    },
  );
  testWidgets(
    'repeated cancels retire stale callbacks before the next unlock',
    (tester) async {
      final unlock = AnimationController(vsync: tester, value: 1);
      final insert = AnimationController.unbounded(vsync: tester, value: 1);
      final present = AnimationController(vsync: tester, value: 1);
      final keyExit = AnimationController(vsync: tester);
      addTearDown(() {
        unlock.dispose();
        insert.dispose();
        present.dispose();
        keyExit.dispose();
      });
      var epoch = 1;
      final first = UnlockMotion.relock(
        unlock: unlock,
        insert: insert,
        present: present,
        keyExit: keyExit,
        duration: const Duration(milliseconds: 320),
        isCurrent: () => epoch == 1,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      epoch = 2;
      final replacement = UnlockMotion.relock(
        unlock: unlock,
        insert: insert,
        present: present,
        keyExit: keyExit,
        duration: const Duration(milliseconds: 320),
        isCurrent: () => epoch == 2,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(insert.value, 1);
      expect(keyExit.value, lessThan(1));
      await tester.pumpAndSettle();
      await first;
      await replacement;
      expect(keyExit.value, 1);
      expect(present.value, 0);
      UnlockMotion.restoreKey(insert: insert, keyExit: keyExit);
      expect(keyExit.value, 0);
      expect(insert.value, 0);
    },
  );

  testWidgets(
    'three completed cancels each leave a key ready for the next scan',
    (tester) async {
      final unlock = AnimationController(vsync: tester);
      final insert = AnimationController.unbounded(vsync: tester);
      final present = AnimationController(vsync: tester);
      final keyExit = AnimationController(vsync: tester, value: 1);
      addTearDown(() {
        unlock.dispose();
        insert.dispose();
        present.dispose();
        keyExit.dispose();
      });
      for (var attempt = 0; attempt < 3; attempt++) {
        UnlockMotion.restoreKey(insert: insert, keyExit: keyExit);
        expect(keyExit.value, 0);
        expect(
          UnlockMotion.pose(insert: insert.value, unlock: unlock.value).keyLift,
          0,
        );
        unlock.value = insert.value = present.value = 1;
        final done = UnlockMotion.relock(
          unlock: unlock,
          insert: insert,
          present: present,
          keyExit: keyExit,
          duration: const Duration(milliseconds: 320),
          isCurrent: () => true,
        );
        await tester.pumpAndSettle();
        await done;
        expect(keyExit.value, 1);
        expect(insert.value, 0);
        expect(present.value, 0);
      }
    },
  );
  group('UnlockMotion.pose', () {
    test('rest pose moves nothing', () {
      final pose = UnlockMotion.pose(insert: 0, unlock: 0);
      expect(pose.keyLift, 0);
      expect(pose.keyTurn, 0);
      expect(pose.shackleLift, 0);
    });

    test('full insertion seats the key without turning it', () {
      final pose = UnlockMotion.pose(insert: 1, unlock: 0);
      expect(pose.keyLift, closeTo(UnlockMotion.keyInsertDistance, 1e-9));
      expect(pose.keyTurn, 0);
      expect(pose.shackleLift, 0);
    });

    test('insertion is clamped to the seated position', () {
      final over = UnlockMotion.pose(insert: 1.4, unlock: 0);
      final under = UnlockMotion.pose(insert: -0.3, unlock: 0);
      expect(over.keyLift, closeTo(UnlockMotion.keyInsertDistance, 1e-9));
      expect(under.keyLift, 0);
    });

    test('the shackle stays shut while the key is still turning', () {
      final pose = UnlockMotion.pose(insert: 1, unlock: 0.3);
      expect(pose.keyTurn, greaterThan(0));
      expect(pose.shackleLift, 0);
    });

    test('finished unlock turns the key and opens the shackle', () {
      final pose = UnlockMotion.pose(insert: 1, unlock: 1);
      expect(pose.keyLift, closeTo(UnlockMotion.keyInsertDistance, 1e-9));
      expect(pose.keyTurn, closeTo(UnlockMotion.keyTurnAngle, 1e-9));
      expect(pose.shackleLift, closeTo(UnlockMotion.shackleLiftDistance, 1e-9));
    });
  });

  group('UnlockMotion timing', () {
    test(
      'the sound starts early enough for its clunk to land on the shackle pop',
      () {
        final unlockMs = UnlockMotion.unlockDuration.inMilliseconds;
        final cueMs = UnlockMotion.soundCuePoint * unlockMs;
        final popMs = UnlockMotion.shackleReleasePoint * unlockMs;
        expect(
          cueMs + UnlockMotion.soundPeakOffset.inMilliseconds,
          closeTo(popMs, 1),
        );
      },
    );

    test('the sound cue fires during the unlock, before the pop', () {
      expect(UnlockMotion.soundCuePoint, greaterThanOrEqualTo(0));
      expect(
        UnlockMotion.soundCuePoint,
        lessThan(UnlockMotion.shackleReleasePoint),
      );
    });
  });

  group('UnlockMotion.hintOpacity', () {
    test('the hint is fully visible before the drag starts', () {
      expect(UnlockMotion.hintOpacity(0), 1);
    });

    test('the hint fades out as soon as the key starts moving', () {
      expect(UnlockMotion.hintOpacity(0.05), inExclusiveRange(0, 1));
      expect(UnlockMotion.hintOpacity(0.2), 0);
      expect(UnlockMotion.hintOpacity(1), 0);
    });
  });

  group('UnlockMotion.shouldCompleteInsertion', () {
    test('springs back when released early and slowly', () {
      expect(
        UnlockMotion.shouldCompleteInsertion(progress: 0.3, upwardVelocity: 0),
        isFalse,
      );
    });

    test('completes when released past the threshold', () {
      expect(
        UnlockMotion.shouldCompleteInsertion(progress: 0.7, upwardVelocity: 0),
        isTrue,
      );
    });

    test('completes on a fast upward fling even from part way', () {
      expect(
        UnlockMotion.shouldCompleteInsertion(
          progress: 0.3,
          upwardVelocity: 1200,
        ),
        isTrue,
      );
    });

    test('a fast downward fling cancels even past the threshold', () {
      expect(
        UnlockMotion.shouldCompleteInsertion(
          progress: 0.7,
          upwardVelocity: -1200,
        ),
        isFalse,
      );
    });
  });
}
