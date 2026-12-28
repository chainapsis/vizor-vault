import 'dart:typed_data';

import 'credential_operation_contract.dart';

/// One submitted set of 24 big-endian BIP39 indices. Rust validates its checksum.
/// This allocation is wiped; Dart/engine copies have no erasure guarantee.
final class RecoveryWordsPayload {
  RecoveryWordsPayload(Uint8List owned) : _bytes = owned {
    if (owned.length != 48 ||
        Iterable.generate(24).any((i) => owned[i * 2] >= 8)) {
      dispose();
      throw const CredentialFailure(CredentialFailureCode.invalidPayload);
    }
  }

  Uint8List? _bytes;
  bool _consumed = false;

  ByteData encodeOnce(ByteData Function(Uint8List indices) encode) {
    final bytes = _bytes;
    if (_consumed || bytes == null) {
      throw const CredentialFailure(CredentialFailureCode.payloadConsumed);
    }
    _consumed = true;
    try {
      return encode(bytes);
    } finally {
      dispose();
    }
  }

  /// Lends the owned indices for one synchronous use without consuming them.
  /// The owner still erases them with [dispose].
  T borrow<T>(T Function(Uint8List indices) use) {
    final bytes = _bytes;
    if (_consumed || bytes == null) {
      throw const CredentialFailure(CredentialFailureCode.payloadConsumed);
    }
    return use(bytes);
  }

  void dispose() {
    final bytes = _bytes;
    _bytes = null;
    bytes?.fillRange(0, bytes.length, 0);
  }

  @override
  String toString() => 'RecoveryWordsPayload';
}

/// Takes ownership of mutable input, exposing it only for one synchronous encode.
/// Clearing this allocation does not erase prior Dart/engine/codec copies.
final class SecretPayload extends _OwnedSecretPair {
  SecretPayload._(this.method, Uint8List primary, Uint8List? confirmation)
    : super(primary, confirmation) {
    final valid = method == CredentialMethod.pin
        ? primary.length == 6 &&
              primary.every((v) => v >= 0x30 && v <= 0x39) &&
              confirmation == null
        : _password(primary) &&
              (confirmation == null || _password(confirmation));
    if (!valid) {
      dispose();
      throw const CredentialFailure(CredentialFailureCode.invalidPayload);
    }
  }

  factory SecretPayload.pin(Uint8List owned) =>
      SecretPayload._(CredentialMethod.pin, owned, null);
  factory SecretPayload.password(Uint8List owned, {Uint8List? confirmation}) =>
      SecretPayload._(CredentialMethod.password, owned, confirmation);

  final CredentialMethod method;
}

/// Bounded raw UTF-8 for Rust's existing passphrase-account normalization and matching.
/// This is never a password credential or an authorization capability.
final class PassphraseAccountPayload extends _OwnedSecretPair {
  PassphraseAccountPayload(Uint8List owned, Uint8List confirmation)
    : super(owned, confirmation) {
    if (owned.isEmpty ||
        owned.length > 256 ||
        confirmation.isEmpty ||
        confirmation.length > 256) {
      dispose();
      throw const CredentialFailure(CredentialFailureCode.invalidPayload);
    }
  }
}

abstract base class _OwnedSecretPair {
  _OwnedSecretPair(this._primary, this._confirmation);
  Uint8List? _primary;
  Uint8List? _confirmation;
  bool _consumed = false;
  bool get isDisposed => _primary == null;
  bool get hasConfirmation => _confirmation != null;

  /// The encoder must finish all reads before returning and retain no input view.
  ByteData encodeOnce(
    ByteData Function(Uint8List primary, Uint8List? confirmation) encode,
  ) {
    if (_consumed || _primary == null) {
      throw const CredentialFailure(CredentialFailureCode.payloadConsumed);
    }
    _consumed = true;
    try {
      return encode(_primary!, _confirmation);
    } finally {
      dispose();
    }
  }

  void dispose() {
    final primary = _primary;
    final confirmation = _confirmation;
    _primary = null;
    _confirmation = null;
    primary?.fillRange(0, primary.length, 0);
    confirmation?.fillRange(0, confirmation.length, 0);
  }

  @override
  String toString() => 'SecretPayload';
}

bool _password(Uint8List value) =>
    value.length >= 8 &&
    value.length <= 64 &&
    value.every((v) => v >= 0x21 && v <= 0x7e);
