import 'dart:typed_data';

const credentialChannelName = 'com.keplr.vizor.vault/secret';
const credentialEnvelopeLimit = 4096;
const _int64Max = 0x7fffffffffffffff;

enum CredentialMethod { pin, password }

enum CredentialPurpose { unlock, current, set, confirm, delete, authorize }

enum CredentialFlow {
  unlock,
  setupCreate,
  setupRestore,
  change,
  signing,
  phrase,
  account,
  removal,
  biometricRemoval,
  signingPolicy,
  networkSwitch,
}

enum CredentialAction { back, cancel, switchToPin, switchToPassword }

enum CredentialFeedback {
  none,
  mismatch,
  confirmationMismatch,
  duplicate,
  biometricCancelled,
  faceIDUnavailable,
  touchIDUnavailable,
  biometricsUnavailable,
  biometricsLockedOut,
  delayed,
}

enum CredentialSigningKind { amount, vote, request }

enum CredentialOutcome { completed, cancelled, absent }

enum CredentialFailureCode {
  invalidRequest,
  staleOperation,
  denied,
  unavailable,
  cleanupUncertain,
  busy,
  inactive,
  expired,
  custodyMissing,
  custodyCorrupt,
  transport,
  invalidPayload,
  payloadConsumed,
  disposed,
}

enum CredentialRevocationReason {
  background,
  capture,
  screenshot,
  lock,
  expired,
  selectionReplaced,
  detached,
}

enum PrivacyState { open, locked, empty, lockUnconfirmed, unavailable }

final class CredentialFailure implements Exception {
  const CredentialFailure(this.code);
  final CredentialFailureCode code;
  @override
  String toString() => 'CredentialFailure(${code.name})';
}

bool credentialKeys(Map value, Set<String> keys) =>
    value.length == keys.length && value.keys.every(keys.contains);
