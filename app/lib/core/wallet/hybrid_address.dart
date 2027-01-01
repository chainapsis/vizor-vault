/// Presentation checks only. Rust verifies the receiver, keys and checksum.
bool isHybridAddress(String address, String network) =>
    (switch (network) {
      'mainnet' => address.length == 2622 && address.startsWith('zu1'),
      'testnet' => address.length == 2626 && address.startsWith('zutest1'),
      _ => false,
    }) &&
    RegExp(r'^[a-z0-9]+$').hasMatch(address);
