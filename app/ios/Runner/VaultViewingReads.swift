import Darwin
import Foundation

struct IOSPreparedRoundSnapshot {
  let binding: [UInt8]
  let byteCount: Int
}

/// Viewing-only operations never borrow the selected wallet payload.
/// The coordinator retains admission, worker scheduling and final delivery.
enum IOSVaultViewingReads {
  static func reviewSigningRound(
    sessions: IOSVaultNativeSessions,
    token: VaultNativeToken,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool,
    prepared: IOSPreparedRoundSnapshot? = nil
  ) -> Result<IOSSigningRoundReview, IOSVaultFailure> {
    guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
    var native = prepared == nil ? sessions.reviewRound(token) : sessions.preparedReviewRound(token)
    defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
    var binding = withUnsafeBytes(of: &native.review_binding) { Array($0) }
    withUnsafeMutableBytes(of: &native.review_binding) { IOSSharedSpendBytes.erase($0) }
    let buffer = IOSSigningRoundReviewBuffer(native)
    guard native.status == 0 else {
      let emptyBinding = binding.allSatisfy { $0 == 0 }
      binding.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) }
      guard emptyBinding, buffer.withBytes({ _ in true }) == nil else { return .failure(.storage) }
      switch native.status {
      case 2: return .failure(.cancelled)
      case 5: return .failure(.expired)
      case 7, 14, 15: return .failure(.unavailable)
      default: return .failure(IOSVaultFailure.ownerFailure(native.status) ?? .native)
      }
    }
    guard IOSSharedSpendBytes.sameToken(native.review, token),
          prepared.map({ expected in
            expected.binding == binding && expected.byteCount > 0 &&
              expected.byteCount <= IOSSigningRoundLimits.maximumReviewBytes &&
              buffer.withBytes({ $0.count == expected.byteCount }) == true
          }) ?? true,
          let review = buffer.withBytes({ IOSSigningRoundReview(bytes: $0, binding: binding) }) ?? nil,
          isCurrent(), admission.isCurrent(admissionTicket)
    else {
      binding.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) }
      return .failure(.cancelled)
    }
    return .success(review)
  }

  // Keep the admission mutex out of derivation. Discard a late result before returning.
  static func verifyAddress(
    input: IOSAddressVerificationInput,
    admission: IOSRustAdmission, admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool
  ) -> Result<IOSAddressVerificationResult, IOSVaultFailure> {
    guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
    let verified: Result<IOSAddressVerificationResult, IOSVaultFailure>? = input.withInputs { token, candidate in
      var value = vault_custody_verify_address(token, candidate.baseAddress, candidate.count)
      defer { withUnsafeMutableBytes(of: &value) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      return IOSAddressVerificationResult.accept(
        &value, expected: candidate, expectedNetwork: input.expectedNetwork)
    }
    guard isCurrent(), admission.isCurrent(admissionTicket) else {
      if case .success(let result)? = verified { result.close() }
      return .failure(.cancelled)
    }
    return verified ?? .failure(.cancelled)
  }
}
