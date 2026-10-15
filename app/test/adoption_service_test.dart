import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/adoption_service.dart';
import 'package:seal/data/native_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const id = 'abababababababababababababababababababababababababababababababab';
  Matcher fails(String code) => throwsA(
    isA<NativeFailure>().having((failure) => failure.code, 'code', code),
  );

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'adoption sends only an exact operation id and terminal status',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments, {'version': 1, 'id': id});
        return {
          'version': 1,
          'id': id,
          'status': call.method == 'adoptVaultNetwork' ? 'adopted' : 'absent',
        };
      });
      final service = PlatformAdoptionService();
      expect(service.isSupported, isTrue);
      await service.launch(id);
      await service.cancel(id);
    },
  );

  test('malformed or expanded replies never become adoption success', () async {
    for (final reply in <Object?>[
      null,
      {},
      {'version': 1.0, 'id': id, 'status': 'adopted'},
      {'version': 1, 'id': 'ff' * 32, 'status': 'adopted'},
      {'version': 1, 'id': id, 'status': 'ready'},
      {'version': 1, 'id': id, 'status': 'adopted', 'approved': true},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        PlatformAdoptionService().launch(id),
        fails('invalid_adoption_result'),
      );
    }
  });

  test(
    'invalid ids and unsupported platforms do not call native adoption',
    () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        calls++;
        return null;
      });
      await expectLater(
        PlatformAdoptionService().launch('z' * 64),
        fails('invalid_adoption_id'),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final unsupported = PlatformAdoptionService();
      expect(unsupported.isSupported, isFalse);
      await expectLater(
        unsupported.launch(id),
        fails('adoption_not_supported'),
      );
      expect(calls, 0);
    },
  );

  test('native failure codes remain typed for product handling', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(
        code: 'vault_adoption_incomplete',
        message: 'private provider detail',
      ),
    );
    await expectLater(
      PlatformAdoptionService().launch(id),
      fails('vault_adoption_incomplete'),
    );
  });
}
