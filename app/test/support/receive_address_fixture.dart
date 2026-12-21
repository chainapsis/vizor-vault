import 'package:vizor_vault/core/wallet/signer_network_client.dart';

/// Public synthetic Quantum-Safe half of a My address display.
String quantumSafeAddressFixture([String symbol = 'p']) =>
    '${kSignerNetwork == 'mainnet' ? 'tu1' : 'tutest1'}${symbol * 88}';

Map<String, Object> quantumSafeHalfFixture([String symbol = 'p']) => {
  'address': quantumSafeAddressFixture(symbol),
  'frame': {
    'size': 21,
    'modules': List.generate(21 * 21, (i) => i.isEven ? '1' : '0').join(),
  },
};
