import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/app_version_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppVersionClient.channel, null),
  );

  test(
    'public package version is read with no key or owner arguments',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(AppVersionClient.channel, (call) async {
            calls.add(call);
            return {
              'version': 1,
              'name': '0.1.0',
              'build': '2026101909',
              'supportedNetworkUpgrade': 'public upgrade',
            };
          });
      final value = await AppVersionClient().read();
      expect(value!.label, '0.1.0 (2026101909)');
      expect(value.supportedNetworkUpgrade, 'public upgrade');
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
            AppVersionClient.channel,
            (_) async => throw PlatformException(code: 'unavailable'),
          );
      expect(await AppVersionClient().read(), isNull);
    },
  );

  test('malformed metadata is never presented as a verified version', () {
    for (final value in [
      null,
      {},
      {'version': 1, 'name': '0.1.0', 'build': '2'},
      for (final bad in [
        {'version': 1.0},
        {'name': null},
        {'build': 2},
        {'name': '0.1.0\n'},
        {'supportedNetworkUpgrade': null},
        {'supportedNetworkUpgrade': ''},
        {'supportedNetworkUpgrade': 7},
        {'supportedNetworkUpgrade': 'NU7\n'},
        {'supportedNetworkUpgrade': 'x' * 81},
        {'extra': true},
      ])
        {
          'version': 1,
          'name': '0.1.0',
          'build': '2',
          'supportedNetworkUpgrade': 'public upgrade',
          ...bad,
        },
    ]) {
      expect(AppVersionMetadata.fromReply(value), isNull);
    }
  });
}
