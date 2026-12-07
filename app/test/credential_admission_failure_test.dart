import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_admission_failure.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';

void main() {
  const codec = StandardMethodCodec();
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
