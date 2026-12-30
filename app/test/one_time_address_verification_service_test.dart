import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/native/experimental_setting_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const service =
      PlatformExperimentalSettingClient.oneTimeAddressVerification();

  Matcher unavailable() => throwsA(
    isA<NativeFailure>().having(
      (failure) => failure.code,
      'code',
      'one_time_address_verification_setting_unavailable',
    ),
  );

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('read and set use the exact versioned native contract', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {
        'version': 1,
        'enabled': call.method == 'oneTimeAddressVerificationSet',
      };
    });

    expect((await service.read()).enabled, isFalse);
    expect((await service.set(enabled: true)).enabled, isTrue);
    expect(calls.map((call) => call.method), [
      'oneTimeAddressVerificationRead',
      'oneTimeAddressVerificationSet',
    ]);
    expect(calls[0].arguments, {'version': 1});
    expect(calls[1].arguments, {'version': 1, 'enabled': true});
  });

  test('rejects every non-canonical native response', () async {
    for (final response in <Object?>[
      null,
      const <String, Object?>{},
      {'version': 1.0, 'enabled': false},
      {'version': 2, 'enabled': false},
      {'version': 1, 'enabled': 0},
      {'version': 1, 'enabled': false, 'extra': false},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => response);
      await expectLater(service.read(), unavailable());
    }
  });

  for (final code in [
    'one_time_address_verification_setting_unavailable',
    'vault_busy',
  ]) {
    test(
      'only an explicit unavailable read authorizes repair for $code',
      () async {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: code),
        );
        final ordinary = throwsA(
          allOf(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              'one_time_address_verification_setting_unavailable',
            ),
            isNot(isA<ExperimentalSettingNeedsRepair>()),
          ),
        );
        await expectLater(
          service.read(),
          code == 'vault_busy'
              ? ordinary
              : throwsA(
                  isA<ExperimentalSettingNeedsRepair>().having(
                    (failure) => failure.code,
                    'code',
                    code,
                  ),
                ),
        );
        await expectLater(service.set(enabled: true), ordinary);
      },
    );
  }

  test('bounds channel failures to a setting-scoped failure', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(
        code: 'vault_custody_corrupt',
        message: 'private details',
      ),
    );

    await expectLater(service.read(), unavailable());
    await expectLater(service.set(enabled: true), unavailable());
  });
}
