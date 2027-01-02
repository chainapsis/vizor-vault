/// Presentation checks only. Rust verifies the receiver, keys and checksum.
bool isHybridAddress(String address, String network) =>
    (switch (network) {
      'mainnet' => address.length == 2621 && address.startsWith('zu1'),
      'testnet' => address.length == 2625 && address.startsWith('zutest1'),
      _ => false,
    }) &&
    RegExp(r'^[a-z0-9]+$').hasMatch(address);
