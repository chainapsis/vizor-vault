import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/native/home_presentation_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(
      PlatformHomePresentationClient.channel,
      null,
    ),
  );

  test('motion reset is a strict event and portrait samples can resume', () {
    final reset = HomeRotation.parse({'version': 1, 'reset': true});
    expect(reset.isReset, isTrue);
    for (final malformed in [
      {'version': 1.0, 'reset': true},
      {'version': 1, 'reset': false},
      {'version': 1, 'reset': 1},
      {'version': 1, 'reset': true, 'timestamp': 12},
      {'version': 1, 'reset': true, 'x': 0, 'y': 0, 'z': 0},
    ]) {
      expect(() => HomeRotation.parse(malformed), throwsFormatException);
    }
    final resumed = HomeRotation.parse({
      'version': 1,
      'x': .2,
      'y': -.3,
      'z': 0,
      'timestamp': 42,
    });
    expect(resumed.isReset, isFalse);
    expect(resumed.x, .2);
    expect(resumed.timestamp, 42);
  });

  test(
    'effects replies reject floating versions and malformed samples',
    () async {
      messenger.setMockMethodCallHandler(
        PlatformHomePresentationClient.channel,
        (_) async => {'version': 1.0, 'gyroscope': true},
      );
      await expectLater(
        PlatformHomePresentationClient().prepare(),
        throwsFormatException,
      );
      expect(
        () => HomeRotation.parse({
          'version': 1,
          'x': 0,
          'y': double.nan,
          'z': 0,
          'timestamp': 1,
        }),
        throwsFormatException,
      );
      expect(
        () => HomeRotation.parse({
          'version': 1,
          'x': 0,
          'y': 0,
          'z': 0,
          'timestamp': 1,
          'wallet': 'forbidden',
        }),
        throwsFormatException,
      );
      final rotation = HomeRotation.parse({
        'version': 1,
        'x': .2,
        'y': -.3,
        'z': 0,
        'timestamp': 42.0,
      });
      expect(rotation.x, .2);
      expect(rotation.timestamp, 42);
    },
  );
}
