import Foundation
import Flutter
import Security

/// A short-lived UTF-8 allocation owned by the app. UIKit and Foundation may
/// retain their own text copies; this type only guarantees erasure of the
/// allocation it owns.
final class IOSPassphraseUTF8 {
  private let pointer: UnsafeMutablePointer<UInt8>
  private let capacity: Int
  let count: Int
  private var closed = false

  init?(_ bytes: UnsafeBufferPointer<UInt8>) {
    guard bytes.count <= Int(VAULT_LIMIT_PASSPHRASE_BYTES) else { return nil }
    capacity = max(1, bytes.count)
    count = bytes.count
    pointer = .allocate(capacity: capacity)
    pointer.initialize(repeating: 0, count: capacity)
    if let base = bytes.baseAddress, !bytes.isEmpty {
      pointer.update(from: base, count: bytes.count)
    }
  }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    guard !closed else { return nil }
    return body(UnsafeBufferPointer(start: pointer, count: count))
  }

  func close() {
    guard !closed else { return }
    closed = true
    _ = memset_s(pointer, capacity, 0, capacity)
  }

  deinit {
    close()
    pointer.deallocate()
  }
}

enum IOSPassphraseContextKind: String { case base, passphrase, unavailable }

struct IOSWalletContext: Equatable {
  let kind: IOSPassphraseContextKind
  let generation: UInt64
  var fields: [String: Any] { ["kind": kind.rawValue, "generation": String(generation)] }
}

/// Thin main-thread relay for `vault_passphrase_account_*`. Rust owns the capability,
/// retry cleanup, attempt deadline, commit retries, cancellation and close.
final class IOSPassphraseAccountInputOwner {
  typealias Reply = ([String: Any]) -> Void
  let id: String
  let ticket: UInt64
  private let lifecycle: IOSLifecycleDriver
  private let multiWallet: IOSMultiWalletStore
  private let worker: DispatchQueue
  private let storageOwner: IOSVaultStorageGate.Owner
  private let storageUse: IOSVaultStorageGate.Use
  private let finished: (Result<Void, IOSVaultFailure>) -> Void
  private var beginReply: Reply?
  private var submitReply: Reply?
  private var awaitReply: Reply?
  private var cancelReplies: [Reply] = []
  private var closeReply: Reply?
  private var working = false
  private var retired = false
  var hasWork: Bool { !retired }

  init(
    id: String, ticket: UInt64, lifecycle: IOSLifecycleDriver,
    multiWallet: IOSMultiWalletStore, worker: DispatchQueue,
    storageOwner: IOSVaultStorageGate.Owner, storageUse: IOSVaultStorageGate.Use,
    finished: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    self.id = id; self.ticket = ticket; self.lifecycle = lifecycle
    self.multiWallet = multiWallet; self.worker = worker
    self.storageOwner = storageOwner; self.storageUse = storageUse; self.finished = finished
  }

  static func failure(_ id: String, _ failure: IOSVaultFailure) -> [String: Any] {
    let code = failure.channelCode
    let allowed = ["vault_busy", "vault_inactive", "vault_cancelled", "vault_expired",
                   "vault_denied", "vault_unavailable", "vault_storage"]
    return ["version": 1, "id": id, "status": "failed",
            "code": allowed.contains(code) ? code : "vault_storage"]
  }

  static func outcomeFailure(_ outcome: UInt32) -> IOSVaultFailure {
    switch outcome {
    case VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE,
         VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLOSED, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT: return .cancelled
    case VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY: return .busy
    case VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE: return .inactive
    case VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED: return .expired
    case VAULT_PASSPHRASE_ACCOUNT_OUTCOME_DENIED: return .denied
    case VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE: return .unavailable
    default: return .storage
    }
  }

  private static func feedbackString(_ feedback: UInt32) -> String {
    switch feedback {
    case VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_MISMATCH: return "mismatch"
    case VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_INVALID: return "invalid"
    case VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_LIMIT: return "limit"
    default: return "none"
    }
  }

  func begin(facts: UInt32, _ reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    beginReply = reply
    let res = vault_passphrase_account_begin(ticket, IOSMonotonicClock.milliseconds(), facts)
    let outcome = res.ownerReply(storage: VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE)
    if outcome != 0 && Self.outcomeFailure(outcome) == .storage { storageOwner.block() }
    lifecycle.apply(res)
    if outcome != 0 {
      let cb = beginReply; beginReply = nil
      finishLocal(.failure(Self.outcomeFailure(outcome)))
      cb?(Self.failure(id, Self.outcomeFailure(outcome)))
      return
    }
    drain()
  }

