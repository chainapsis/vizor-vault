import 'package:flutter/services.dart';

import 'credential_operation_contract.dart';

/// Shared bounded, success-envelope-only exchange. Owns and wipes its packet.
Future<T> exchangeSecretChannel<T>(
  BinaryMessenger messenger,
  ByteData owned,
  T Function(ByteData) decode, {
  bool wipeReply = false,
  required bool Function() disposed,
}) async {
  ByteData? ownedReply;
  try {
    // The engine copies the request synchronously. A delayed or lost reply
    // must not keep an additional encoded credential alive.
    final Future<ByteData?>? pending;
    try {
      if (disposed() || owned.lengthInBytes > credentialEnvelopeLimit) {
        throw const CredentialFailure(CredentialFailureCode.transport);
      }
      pending = messenger.send(credentialChannelName, owned);
    } finally {
      owned.buffer
          .asUint8List(owned.offsetInBytes, owned.lengthInBytes)
          .fillRange(0, owned.lengthInBytes, 0);
    }
    final reply = await pending;
    // Error-envelope provider strings/details must never be decoded.
    if (disposed() ||
        reply == null ||
        reply.lengthInBytes < 2 ||
        reply.lengthInBytes > credentialEnvelopeLimit ||
        reply.getUint8(0) != 0) {
      throw const CredentialFailure(CredentialFailureCode.transport);
    }
    if (wipeReply) {
      // Engine replies are borrowed and may be immutable. Only this bounded
      // copy is ours to wipe; the engine allocation has no erasure guarantee.
      ownedReply = ByteData.sublistView(
        Uint8List.fromList(
          reply.buffer.asUint8List(reply.offsetInBytes, reply.lengthInBytes),
        ),
      );
    }
    return decode(ownedReply ?? reply);
  } catch (_) {
    throw const CredentialFailure(CredentialFailureCode.transport);
  } finally {
    if (ownedReply != null) {
      ownedReply.buffer
          .asUint8List(ownedReply.offsetInBytes, ownedReply.lengthInBytes)
          .fillRange(0, ownedReply.lengthInBytes, 0);
    }
  }
}
