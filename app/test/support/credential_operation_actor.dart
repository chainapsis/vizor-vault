import 'dart:async';

import 'package:flutter/services.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';

/// Synthetic native actor: one-use capability admission and durable terminal truth.
class CredentialOperationActor implements CredentialOperationClient {
  final biometrics = StreamController<BiometricStarted>.broadcast(sync: true);
  @override
  Stream<BiometricStarted> get biometricStarts => biometrics.stream;
  int biometricRetries = 0;
  Future<CredentialStep> Function(String)? onBiometricRetry;
  @override
  Future<CredentialStep> retryBiometric(
    String operation,
    CredentialToken token,
  ) {
    final bytes = token.take();
    final capability = bytes.join(',');
    bytes.fillRange(0, bytes.length, 0);
    if (!consumed.add(capability)) {
      return Future.value(
        CredentialFailed(operation, CredentialFailureCode.staleOperation),
      );
    }
    biometricRetries++;
    return onBiometricRetry?.call(operation) ??
        Future.value(CredentialDone(operation, terminal));
  }

  final covers = StreamController<PrivacyCover>.broadcast(sync: true);
  final revoked = StreamController<OperationRevoked>.broadcast(sync: true);
  final submissions = <String>[];
  final readyCalls = <PrivacyCover>[];
  final consumed = <String>{};
  void Function(Uint8List, Uint8List?)? onPayload;
  int issued = 0, revokes = 0, comparisons = 0;
  Future<CredentialStep> Function(String, bool)? onSubmit;
  Future<CredentialStep> Function(String)? onRevoke;
  Future<PrivacyReadyResult> Function(PrivacyCover)? onReady;
  void Function()? onAttach;
  CredentialResult terminal = const CredentialResult(
    CredentialOutcome.cancelled,
    null,
    false,
    null,
  );
  NeedCredential need(
    String operation, {
    CredentialPurpose purpose = CredentialPurpose.unlock,
    CredentialMethod method = CredentialMethod.pin,
    int delay = 0,
    CredentialFeedback feedback = CredentialFeedback.none,
  }) => NeedCredential(
    operation,
    purpose,
    method,
    delay,
    CredentialToken.parse(Uint8List.fromList(List.filled(32, ++issued)))!,
    feedback,
  );
  @override
  Stream<PrivacyCover> get privacyCovers => covers.stream;
  @override
  Stream<OperationRevoked> get revocations => revoked.stream;
  @override
  Future<void> attach() async {
    onAttach?.call();
  }

  @override
  Future<PrivacyReadyResult> ready(PrivacyCover cover) async {
    readyCalls.add(cover);
    return onReady == null ? const PrivacyReleased() : onReady!(cover);
  }

  @override
  Future<CredentialStep> submit(
    String operation,
    CredentialToken token,
    SecretPayload payload, {
    required bool commit,
  }) {
    final bytes = token.take();
    final capability = bytes.join(',');
    bytes.fillRange(0, bytes.length, 0);
    final packet = payload.encodeOnce((primary, confirmation) {
      onPayload?.call(primary, confirmation);
      return const StandardMethodCodec().encodeMethodCall(
        MethodCall('synthetic', {
          'primary': primary,
          'confirmation': confirmation,
        }),
      );
    });
    packet.buffer
        .asUint8List(packet.offsetInBytes, packet.lengthInBytes)
        .fillRange(0, packet.lengthInBytes, 0);
    if (!consumed.add(capability)) {
      return Future.value(
        CredentialFailed(operation, CredentialFailureCode.staleOperation),
      );
    }
    submissions.add(operation);
    comparisons++;
    return onSubmit?.call(operation, commit) ??
        Future.value(CredentialDone(operation, terminal));
  }

  @override
  Future<CredentialStep> changeBack(String operation) async =>
      need(operation, purpose: CredentialPurpose.set);

  @override
  Future<CredentialStep> revoke(String operation) async {
    revokes++;
    return onRevoke == null
        ? CredentialDone(operation, terminal)
        : onRevoke!(operation);
  }

  Future<void> dispose() async {
    await biometrics.close();
    await covers.close();
    await revoked.close();
  }
}
