import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(
      PlatformAppAppearanceClient.channel,
      null,
    ),
  );

  test('the dedicated public channel carries only version and theme', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(PlatformAppAppearanceClient.channel, (
      call,
    ) async {
      calls.add(call);
      return {'version': 1, 'theme': 'dark'};
    });
    final client = PlatformAppAppearanceClient();
    expect(await client.read(), AppAppearance.dark);
    expect(calls.single.method, 'appAppearanceRead');
    expect(calls.single.arguments, {'version': 1});
    expect(await client.write(AppAppearance.dark), AppAppearance.dark);
    expect(calls.last.method, 'appAppearanceWrite');
    expect(calls.last.arguments, {'version': 1, 'theme': 'dark'});
  });

  test('unknown, noncanonical or expanded native replies fail without another write', () async {
    Object? reply;
    var calls = 0;
    messenger.setMockMethodCallHandler(PlatformAppAppearanceClient.channel, (
      _,
    ) async {
      calls++;
      return reply;
    });
    final client = PlatformAppAppearanceClient();
    final invalid = [
      null,
      {'version': true, 'theme': 'dark'},
      {'version': 1.0, 'theme': 'dark'},
      {'version': 2, 'theme': 'dark'},
      {'version': 1, 'theme': 'Dark'},
      {'version': 1, 'theme': 'dark', 'session': 'extra'},
      {'version': 1},
    ];
    for (final value in invalid) {
      reply = value;
      await expectLater(
        client.write(AppAppearance.dark),
        throwsA(isA<NativeFailure>()),
      );
    }
    expect(calls, invalid.length);
  });
}
