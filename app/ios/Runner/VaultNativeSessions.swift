import Foundation

/// Stateless native scheduling adapter. All selection fences, attempt budgets
/// and completion receipts belong to the Rust viewing owner.
struct IOSSessionTransitions {
  typealias Report = (UInt32, UInt64, UInt64) -> VaultSessionTransitionResult
  private let report: Report
  private let milliseconds: () -> UInt64?

  init(report: @escaping Report = { vault_session_transition($0, $1, $2) },
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
    self.report = report
    milliseconds = {
      let value = now() * 1_000
      guard value.isFinite, value >= 0, value < Double(UInt64.max) else { return nil }
      return UInt64(value)
    }
  }

  static func unavailable() -> VaultSessionTransitionResult {
    VaultSessionTransitionResult(status: 9, flags: VAULT_SESSION_LOCK_PENDING | VAULT_SESSION_CLEANUP_FAULT,
      ticket: 0, revision: 0, generation: 0, wallet_epoch: 0, changed: 0, reserved: 0)
  }

  func call(_ command: UInt32, ticket: UInt64 = 0) -> VaultSessionTransitionResult {
    guard let now = milliseconds() else { return Self.unavailable() }
    let result = report(command, now, ticket)
    let validTicket: Bool
    if result.status == 0 {
      switch command {
      case VAULT_SESSION_LOCK_CLAIM, VAULT_SESSION_CLOSE_REQUEST, VAULT_SESSION_ADMISSION_BEGIN: validTicket = result.ticket != 0
      case VAULT_SESSION_LOCK_STEP, VAULT_SESSION_CLOSE_STEP, VAULT_SESSION_LOCK_RECEIPT: validTicket = ticket != 0 && result.ticket == ticket
      default: validTicket = true
      }
    } else { validTicket = true }
    guard VaultNativeStatusTable.sessionTransitionStatuses.contains(result.status),
          result.flags & ~UInt32(63) == 0, result.reserved == 0,
          result.changed <= 1, result.ticket <= UInt64(Int64.max), validTicket else {
      // An unknown transport result is not an exact cleanup acknowledgement.
      _ = report(VAULT_SESSION_CLEANUP_FAILED, now, 0)
      return Self.unavailable()
    }
    return result
  }

  func state() -> VaultSessionTransitionResult { call(VAULT_SESSION_STATE) }
  func claim() throws -> UInt64? {
    let result = call(VAULT_SESSION_LOCK_CLAIM)
    if result.status == VaultStatusCode.pending, result.ticket == 0 { return nil }
    guard result.status == 0, result.ticket != 0 else {
      if result.status == 0 || result.status == VaultStatusCode.pending { _ = call(VAULT_SESSION_CLEANUP_FAILED) }
      throw IOSVaultFailure.storage
    }
    return result.ticket
  }
  func isCurrent(_ ticket: UInt64) -> Bool {
    let receipt = call(VAULT_SESSION_LOCK_RECEIPT, ticket: ticket)
    return receipt.status == 0 && receipt.ticket == ticket
  }
}