  func submit(
    fields: [String: IOSCredentialWirePacket.Value],
    packet: IOSCredentialWirePacket, facts: UInt32, reply: @escaping Reply
  ) {
    precondition(Thread.isMainThread)
    guard !retired else { reply(Self.failure(id, .cancelled)); return }
    let tokenBytes = IOSWalletBytes(count: 32)
    defer { tokenBytes.erase() }
    let hasToken = packet.withInput(fields["token"]) { supplied -> Bool? in
      guard supplied.count == 32, let base = supplied.baseAddress else { return false }
      tokenBytes.pointer.update(from: base, count: 32)
      return true
    } ?? false
    guard hasToken else { reply(Self.failure(id, .cancelled)); return }
    var first: IOSPassphraseUTF8?, confirmation: IOSPassphraseUTF8?
    _ = packet.withInput(fields["primary"]) { first = IOSPassphraseUTF8($0); return first != nil }
    _ = packet.withInput(fields["confirmation"]) { confirmation = IOSPassphraseUTF8($0); return confirmation != nil }
    guard let first, let confirmation else {
      first?.close(); confirmation?.close()
      reply(Self.failure(id, .storage)); return
    }
    defer { first.close(); confirmation.close() }
    submitReply = reply
    let now = IOSMonotonicClock.milliseconds()
    var res = VaultLifecycleResult()
    _ = first.withBytes { p in
      _ = confirmation.withBytes { c in
        res = vault_passphrase_account_submit(ticket, tokenBytes.pointer, 32, p.baseAddress, p.count,
                                      c.baseAddress, c.count, now, facts)
      }
    }
    applyChecked(res)
    drain()
  }

  func awaitOpened(_ reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    if retired { reply(Self.failure(id, .cancelled)) }
    else if awaitReply != nil { reply(Self.failure(id, .busy)) }
    else { awaitReply = reply }
  }

  func cancel(_ reply: @escaping Reply = { _ in }) {
    precondition(Thread.isMainThread)
    if retired { reply(["version": 1, "id": id, "status": "absent"]); return }
    cancelReplies.append(reply)
    applyChecked(vault_passphrase_account_cancel(ticket, IOSMonotonicClock.milliseconds()))
    drain()
  }

  func closeContext(_ reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    closeReply = reply
    applyChecked(vault_passphrase_account_close(ticket, IOSMonotonicClock.milliseconds()))
    drain()
  }

  private func failBridge() {
    guard !retired else { return }
    storageOwner.block()
    let replies = [beginReply, submitReply, awaitReply, closeReply].compactMap { $0 } + cancelReplies
    beginReply = nil; submitReply = nil; awaitReply = nil; closeReply = nil; cancelReplies.removeAll()
    finishLocal(.failure(.storage))
    replies.forEach { $0(Self.failure(id, .storage)) }
  }

  private func applyChecked(_ result: VaultLifecycleResult) {
    RustOwnerRelay(.passphraseAccount).apply(result, block: failBridge) { lifecycle.apply($0) }
  }

