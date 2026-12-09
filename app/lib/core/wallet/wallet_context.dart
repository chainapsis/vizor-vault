import '../native/native_client.dart';

enum WalletContextKind { unavailable, base, passphrase }

/// An observation of one native viewing identity, never an authorization.
final class WalletContextIdentity {
  const WalletContextIdentity(this.kind, this.generation);
  const WalletContextIdentity.unavailable()
    : kind = WalletContextKind.unavailable,
      generation = '0';

  final WalletContextKind kind;
  final String generation;
  bool get available => kind != WalletContextKind.unavailable;

  factory WalletContextIdentity.parse(Object? value) {
    if (value is! Map ||
        value.length != 2 ||
        !value.keys.every(const {'kind', 'generation'}.contains)) {
      throw const NativeFailure('invalid_wallet_context');
    }
    final kind = WalletContextKind.values
        .where((kind) => kind.name == value['kind'])
        .firstOrNull;
    final generation = value['generation'];
    if (kind == null ||
        generation is! String ||
        !RegExp(r'^(0|[1-9][0-9]{0,19})$').hasMatch(generation) ||
        BigInt.parse(generation) > BigInt.parse('18446744073709551615') ||
        (kind == WalletContextKind.unavailable) != (generation == '0')) {
      throw const NativeFailure('invalid_wallet_context');
    }
    return WalletContextIdentity(kind, generation);
  }

  Map<String, Object> get fields => {
    'kind': kind.name,
    'generation': generation,
  };
  @override
  bool operator ==(Object other) =>
      other is WalletContextIdentity &&
      kind == other.kind &&
      generation == other.generation;
  @override
  int get hashCode => Object.hash(kind, generation);
}

/// Bind one channel read to the identity whose label Flutter currently shows.
final class WalletContextCall {
  WalletContextCall(this.current) : expected = current() {
    if (expected?.available != true) {
      throw const NativeFailure('vault_cancelled');
    }
  }
  final WalletContextIdentity? Function() current;
  final WalletContextIdentity? expected;
  Map<String, Object> arguments(Map<String, dynamic> fields) =>
      Map<String, Object>.from({
        ...fields,
        'contextKind': expected!.kind.name,
        'contextGeneration': expected!.generation,
      });
  Map<String, dynamic> unwrap(Object? reply) {
    if (reply is! Map ||
        !reply.containsKey('context') ||
        WalletContextIdentity.parse(reply['context']) != expected ||
        current() != expected) {
      throw const NativeFailure('vault_context_changed');
    }
    return Map<String, dynamic>.from(reply)..remove('context');
  }
}
