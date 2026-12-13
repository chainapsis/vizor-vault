import 'package:flutter/services.dart';

import 'credential_operation_client.dart';
import 'credential_admission_failure.dart';
import 'credential_operation_contract.dart';
import 'custody_fault.dart';
import 'native_client.dart';
import 'privacy_event_client.dart';

/// One fresh credential child under an existing purpose/immutable-intent owner.
Future<CredentialResult> runCredentialOperation(
  CredentialOperationRunner? runner,
  CredentialFlow flow,
  String method,
  Map<String, Object> arguments, {
  void Function(Object?)? checkPurposeFailure,
  void Function(String)? onOperation,
}) async {
  if (runner == null) throw const NativeFailure('vault_unavailable');
  final operation = newPrivateOperationId();
  try {
    return await runner.run(operation, flow, () async {
      onOperation?.call(operation);
      const codec = StandardMethodCodec();
      final packet = codec.encodeMethodCall(
        MethodCall(method, {...arguments, 'operation': operation}),
      );
      try {
        if (packet.lengthInBytes > credentialEnvelopeLimit) {
          throw const CredentialFailure(CredentialFailureCode.invalidRequest);
        }
        final reply = await ServicesBinding.instance.defaultBinaryMessenger
            .send(PlatformCapabilityClient.channel.name, packet);
        if (reply == null ||
            reply.lengthInBytes < 2 ||
            reply.lengthInBytes > credentialEnvelopeLimit) {
          throw const CredentialFailure(CredentialFailureCode.transport);
        }
        if (reply.getUint8(0) != 0) throw credentialAdmissionFailure(reply);
        final value = codec.decodeEnvelope(reply);
        checkPurposeFailure?.call(value);
        final step = CredentialStep.parse(value);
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
    final code = switch (failure.code) {
      CredentialFailureCode.custodyMissing => 'vault_custody_missing',
      CredentialFailureCode.custodyCorrupt => 'vault_custody_corrupt',
      CredentialFailureCode.cleanupUncertain => 'vault_storage',
      CredentialFailureCode.inactive => 'vault_inactive',
      CredentialFailureCode.expired => 'vault_expired',
      CredentialFailureCode.busy => 'vault_busy',
      CredentialFailureCode.denied => 'vault_denied',
      _ => 'vault_unavailable',
    };
    throw CustodyFault.fromCode(code) ?? NativeFailure(code);
  }
}

/// This unwraps the envelope only. The purpose's closed decoder owns validation.
Map<String, dynamic>? credentialPurposeValue(CredentialResult result) {
  final value = result.value;
  if (value == null) return null;
  if (value.keys.any((key) => key is! String)) {
    throw const NativeFailure('vault_unavailable');
  }
  return Map<String, dynamic>.from(value);
}
