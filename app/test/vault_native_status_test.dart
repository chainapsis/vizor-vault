import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/generated/vault_native_status.dart';

void main() {
  test('native statuses round trip their explicit numbers', () {
    for (final status in VaultNativeStatus.values) {
      expect(VaultNativeStatus.fromWire(status.wireValue), same(status));
    }
    expect(
      VaultNativeStatus.unsupportedSapling.refusalName,
      'unsupported_address',
    );
    expect(VaultNativeStatus.pqTransparentNotOwned.wireValue, 33);
    expect(
      VaultNativeStatus.fromWire(36),
      VaultNativeStatus.mainnetBlockedPendingAudit,
    );
    expect(
      VaultNativeStatus.fromWire(37),
      VaultNativeStatus.hybridNotSupported,
    );
    expect(VaultNativeStatus.fromWire(38), VaultNativeStatus.feeExceedsMinimum);
    expect(VaultNativeStatus.ok.refusalName, isNull);
  });

  for (final value in <Object?>[
    null,
    true,
    false,
    '33',
    33.0,
    1.5,
    -1,
    12,
    17,
    18,
    32,
    39,
    0x100000000,
  ]) {
    test('native status rejects ${value.runtimeType}: $value', () {
      expect(() => VaultNativeStatus.fromWire(value), throwsFormatException);
    });
  }
}
