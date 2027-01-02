import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/credential_terminal_fixture.dart';
import 'support/wallet_context_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final id = 'ab' * 32;
  final handle = 'cd' * 32;
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('event keeps the Rust status and its generated refusal name', () {
    final event = SharedSpendEvent.fromNative({
      'version': 1,
      'kind': 'sharedSpend',
      'id': id,
      'phase': 'error',
      'result': {'nativeStatus': 33},
    });
    expect(event, isA<SharedSpendError>());
    expect(
      (event as SharedSpendError).failure.code,
      'pq_transparent_not_owned',
    );
  });

  test(
    'method exception keeps the Rust status and its generated refusal name',
    () async {
      mockCredentialMethods(messenger, channel, (call) async {
        if (call.method == 'startSigningScan') {
          return {
            'version': 1,
            'id': id,
            'handle': handle,
            'phase': 'scanning',
            'replacementCandidate': false,
            'signingRound': true,
          };
        }
        throw PlatformException(
          code: 'vault_native_status',
          details: {'nativeStatus': 33},
        );
      });
      addTearDown(() => mockCredentialMethods(messenger, channel, null));
      final client = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      );
      final session = await client.start(id);
      await expectLater(
        client.acknowledgeRoundScanHidden(id, session.handle),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'pq_transparent_not_owned',
          ),
        ),
      );
    },
  );

  for (final fields in <Map<String, Object?>>[
    {'nativeStatus': true},
    {'nativeStatus': 33.0},
    {'nativeStatus': '33'},
    {'nativeStatus': -1},
    {'nativeStatus': 12},
    {'nativeStatus': 32},
    {'nativeStatus': 38},
    {'nativeStatus': 39},
    {'nativeStatus': 0},
    {'nativeStatus': 0x100000000},
    {'nativeStatus': 33, 'code': 'native'},
    {'nativeStatus': 33, 'extra': true},
  ]) {
    test('malformed error event refuses ${fields.toString()}', () {
      expect(
        () => SharedSpendEvent.fromNative({
          'version': 1,
          'kind': 'sharedSpend',
          'id': id,
          'phase': 'error',
          'result': fields,
        }),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'invalid_shared_spend_event',
          ),
        ),
      );
    });
  }
}
