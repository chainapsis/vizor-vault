import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_admission_failure.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/credential_operation_start.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/credential_terminal_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  test(
    'signing busy terminal keeps the vault_busy start failure contract',
    () async {
      final controller = CredentialRouteController(appCredentialClient());
      addTearDown(controller.dispose);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'version': 1,
          'operation': (call.arguments as Map)['operation'],
          'next': 'failed',
          'code': 'busy',
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await expectLater(
        runCredentialOperation(
          controller,
          CredentialFlow.signing,
          'finishSharedSpend',
          const {},
        ),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'vault_busy',
          ),
        ),
      );
      expect(controller.phase, CredentialRoutePhase.absent);
    },
  );
  test(
    'fixed custody code survives while invalid provider UTF-8 is skipped',
    () {
      final packet = codec.encodeErrorEnvelope(
        code: 'vault_custody_missing',
        message: 'PROVIDER',
        details: {
          'version': 1,
          'phase': 'protected-read',
          'reason': 'item-not-found',
        },
      );
      final bytes = packet.buffer.asUint8List();
      bytes[bytes.indexOf(80)] = 255;
      final failure = credentialAdmissionFailure(packet);
      expect(failure.code, 'vault_custody_missing');
      expect(failure.message, isNull);
      expect(
        NativeSupportDiagnostic.tryParse(failure.details)?.reason,
        'item-not-found',
      );
    },
  );
  test(
    'unknown codes and expanded or nested details never enter diagnostics',
    () {
      for (final details in [
        {
          'version': 1,
          'phase': 'protected-read',
          'reason': 'storage',
          'provider': 'synthetic',
        },
        {
          'version': 1,
          'phase': 'protected-read',
          'reason': {'nested': true},
        },
        {'version': 1, 'phase': 'unrecognized', 'reason': 'storage'},
      ]) {
        final failure = credentialAdmissionFailure(
          codec.encodeErrorEnvelope(code: 'vault_storage', details: details),
        );
        expect(failure.code, 'vault_storage');
        expect(failure.details, isNull);
      }
      final failure = credentialAdmissionFailure(
        codec.encodeErrorEnvelope(
          code: 'unrecognized-provider-code',
          message: 'synthetic',
          details: {
            'version': 1,
            'phase': 'protected-read',
            'reason': 'storage',
          },
        ),
      );
      expect(credentialAdmissionCodes.contains(failure.code), isFalse);
      expect(failure.message, isNull);
      expect(failure.details, isNull);
    },
  );
}