  func drain() {
    precondition(Thread.isMainThread)
    guard !retired, !working else { return }
    let snap = vault_passphrase_account_snapshot(ticket)
    guard snap.ticket == ticket else { failBridge(); return }
    guard snap.retry_delay_ms == 0 else { return }
    let now = IOSMonotonicClock.milliseconds()
    switch snap.action {
    case VAULT_PASSPHRASE_ACCOUNT_ACTION_INPUT:
      guard beginReply != nil || submitReply != nil else { return }
      let bytes = IOSWalletBytes(count: 32)
      defer { bytes.erase() }
      let status = vault_passphrase_account_token(ticket, bytes.pointer)
      applyChecked(vault_passphrase_account_ack(ticket, snap.revision, now))
      guard status == 0 else { failBridge(); return }
      let cb = beginReply ?? submitReply
      beginReply = nil; submitReply = nil
      cb?(["version": 1, "id": id, "status": "input",
           "feedback": Self.feedbackString(snap.feedback),
           "token": FlutterStandardTypedData(bytes: Data(bytesNoCopy: bytes.pointer, count: 32, deallocator: .none))])
    case VAULT_PASSPHRASE_ACCOUNT_ACTION_PREPARE:
      let sr = submitReply; submitReply = nil
      sr?(["version": 1, "id": id, "status": "accepted"])
      working = true
      let revision = snap.revision
      worker.async {
        let outcome = Result {
          var prepared = VaultLifecycleResult()
          try self.multiWallet.readRootRecordForRust { root in
            guard !self.retired, self.storageUse.isCurrent else { throw IOSVaultFailure.cancelled }
            guard let base = root.baseAddress, root.count == IOSWalletRootQueries.recordBytes else {
              throw IOSVaultFailure.storage
            }
            prepared = vault_passphrase_account_prepare_from_root(
              self.ticket, revision, base, root.count, IOSMonotonicClock.milliseconds())
          }
          return prepared
        }
        DispatchQueue.main.async {
          self.working = false
          switch outcome {
          case .success(let res): self.applyChecked(res)
          case .failure(let error):
            let f = (error as? IOSVaultFailure) ?? .storage
            let code: UInt32 = f == .cancelled ? VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
              : f == .denied ? VAULT_PASSPHRASE_ACCOUNT_OUTCOME_DENIED
              : f == .unavailable ? VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE : VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE
            self.applyChecked(vault_passphrase_account_fail(self.ticket, revision, code, IOSMonotonicClock.milliseconds()))
          }
          self.drain()
        }
      }
    case VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT:
      working = true
      let revision = snap.revision
      worker.async {
        let res = vault_passphrase_account_commit(self.ticket, revision, IOSMonotonicClock.milliseconds())
        DispatchQueue.main.async {
          self.working = false
          self.applyChecked(res)
          self.drain()
        }
      }
    case VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL:
      applyChecked(vault_passphrase_account_effects_done(ticket, snap.revision, 0, now))
      applyChecked(vault_passphrase_account_ack(ticket, snap.revision, now))
      drain()
    case VAULT_PASSPHRASE_ACCOUNT_ACTION_CLOSE_CONTEXT:
      applyChecked(vault_passphrase_account_ack(ticket, snap.revision, now))
      if snap.close_ticket != 0, let cb = closeReply {
        closeReply = nil
        var closeRes = VaultLifecycleResult()
        closeRes.ticket = snap.close_ticket
        lifecycle.answer(closeRes) { reply in
          switch reply {
          case VAULT_LIFECYCLE_REPLY_CLOSED: cb(["version": 1, "id": self.id, "status": "closed"])
          case VAULT_LIFECYCLE_REPLY_NOT_OPEN: cb(["version": 1, "id": self.id, "status": "absent"])
          case VAULT_LIFECYCLE_REPLY_INTERRUPTED: cb(Self.failure(self.id, .cancelled))
          default: cb(Self.failure(self.id, .storage))
          }
        }
      }
    case VAULT_PASSPHRASE_ACCOUNT_ACTION_RETIRE:
      let uncertain = RustOwnerRelay.Outcomes.passphraseAccount.failed(snap.outcome)
      if uncertain { storageOwner.block() }
      applyChecked(vault_passphrase_account_effects_done(ticket, snap.revision, uncertain ? UInt32(VAULT_FACT_CLEANUP_FAULT) : 0, now))
      applyChecked(vault_passphrase_account_ack(ticket, snap.revision, now))
      let result: Result<Void, IOSVaultFailure> = snap.outcome == VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED ? .success(())
        : .failure(Self.outcomeFailure(snap.outcome))
      let opened = snap.outcome == VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED
      let closed = snap.outcome == VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLOSED
      let absent = snap.outcome == VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT
      let terminal: [String: Any] = opened ? ["version": 1, "id": id, "status": "opened"]
        : snap.outcome == VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED ? ["version": 1, "id": id, "status": "cancelled"]
        : Self.failure(id, Self.outcomeFailure(snap.outcome))
      let br = beginReply; let sr = submitReply; let ar = awaitReply
      let crs = cancelReplies; let clr = closeReply
      beginReply = nil; submitReply = nil; awaitReply = nil; cancelReplies.removeAll(); closeReply = nil
      finishLocal(result)
      if opened { sr?(["version": 1, "id": id, "status": "accepted"]) } else { sr?(terminal) }
      br?(terminal); ar?(terminal)
      let cancelMap: [String: Any] = uncertain ? Self.failure(id, .storage) : ["version": 1, "id": id, "status": "closed"]
      crs.forEach { $0(cancelMap) }
      if let clr {
        clr(closed ? ["version": 1, "id": id, "status": "closed"]
          : absent ? ["version": 1, "id": id, "status": "absent"] : terminal)
      }
    default: break
    }
  }

  private func finishLocal(_ result: Result<Void, IOSVaultFailure>) {
    guard !retired else { return }
    retired = true
    storageUse.close()
    finished(result)
  }
}
