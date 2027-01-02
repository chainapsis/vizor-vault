import '../native/generated/vault_native_status.dart';

/// Presentation checks only. Rust verifies the receiver, keys and checksum.
bool isHybridAddress(String address, String network) =>
    (switch (network) {
      'mainnet' =>
        address.length == mainnetHybridAddressBytes &&
            address.startsWith('zu1'),
      'testnet' =>
        address.length == testnetHybridAddressBytes &&
            address.startsWith('zutest1'),
      _ => false,
    }) &&
    RegExp(r'^[a-z0-9]+$').hasMatch(address);
