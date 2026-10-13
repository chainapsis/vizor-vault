import 'native_service.dart';

enum CustodyFaultKind { missing, corrupt }

/// Only fixed native protected-storage failures enter this domain. Request,
/// rendering and generic native errors cannot establish custody corruption.
final class CustodyFault extends NativeFailure {
  const CustodyFault.missing()
    : kind = CustodyFaultKind.missing,
      super('vault_custody_missing');
  const CustodyFault.corrupt()
    : kind = CustodyFaultKind.corrupt,
      super('vault_custody_corrupt');

  final CustodyFaultKind kind;

  static CustodyFault? fromCode(String code) => switch (code) {
    'vault_custody_missing' => const CustodyFault.missing(),
    'vault_custody_corrupt' => const CustodyFault.corrupt(),
    _ => null,
  };
}
