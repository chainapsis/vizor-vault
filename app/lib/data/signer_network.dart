import 'package:flutter/services.dart';

import 'native_service.dart';

/// One build input selects UI validation and the native signing network.
/// Incoming QR data cannot change this selection.
const kSignerNetwork = String.fromEnvironment(
  'SEAL_SIGNER_NETWORK',
  defaultValue: 'testnet',
);

const kSignerNetworkLabel = kSignerNetwork == 'mainnet'
    ? 'Zcash mainnet'
    : kSignerNetwork == 'testnet'
    ? 'Zcash testnet'
    : 'Unsupported network';

const kSupportsExpandedSigningProfiles = kSignerNetwork == 'testnet';

void validateSignerNetwork() {
  if (kSignerNetwork != 'mainnet' && kSignerNetwork != 'testnet') {
    throw StateError('Unsupported signing network build input');
  }
}

Future<void> verifyNativeSignerNetwork() async {
  validateSignerNetwork();
  try {
    final value = await const MethodChannel('com.chainapsis.seal/native')
        .invokeMethod<Object?>('signerNetwork');
    final expected = kSignerNetwork == 'mainnet' ? 1 : 2;
    if (value is! int || value != expected) {
      throw const NativeFailure('vault_network_mismatch');
    }
  } on NativeFailure {
    rethrow;
  } catch (_) {
    throw const NativeFailure('vault_network_mismatch');
  }
}