bool credentialOperationId(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);
bool validSelectionSession(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(value);
bool _epoch(Object? value) => value is int && value > 0 && value <= _int64Max;
T? _named<T extends Enum>(List<T> values, Object? name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return null;
}

/// An owned, single-submission native capability, never a Rust read grant.
final class CredentialToken {
  CredentialToken._(this._bytes);
  Uint8List? _bytes;
  static CredentialToken? parse(Object? value) =>
      value is Uint8List && value.length == 32 && value.any((b) => b != 0)
      ? CredentialToken._(Uint8List.fromList(value))
      : null;
  Uint8List take() {
    final bytes = _bytes;
    if (bytes == null) {
      throw const CredentialFailure(CredentialFailureCode.staleOperation);
    }
    _bytes = null;
    return bytes;
  }

  /// Lends the capability for one synchronous encode without taking it.
  T borrow<T>(T Function(Uint8List bytes) use) {
    final bytes = _bytes;
    if (bytes == null) {
      throw const CredentialFailure(CredentialFailureCode.staleOperation);
    }
    return use(bytes);
  }

  void dispose() {
    final bytes = _bytes;
    _bytes = null;
    bytes?.fillRange(0, bytes.length, 0);
  }

  @override
  String toString() => 'CredentialToken';
}

sealed class CredentialStep {
  const CredentialStep(this.operation);
  final String operation;
  static CredentialStep? parse(Object? value) {
    if (value is! Map ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !credentialOperationId(value['operation'])) {
      return null;
    }
    final operation = value['operation'] as String;
    const common = {'version', 'operation', 'next'};
    switch (value['next']) {
      case 'needCredential':
        if (!credentialKeys(value, {
          ...common,
          'purpose',
          'method',
          'remainingDelayMs',
          'token',
          'feedback',
        })) {
          return null;
        }
        final purpose = _named(CredentialPurpose.values, value['purpose']);
        final method = _named(CredentialMethod.values, value['method']);
        final feedback = _named(CredentialFeedback.values, value['feedback']);
        final delay = value['remainingDelayMs'];
        if (purpose == null ||
            method == null ||
            feedback == null ||
            feedback == CredentialFeedback.delayed ||
            delay is! int ||
            delay < 0 ||
            delay > 3600000 ||
            (purpose == CredentialPurpose.confirm &&
                method == CredentialMethod.password)) {
          return null;
        }
        final token = CredentialToken.parse(value['token']);
        return token == null
            ? null
            : NeedCredential(
                operation,
                purpose,
                method,
                delay,
                token,
                feedback,
              );
      case 'done':
        if (!credentialKeys(value, {...common, 'result'})) return null;
        final result = CredentialResult.parse(value['result']);
        return result == null ? null : CredentialDone(operation, result);
      case 'failed':
        if (!credentialKeys(value, {...common, 'code'})) return null;
        final code = _named(CredentialFailureCode.values, value['code']);
        return code == null ||
                const {
                  CredentialFailureCode.transport,
                  CredentialFailureCode.invalidPayload,
                  CredentialFailureCode.payloadConsumed,
                  CredentialFailureCode.disposed,
                }.contains(code)
            ? null
            : CredentialFailed(operation, code);
      default:
        return null;
    }
  }
}

final class NeedCredential extends CredentialStep {
  const NeedCredential(
    super.operation,
    this.purpose,
    this.method,
    this.remainingDelayMs,
    this.token,
    this.feedback,
  );
  final CredentialPurpose purpose;
  final CredentialMethod method;
  final int remainingDelayMs;
  final CredentialToken token;
  final CredentialFeedback feedback;
}

final class CredentialDone extends CredentialStep {
  const CredentialDone(super.operation, this.result);
  final CredentialResult result;
}

final class CredentialFailed extends CredentialStep {
  const CredentialFailed(super.operation, this.code);
  final CredentialFailureCode code;
}

/// The purpose client alone decodes value with its existing closed decoder.
final class CredentialResult {
  const CredentialResult(
    this.outcome,
    this.selectionSession,
    this.biometricEnrollmentRetired,
    this.value,
  );
  final CredentialOutcome outcome;
  final String? selectionSession;
  final bool biometricEnrollmentRetired;
  final Map<Object?, Object?>? value;
  static CredentialResult? parse(Object? value) {
    if (value is! Map ||
        !credentialKeys(value, {
          'outcome',
          'selectionSession',
          'biometricEnrollmentRetired',
          'value',
        })) {
      return null;
    }
    final outcome = _named(CredentialOutcome.values, value['outcome']);
    final session = value['selectionSession'];
    final retired = value['biometricEnrollmentRetired'];
    final payload = value['value'];
    if (outcome == null ||
        (session != null && !selectionSessionValid(session)) ||
        retired is! bool ||
        (retired && outcome != CredentialOutcome.completed) ||
        (payload != null && payload is! Map)) {
      return null;
    }
    return CredentialResult(
      outcome,
      session as String?,
      retired,
      payload == null ? null : Map.unmodifiable(payload as Map),
    );
  }

  static bool selectionSessionValid(Object? value) =>
      validSelectionSession(value);
}

/// Process-local OS privacy generations; unrelated to the Rust selection session.
final class PrivacyCover {
  const PrivacyCover(this.coverEpoch, this.selectionEpoch, this.state);
  final int coverEpoch, selectionEpoch;
  final PrivacyState state;
  Map<String, Object> get fields => {
    'version': 1,
    'coverEpoch': coverEpoch,
    'selectionEpoch': selectionEpoch,
    'state': state.name,
  };
  static PrivacyCover? parse(Object? value) {
    if (value is! Map ||
        !credentialKeys(value, {
          'version',
          'coverEpoch',
          'selectionEpoch',
          'state',
        }) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !_epoch(value['coverEpoch']) ||
        !_epoch(value['selectionEpoch'])) {
      return null;
    }
    final state = _named(PrivacyState.values, value['state']);
    return state == null
        ? null
        : PrivacyCover(
            value['coverEpoch'] as int,
            value['selectionEpoch'] as int,
            state,
          );
  }

  bool supersedes(PrivacyCover other) =>
      coverEpoch > other.coverEpoch && selectionEpoch >= other.selectionEpoch;
  @override
  bool operator ==(Object other) =>
      other is PrivacyCover &&
      coverEpoch == other.coverEpoch &&
      selectionEpoch == other.selectionEpoch &&
      state == other.state;
  @override
  int get hashCode => Object.hash(coverEpoch, selectionEpoch, state);
}

sealed class PrivacyReadyResult {
  const PrivacyReadyResult();
  static PrivacyReadyResult? parse(Object? value) {
    if (value is! Map || value['version'] is! int || value['version'] != 1) {
      return null;
    }
    if (credentialKeys(value, {'version', 'status'})) {
      return switch (value['status']) {
        'released' => const PrivacyReleased(),
        'unsafe' => const PrivacyUnsafe(),
        _ => null,
      };
    }
    if (value['status'] != 'stale' ||
        !credentialKeys(value, {
          'version',
          'status',
          'coverEpoch',
          'selectionEpoch',
          'state',
        })) {
      return null;
    }
    final cover = PrivacyCover.parse(Map.of(value)..remove('status'));
    return cover == null ? null : PrivacyStale(cover);
  }
}

final class PrivacyReleased extends PrivacyReadyResult {
  const PrivacyReleased();
}

final class PrivacyUnsafe extends PrivacyReadyResult {
  const PrivacyUnsafe();
}

final class PrivacyStale extends PrivacyReadyResult {
  const PrivacyStale(this.current);
  final PrivacyCover current;
}

final class OperationRevoked {
  const OperationRevoked(this.operation, this.reason);
  final String operation;
  final CredentialRevocationReason reason;
  static OperationRevoked? parse(Object? value) {
    if (value is! Map ||
        !credentialKeys(value, {'version', 'operation', 'reason'}) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !credentialOperationId(value['operation'])) {
      return null;
    }
    final reason = _named(CredentialRevocationReason.values, value['reason']);
    return reason == null
        ? null
        : OperationRevoked(value['operation'] as String, reason);
  }
}
