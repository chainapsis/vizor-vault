import 'native_service.dart';
import 'native_support_diagnostic.dart';

enum CustodyFaultKind { missing, corrupt }

/// Only fixed native protected-storage failures enter this domain. Request,
/// rendering and generic native errors cannot establish custody corruption.
final class CustodyFault extends NativeFailure {
  const CustodyFault.missing({super.diagnostic})
    : kind = CustodyFaultKind.missing,
      super('vault_custody_missing');
  const CustodyFault.corrupt({super.diagnostic})
    : kind = CustodyFaultKind.corrupt,
      super('vault_custody_corrupt');

  final CustodyFaultKind kind;

  static CustodyFault? fromCode(
    String code, {
    NativeSupportDiagnostic? diagnostic,
  }) => switch (code) {
    'vault_custody_missing' => CustodyFault.missing(diagnostic: diagnostic),
    'vault_custody_corrupt' => CustodyFault.corrupt(diagnostic: diagnostic),
    _ => null,
  };
}