protocol IOSVaultNativeSessions {
  func sessionTransition(_ command: UInt32, nowMs: UInt64, ticket: UInt64) -> VaultSessionTransitionResult
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func beginPhrase() -> VaultPhraseBeginResult
  func viewingInstallBegin() -> VaultViewingInstallResult
  func viewingInstallPrepare(_ install: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func viewingInstallCommit(_ install: VaultNativeToken) -> UInt32
  func viewingInstallCancel(_ install: VaultNativeToken) -> UInt32
  func viewingInvalidate() -> UInt32
  func networkWalletRemoved() -> UInt32
  func viewingStatus() -> UInt32
  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32
  func abortDraft(_ token: VaultNativeToken) -> UInt32
  func cancelHandle(_ handle: VaultNativeToken) -> UInt32
  func reset() -> Bool
  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultNativeLeaseResult
  func finishAccountExport(_ lease: VaultNativeToken) -> VaultNativeFinishResult
  func cancelAccountExport(_ lease: VaultNativeToken) -> UInt32
  func renderAccount(_ pairing: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult
  func beginPassphraseContext() -> VaultPassphraseContextBeginResult
  func submitPassphraseContext(
    _ context: VaultNativeToken, _ first: UnsafeBufferPointer<UInt8>,
    _ confirmation: UnsafeBufferPointer<UInt8>
  ) -> UInt32
  func preparePassphraseContext(_ context: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func commitPassphraseContext(_ context: VaultNativeToken) -> UInt32
  func cancelPassphraseContext(_ context: VaultNativeToken) -> UInt32
  func passphraseContextStatus() -> VaultPassphraseContextStateResult
  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult
  func preparedReviewRound(_ candidate: VaultNativeToken) -> VaultRoundReviewResult
  func approveRound(_ review: VaultNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> VaultRoundLeaseResult
  func finishRound(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultRoundResponseResult
  func rollbackRound(_ lease: VaultNativeToken) -> UInt32
  func redisplayRound(_ response: VaultRoundResponseHandle) -> VaultRoundDisplayResult
  func responseFrameRound(_ response: VaultRoundResponseHandle, _ index: UInt32) -> VaultRoundFrameResult
  func pqAccountQr(_ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult
}

/// Direct native custody ABI for sessions that do not substitute it.
extension IOSVaultNativeSessions {
  func sessionTransition(_ command: UInt32, nowMs: UInt64, ticket: UInt64) -> VaultSessionTransitionResult {
    vault_session_transition(command, nowMs, ticket)
  }
  func rollbackRound(_ lease: VaultNativeToken) -> UInt32 { vault_round_rollback(lease) }
  func viewingInstallBegin() -> VaultViewingInstallResult { vault_viewing_install_begin() }
  func viewingInstallPrepare(_ install: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    vault_custody_viewing_install_prepare(install, protected.baseAddress, protected.count)
  }
  func viewingInstallCommit(_ install: VaultNativeToken) -> UInt32 { vault_viewing_install_commit(install) }
  func viewingInstallCancel(_ install: VaultNativeToken) -> UInt32 { vault_viewing_install_cancel(install) }
  func viewingInvalidate() -> UInt32 { vault_viewing_invalidate() }
  func networkWalletRemoved() -> UInt32 { vault_network_wallet_removed() }
  func viewingStatus() -> UInt32 { vault_viewing_status() }
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    vault_custody_network_status(protected.baseAddress, protected.count)
  }
  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult {
    vault_custody_round_review(review)
  }
  func preparedReviewRound(_ candidate: VaultNativeToken) -> VaultRoundReviewResult {
    vault_round_prepared_review(candidate)
  }
  func approveRound(_ review: VaultNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> VaultRoundLeaseResult {
    vault_round_approve(review, binding.baseAddress, binding.count)
  }
  func finishRound(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultRoundResponseResult {
    vault_custody_round_finish(lease, protected.baseAddress, protected.count)
  }
  func redisplayRound(_ response: VaultRoundResponseHandle) -> VaultRoundDisplayResult {
    vault_round_redisplay(response)
  }
  func responseFrameRound(_ response: VaultRoundResponseHandle, _ index: UInt32) -> VaultRoundFrameResult {
    vault_round_response_frame(response, index)
  }

  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultNativeLeaseResult {
    vault_custody_export_begin(kind.rawValue, intent.baseAddress, intent.count)
  }
  func finishAccountExport(_ lease: VaultNativeToken) -> VaultNativeFinishResult {
    vault_custody_export_finish(lease)
  }
  func cancelAccountExport(_ lease: VaultNativeToken) -> UInt32 {
    vault_custody_export_cancel(lease)
  }
  func renderAccount(_ pairing: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult {
    vault_custody_render_account(pairing.baseAddress, pairing.count)
  }
  func pqAccountQr(_ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    vault_custody_pq_account_qr(protected.baseAddress, protected.count)
  }
  func beginPassphraseContext() -> VaultPassphraseContextBeginResult { vault_passphrase_context_begin() }
  func submitPassphraseContext(
    _ context: VaultNativeToken, _ first: UnsafeBufferPointer<UInt8>,
    _ confirmation: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    vault_passphrase_context_submit(
      context, first.baseAddress, first.count, confirmation.baseAddress, confirmation.count)
  }
  func preparePassphraseContext(
    _ context: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    vault_custody_passphrase_context_prepare(context, protected.baseAddress, protected.count)
  }
  func commitPassphraseContext(_ context: VaultNativeToken) -> UInt32 { vault_passphrase_context_commit(context) }
  func cancelPassphraseContext(_ context: VaultNativeToken) -> UInt32 { vault_passphrase_context_cancel(context) }
  func passphraseContextStatus() -> VaultPassphraseContextStateResult { vault_passphrase_context_status() }
}
