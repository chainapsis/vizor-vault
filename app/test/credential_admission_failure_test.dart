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
    'numeric admission retains status and the bounded nested diagnostic',
    () {
      for (final details in [
        {
          'nativeStatus': 11,
          'diagnostic': {
            'version': 1,
            'phase': 'signing-network-status',
            'reason': 'network-mismatch',
            'nativeStatus': 11,
          },
        },
        {
          'diagnostic': {
            'version': 1,
            'phase': 'signing-network-status',
            'reason': 'network-mismatch',
            'nativeStatus': 11,
          },
          'nativeStatus': 11,
        },
      ]) {
        final failure = credentialAdmissionFailure(
          codec.encodeErrorEnvelope(
            code: 'vault_native_status',
            message: 'PROVIDER',
            details: details,
          ),
        );
        expect(failure.code, 'vault_native_status');
        expect(failure.message, isNull);
        final native = NativeFailure.fromNativeStatusReply(failure.details);
        expect(native.code, 'network_mismatch');
        expect(native.diagnostic?.reason, 'network-mismatch');
        expect(native.diagnostic?.nativeStatus, 11);
      }
    },
  );
  test('numeric admission does not broaden the existing request causes', () {
    for (final status in [30, 33]) {
      final failure = credentialAdmissionFailure(
        codec.encodeErrorEnvelope(
          code: 'vault_native_status',
          details: {'nativeStatus': status},
        ),
      );
      expect(failure.code, 'credential_admission_unavailable');
      expect(failure.details, isNull);
    }
  });
  test(
    'numeric admission rejects unknown types, keys and nested provider data',
    () {
      for (final details in <Object?>[
        null,
        {'nativeStatus': true},
        {'nativeStatus': 11.0},
        {'nativeStatus': '11'},
        {'nativeStatus': -1},
        {'nativeStatus': 0},
        {'nativeStatus': 12},
        {'nativeStatus': 0x100000000},
        {'nativeStatus': 11, 'code': 'native'},
        {
          'nativeStatus': 11,
          'diagnostic': {
            'reason': {'provider': true},
          },
        },
        {
          'nativeStatus': 11,
          'diagnostic': {'version': 1, 'phase': 'unknown'},
        },
      ]) {
        final failure = credentialAdmissionFailure(
          codec.encodeErrorEnvelope(
            code: 'vault_native_status',
            details: details,
          ),
        );
        expect(failure.code, 'vault_native_status');
        expect(failure.details, isNull);
        expect(
          () => NativeFailure.fromNativeStatusReply(failure.details),
          throwsFormatException,
        );
      }
    },
  );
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
