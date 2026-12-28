import 'package:vizor_vault/features/account/native/account_client.dart';

import 'current_account_display_fixture.dart';

import 'package:vizor_vault/core/wallet/signer_network_client.dart';

/// Public synthetic post-quantum half of a My address display.
String postQuantumAddressFixture([String symbol = 'p']) =>
    '${kSignerNetwork == 'mainnet' ? 'tu1' : 'tutest1'}${symbol * 88}';

Map<String, Object> postQuantumHalfFixture([String symbol = 'p']) => {
  'address': postQuantumAddressFixture(symbol),
  'frameSize': 21,
};

AccountDisplay receiveDisplayFixture(Map<String, dynamic> metadata) {
  final size = metadata['frameSize'] as int;
  final matrices = <int>[];
  for (final side in [size, 21]) {
    final length = (side * side + 7) >> 3;
    matrices.addAll(List.filled(length - 1, 0xaa));
    matrices.add(0x80);
  }
  return AccountDisplay.fromNative(
    packedDisplayFixture(metadata, matrices),
    receiveAddress: true,
  );
}
