import 'package:vault/ui/copy/model_copy.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/app_version_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppVersionService.channel, null),
  );

  test(
    'public package version is read with no key or owner arguments',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(AppVersionService.channel, (call) async {
            calls.add(call);
            return {'version': 1, 'name': '0.1.0', 'build': '2026101909'};
          });
      final value = await AppVersionService().read();
      expect(value!.label, '0.1.0 (2026101909)');
      expect(calls, hasLength(1));
      expect(calls.single.method, 'appVersion');
      expect(calls.single.arguments, isNull);
    },
  );

  test(
    'unavailable package metadata stays a nonblocking missing value',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            AppVersionService.channel,
            (_) async => throw PlatformException(code: 'unavailable'),
          );
      expect(await AppVersionService().read(), isNull);
    },
  );

  test('malformed metadata is never presented as a verified version', () {
    for (final value in [
      null,
      {},
      {'version': 1.0, 'name': '0.1.0', 'build': '2'},
      {'version': 1, 'name': null, 'build': null},
      {'version': 1, 'name': '0.1.0', 'build': 2},
      {'version': 1, 'name': '0.1.0\n', 'build': '2'},
      {'version': 1, 'name': '0.1.0', 'build': '2', 'extra': true},
    ]) {
      expect(AppVersionMetadata.fromReply(value), isNull);
    }
  });
}
