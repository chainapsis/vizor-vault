import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'device.dart';

/// A Flutter challenge correlates one already-reserved Rust operation. Only
/// the Rust reply to a fresh PIN can complete it. The local token is never a
/// custody grant, a substitute credential, or an input to the signing API.
final class DesktopCredentials implements CredentialOperationClient {
  DesktopCredentials(this.device, {required this.mismatch});
  final Device device;
  final bool mismatch;
  late final CredentialRouteController routes;
  String? _operation;
  CredentialToken? _token;
  Future<void> Function(Uint8List)? _send;

  Future<T> request<T extends Object>(
    CredentialFlow flow,
    Future<T> Function(Uint8List) send, {
    String? id,
    void Function(T)? discard,
  }) async {
    final operation = id ?? newPrivateOperationId();
    T? receipt;
    try {
      final result = await routes.run(operation, flow, () async {
        if (_operation != null || device.closed) {
          throw const NativeFailure('inactive');
        }
        final random = Random.secure();
        final bytes = Uint8List.fromList(
          List.generate(32, (_) => random.nextInt(256)),
        );
        final token = CredentialToken.parse(bytes);
        bytes.fillRange(0, bytes.length, 0);
        if (token == null) throw const NativeFailure('inactive');
        _operation = operation;
        _token = token;
        _send = (pin) async {
          final value = await send(pin);
          if (_operation != operation || device.closed) {
            discard?.call(value);
            throw const NativeFailure('inactive');
          }
          receipt = value;
        };
        final unlock = flow == CredentialFlow.unlock;
        return NeedCredential(
          operation,
          unlock ? CredentialPurpose.unlock : CredentialPurpose.authorize,
          CredentialMethod.pin,
          0,
          token,
          unlock && mismatch
              ? CredentialFeedback.mismatch
              : CredentialFeedback.none,
        );
      });
      if (result.outcome != CredentialOutcome.completed ||
          device.closed ||
          _operation != operation ||
          receipt == null) {
        throw const NativeFailure('cancelled');
      }
      final value = receipt!;
      receipt = null;
      return value;
    } catch (_) {
      // The helper was already waiting on a native credential reservation
      // before this route was presented. Failure to show it must retire it.
      device.invalidate();
      rethrow;
    } finally {
      if (_operation == operation) _clear();
      if (receipt != null) discard?.call(receipt!);
    }
  }

  void _clear() {
    _token?.dispose();
    _token = null;
    _operation = null;
    _send = null;
  }

  @override
  Future<CredentialStep> submit(
    String operation,
    CredentialToken token,
    SecretPayload payload, {
    required bool commit,
  }) async {
    final send = _send;
    Uint8List? digits;
    try {
      if (commit ||
          payload.method != CredentialMethod.pin ||
          !identical(token, _token) ||
          _operation != operation ||
          send == null) {
        return CredentialFailed(
          operation,
          CredentialFailureCode.staleOperation,
        );
      }
      _token = null;
      _send = null;
      token.dispose();
      final data = payload.encodeOnce(
        (primary, _) => ByteData.sublistView(Uint8List.fromList(primary)),
      );
      digits = Uint8List.sublistView(data);
      await send(digits);
      if (_operation != operation || device.closed) {
        return CredentialFailed(operation, CredentialFailureCode.inactive);
      }
      return CredentialDone(
        operation,
        CredentialResult(
          CredentialOutcome.completed,
          device.session,
          false,
          null,
        ),
      );
    } on DeviceFailure {
      return CredentialFailed(operation, CredentialFailureCode.denied);
    } finally {
      payload.dispose();
      if (digits != null) digits.fillRange(0, digits.length, 0);
    }
  }

  @override
  Future<CredentialStep> revoke(String operation) async {
    if (_operation == operation) {
      _clear();
      if (!device.closed) await device.cancel();
    }
    return CredentialDone(
      operation,
      const CredentialResult(CredentialOutcome.cancelled, null, false, null),
    );
  }

  @override
  Future<CredentialStep> changeBack(String operation) => revoke(operation);

  @override
  Stream<BiometricStarted> get biometricStarts => const Stream.empty();

  @override
  Future<CredentialStep> retryBiometric(
    String operation,
    CredentialToken token,
  ) async {
    token.dispose();
    return CredentialFailed(operation, CredentialFailureCode.unavailable);
  }

  @override
  Stream<OperationRevoked> get revocations => const Stream.empty();
  @override
  Stream<PrivacyCover> get privacyCovers => const Stream.empty();
  @override
  Future<void> attach() async => throw const NativeFailure('inactive');
  @override
  Future<PrivacyReadyResult> ready(PrivacyCover cover) async =>
      const PrivacyUnsafe();
}
