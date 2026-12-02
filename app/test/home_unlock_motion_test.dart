import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/motion/unlock_motion.dart';

void main() {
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
