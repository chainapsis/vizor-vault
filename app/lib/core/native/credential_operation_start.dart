import 'package:flutter/services.dart';

import 'credential_operation_client.dart';
import 'credential_operation_contract.dart';
import 'native_client.dart';
import 'privacy_event_client.dart';

/// One fresh credential child under an existing purpose/immutable-intent owner.
Future<CredentialResult> runCredentialOperation(
  CredentialOperationRunner? runner,
  CredentialFlow flow,
  String method,
  Map<String, Object> arguments,
) async {
  if (runner == null) throw const NativeFailure('vault_unavailable');
  final operation = newPrivateOperationId();
  try {
    return await runner.run(operation, flow, () async {
      const codec = StandardMethodCodec();
      final packet = codec.encodeMethodCall(
        MethodCall(method, {...arguments, 'operation': operation}),
      );
      try {
        if (packet.lengthInBytes > credentialEnvelopeLimit)
          throw const CredentialFailure(CredentialFailureCode.invalidRequest);
        final reply = await ServicesBinding.instance.defaultBinaryMessenger
            .send(PlatformCapabilityClient.channel.name, packet);
        if (reply == null ||
            reply.lengthInBytes < 2 ||
            reply.lengthInBytes > credentialEnvelopeLimit ||
            reply.getUint8(0) != 0) {
          throw const CredentialFailure(CredentialFailureCode.transport);
        }
        final step = CredentialStep.parse(codec.decodeEnvelope(reply));
        if (step == null || step.operation != operation) {
          if (step is NeedCredential) step.token.dispose();
          throw const CredentialFailure(CredentialFailureCode.transport);
        }
        return step;
      } finally {
        packet.buffer
            .asUint8List(packet.offsetInBytes, packet.lengthInBytes)
            .fillRange(0, packet.lengthInBytes, 0);
      }
    });
  } on CredentialFailure catch (failure) {
    throw NativeFailure(switch (failure.code) {
      CredentialFailureCode.cleanupUncertain => 'vault_storage',
      CredentialFailureCode.inactive => 'vault_inactive',
      CredentialFailureCode.expired => 'vault_expired',
      CredentialFailureCode.busy => 'vault_busy',
      CredentialFailureCode.denied => 'vault_denied',
      _ => 'vault_unavailable',
    });
  }
}

/// This unwraps the envelope only. The purpose's closed decoder owns validation.
Map<String, dynamic> credentialPurposeValue(CredentialResult result) {
  final value = result.value;
  if (value == null || value.keys.any((key) => key is! String)) {
    throw NativeFailure(
      result.outcome == CredentialOutcome.cancelled
          ? 'vault_cancelled'
          : 'vault_unavailable',
    );
  }
  return Map<String, dynamic>.from(value);
}
