import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/native_service.dart';
import 'package:haze/data/phrase_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const id = 'abababababababababababababababababababababababababababababababab';
  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((value) => value.code, 'code', code));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('phrase viewing exchanges only exact id and terminal status', () async {
    for (final outcome in PhraseOutcome.values) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'launchPhraseView');
        expect(call.arguments, {'version': 1, 'id': id});
        return {'version': 1, 'id': id, 'status': outcome.name};
      });
      expect(await PlatformPhraseService().launch(id), outcome);
    }
    for (final status in ['closed', 'absent']) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'cancelPhraseView');
        expect(call.arguments, {'version': 1, 'id': id});
        return {'version': 1, 'id': id, 'status': status};
      });
      await PlatformPhraseService().cancel(id);
    }
  });

  test(
    'expanded secret-shaped or mismatched replies never become success',
    () async {
      for (final reply in [
        null,
        {},
        {'version': 1.0, 'id': id, 'status': 'closed'},
        {'version': 1, 'id': 'ff' * 32, 'status': 'closed'},
        {'version': 1, 'id': id, 'status': 'ready'},
        {
          'version': 1,
          'id': id,
          'status': 'closed',
          'words': [1],
        },
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          PlatformPhraseService().launch(id),
          fails('invalid_phrase_result'),
        );
        await expectLater(
          PlatformPhraseService().cancel(id),
          fails('vault_storage'),
        );
      }
    },
  );

  test('invalid ids are rejected before native launch', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    for (final bad in ['', 'a' * 63, 'A' * 64, 'z' * 64]) {
      await expectLater(
        PlatformPhraseService().launch(bad),
        fails('invalid_phrase_id'),
      );
    }
    expect(calls, 0);
  });

  test(
    'unknown provider details cannot become product copy or an absence proof',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(
          code: 'private-detail',
          message: 'never forward this',
        ),
      );
      await expectLater(
        PlatformPhraseService().launch(id),
        fails('phrase_unavailable'),
      );
      await expectLater(
        PlatformPhraseService().cancel(id),
        fails('vault_storage'),
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw MissingPluginException(),
      );
      await expectLater(
        PlatformPhraseService().launch(id),
        fails('phrase_not_supported'),
      );
    },
  );
}
