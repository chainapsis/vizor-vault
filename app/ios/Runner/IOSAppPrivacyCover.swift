import Foundation

/// OS effects and wire parsing only. Rust owns the tuple and release policy.
final class IOSAppPrivacyCover {
  enum Inventory: UInt32 {
    case deferred = 0
    case empty = 1
    case occupied = 2
    case unavailable = 3
  }
  enum State: String, CaseIterable {
    case open, locked, empty, lockUnconfirmed, unavailable
    var code: UInt32 {
      switch self {
      case .open: return VAULT_PRIVACY_STATE_OPEN
      case .locked: return VAULT_PRIVACY_STATE_LOCKED
      case .empty: return VAULT_PRIVACY_STATE_EMPTY
      case .lockUnconfirmed: return VAULT_PRIVACY_STATE_LOCK_UNCONFIRMED
      case .unavailable: return VAULT_PRIVACY_STATE_UNAVAILABLE
      }
    }
    init?(code: UInt32) {
      guard let state = Self.allCases.first(where: { $0.code == code }) else { return nil }
      self = state
    }
  }
  typealias Report = (UInt32, UInt64, UInt32, UInt64, UInt64, UInt32) -> VaultPrivacyCoverResult
  private let safe: () -> Bool
  private let facts: () -> UInt32
  private let report: Report
  private let install: () -> Void
  private let release: (@escaping () -> Bool, @escaping (Bool) -> Void) -> Void
  private let send: (String, [String: Any]) -> Void
  // Issued engine/window binding only; no native tuple or policy state copy.
  // nil is never bound; zero retires this OS binding until explicit attach.
  private var context: UInt64?
  /// Resource binding for the OS removal closure's still-current check.
  var nativeContext: UInt64? { context.flatMap { $0 == 0 ? nil : $0 } }

  init(safe: @escaping () -> Bool, facts: @escaping () -> UInt32,
       report: @escaping Report = { vault_privacy_transition($0, $1, $2, $3, $4, $5) },
       install: @escaping () -> Void,
       release: @escaping (@escaping () -> Bool, @escaping (Bool) -> Void) -> Void,
       send: @escaping (String, [String: Any]) -> Void) {
    self.safe = safe; self.facts = facts; self.report = report
    self.install = install; self.release = release; self.send = send
  }

  private func valid(_ result: VaultPrivacyCoverResult, owner: UInt64? = nil) -> Bool {
    guard VaultNativeStatusTable.privacyTransitionStatuses.contains(result.status), result.reply <= VAULT_PRIVACY_REPLY_STALE,
          result.flags & ~UInt32(63) == 0 else { return false }
    if result.status != 0 {
      return result.owner == 0 && result.cover_epoch == 0 && result.selection_epoch == 0 &&
        result.state == 0 && result.reply == VAULT_PRIVACY_REPLY_UNSAFE && result.flags & VAULT_PRIVACY_FLAG_HELD != 0
    }
    return result.owner > 0 && result.owner <= UInt64(Int64.max) &&
      (owner == nil || owner == result.owner) &&
      result.cover_epoch > 0 && result.cover_epoch <= UInt64(Int64.max) &&
      result.selection_epoch > 0 && result.selection_epoch <= UInt64(Int64.max) &&
      State(code: result.state) != nil
  }
  private func wire(_ result: VaultPrivacyCoverResult) -> [String: Any] {
    guard result.status == 0, valid(result), let state = State(code: result.state) else { return ["version": 1] }
    return ["version": 1, "coverEpoch": Int64(result.cover_epoch),
      "selectionEpoch": Int64(result.selection_epoch), "state": state.rawValue]
  }

  /// Minimal BIND precedes safe(), which may itself read a privacy SNAPSHOT.
  /// Closures and OS effects always execute after the Rust call has returned.
  private func ensureContext(alreadyInstalled: Bool = false) -> Bool {
    if let context { return context > 0 }
    let result = report(VAULT_PRIVACY_BIND, 0, 0, 0, 0, 0)
    guard valid(result), result.status == 0, result.reply == VAULT_PRIVACY_REPLY_SNAPSHOT, result.flags & VAULT_PRIVACY_FLAG_EXHAUSTED == 0 else {
      context = 0
      if !alreadyInstalled { install() }
      return false
    }
    context = result.owner
    effects(result, alreadyInstalled: alreadyInstalled)
    return true
  }
  private func snapshot() -> VaultPrivacyCoverResult? {
    guard let owner = context, owner > 0 else { return nil }
    let result = report(VAULT_PRIVACY_SNAPSHOT, owner, 0, 0, 0, 0)
    return valid(result, owner: owner) && result.status == 0 && result.reply == VAULT_PRIVACY_REPLY_SNAPSHOT &&
      result.flags & (VAULT_PRIVACY_FLAG_PUBLISH | VAULT_PRIVACY_FLAG_INSTALL) == 0 ? result : nil
  }
  private func effects(_ result: VaultPrivacyCoverResult, alreadyInstalled: Bool = false) {
    guard result.status == 0, result.owner == context else { return }
    if result.flags & VAULT_PRIVACY_FLAG_INSTALL != 0, !alreadyInstalled { install() }
    if result.flags & VAULT_PRIVACY_FLAG_PUBLISH != 0, let current = snapshot(), current.owner == result.owner {
      let settledLock = current.flags & VAULT_PRIVACY_FLAG_HELD == 0 && current.state == VAULT_PRIVACY_STATE_LOCKED
      send(settledLock ? "privacyLockSettled" : "privacyCover", wire(current))
    }
  }
  private func freshFacts(safety: Bool) -> UInt32 {
    let raw = facts()
    return safety && safe() ? raw | VAULT_PRIVACY_SURFACES_SAFE : raw
  }
  /// A failed finish may have committed in Rust before its result was lost.
  /// Reinstall pixels first, then retire that frame proof in the same context.
  /// This is one bounded recovery attempt, never a recursive success fallback.
  private func reprotect(_ owner: UInt64) {
    guard context == owner else { return }
    install()
    guard context == owner else { return }
    let input = facts() | VAULT_PRIVACY_FORCE
    guard context == owner else { return }
    let result = report(VAULT_PRIVACY_PROTECT, owner, input, 0, 0, 0)
    guard context == owner else { return }
    guard valid(result, owner: owner), result.status == 0 else { context = 0; return }
    effects(result, alreadyInstalled: true)
  }
  private func event(_ event: UInt32, extra: UInt32 = 0,
                     safety: Bool = false, alreadyInstalled: Bool = false) {
    guard ensureContext(alreadyInstalled: alreadyInstalled), let owner = context else { return }
    let input = freshFacts(safety: safety) | extra
    guard context == owner else { return }
    let result = report(event, owner, input, 0, 0, 0)
    guard valid(result, owner: owner), result.status == 0 else {
      context = 0
      if result.status != VaultStatusCode.viewingStale, !alreadyInstalled { install() }
      return
    }
    effects(result, alreadyInstalled: alreadyInstalled)
  }

  private static func guides(_ result: VaultPrivacyCoverResult) -> Bool {
    [VAULT_PRIVACY_STATE_LOCK_UNCONFIRMED, VAULT_PRIVACY_STATE_UNAVAILABLE].contains(result.state)
  }
  var fields: [String: Any] { snapshot().map(wire) ?? ["version": 1] }
  var requiresCover: Bool { snapshot().map { $0.flags & VAULT_PRIVACY_FLAG_HELD != 0 } ?? true }
  var isPublicGuidance: Bool { snapshot().map { Self.guides($0) } ?? false }
  var publicGuidanceReleased: Bool {
    snapshot().map { $0.flags & VAULT_PRIVACY_FLAG_HELD == 0 && Self.guides($0) } ?? false
  }

  func attach() {
    precondition(Thread.isMainThread)
    install()
    let result = report(VAULT_PRIVACY_BIND, 0, facts() | VAULT_PRIVACY_ATTACH | VAULT_PRIVACY_FORCE, 0, 0, 0)
    guard valid(result), result.status == 0, result.reply == VAULT_PRIVACY_REPLY_SNAPSHOT, result.flags & VAULT_PRIVACY_FLAG_EXHAUSTED == 0 else {
      context = 0; return
    }
    context = result.owner
    effects(result, alreadyInstalled: true)
  }
  func detach() {
    precondition(Thread.isMainThread)
    install()
    guard context.map({ $0 > 0 }) == true else { context = 0; return }
    event(VAULT_PRIVACY_DETACH, alreadyInstalled: true)
    // Retire the native window binding as well as Rust's attached policy.
    // A delayed OS remover must fail its still-current check immediately.
    context = 0
  }
  func require(selectionChanged: Bool = false, republish: Bool = false) {
    precondition(Thread.isMainThread)
    install()
    event(VAULT_PRIVACY_PROTECT, extra: (selectionChanged ? VAULT_PRIVACY_SELECTION_RETIRED : 0) | (republish ? VAULT_PRIVACY_FORCE : 0),
       alreadyInstalled: true)
  }
  /// Records an already-installed OS plate without reentering word cleanup.
  func observeInstalledCover() {
    precondition(Thread.isMainThread)
    event(VAULT_PRIVACY_PROTECT, extra: VAULT_PRIVACY_FORCE, alreadyInstalled: true)
  }
  func observeWordSettlement() {
    precondition(Thread.isMainThread)
    event(VAULT_PRIVACY_WORD_SETTLED, safety: true, alreadyInstalled: true)
  }
  func observeInventory(_ inventory: Inventory, selectionChanged: Bool = false) {
    precondition(Thread.isMainThread)
    guard let owner = context, owner > 0 else { return }
    let input = (freshFacts(safety: false) & ~UInt32(3)) | inventory.rawValue |
      (selectionChanged ? VAULT_PRIVACY_SELECTION_RETIRED : 0)
    guard context == owner else { return }
    let result = report(VAULT_PRIVACY_OBSERVE, owner, input, 0, 0, 0)
    guard valid(result, owner: owner), result.status == 0 else {
      context = 0
      if result.status != VaultStatusCode.viewingStale { install() }
      return
    }
    effects(result)
  }
  func observeOperationSettlement(inventory: Inventory = .deferred) {
    precondition(Thread.isMainThread)
    guard ensureContext(), let owner = context else { return }
    let raw = freshFacts(safety: true)
    let input = inventory == .deferred ? raw : ((raw & ~UInt32(3)) | inventory.rawValue)
    guard context == owner else { return }
    let result = report(VAULT_PRIVACY_SETTLE, owner, input, 0, 0, 0)
    guard valid(result, owner: owner), result.status == 0 else {
      context = 0
      if result.status != VaultStatusCode.viewingStale { install() }
      return
    }
    effects(result)
  }
  func retryIfSafe() {
    precondition(Thread.isMainThread)
    event(VAULT_PRIVACY_RETRY, safety: true)
  }

  func ready(fields candidate: [String: IOSCredentialWirePacket.Value],
             packet: IOSCredentialWirePacket, reply: @escaping ([String: Any]) -> Void) {
    precondition(Thread.isMainThread)
    guard Set(candidate.keys) == ["version", "coverEpoch", "selectionEpoch", "state"],
          case .integer(1)? = candidate["version"],
          case .integer(let cover)? = candidate["coverEpoch"], cover > 0,
          case .integer(let selection)? = candidate["selectionEpoch"], selection > 0,
          let name = packet.string(candidate["state"], maximum: 16), let state = State(rawValue: name),
          ensureContext(), let owner = context else {
      reply(["version": 1, "status": "unsafe"]); return
    }
    let input = freshFacts(safety: true)
    guard context == owner else { reply(["version": 1, "status": "unsafe"]); return }
    let begun = report(VAULT_PRIVACY_READY, owner, input, UInt64(cover), UInt64(selection), state.code)
    guard valid(begun, owner: owner), begun.status == 0 else {
      context = 0
      if begun.status != VaultStatusCode.viewingStale { install() }
      reply(["version": 1, "status": "unsafe"]); return
    }
    effects(begun)
    guard begun.reply == VAULT_PRIVACY_REPLY_REMOVE else {
      if begun.reply == VAULT_PRIVACY_REPLY_STALE { answer(begun, reply: reply) }
      else {
        if begun.reply != VAULT_PRIVACY_REPLY_UNSAFE { reprotect(owner) }
        reply(["version": 1, "status": "unsafe"])
      }
      return
    }
    guard context == owner, snapshot()?.owner == owner else {
      reply(["version": 1, "status": "unsafe"]); return
    }
    release({ [weak self] in
      guard let self, self.context == owner, let current = self.snapshot() else { return false }
      // The OS remover borrows this exact Rust permission. A later Protect
      // must stop it before it touches the successor plate, not just at reply.
      return current.owner == owner && current.cover_epoch == UInt64(cover) &&
        current.selection_epoch == UInt64(selection) && current.state == state.code &&
        current.flags & (VAULT_PRIVACY_FLAG_RELEASABLE | VAULT_PRIVACY_FLAG_ATTACHED) == VAULT_PRIVACY_FLAG_RELEASABLE | VAULT_PRIVACY_FLAG_ATTACHED
    }) { [weak self] removed in
      guard let self, self.context == owner,
            let current = self.snapshot(), current.owner == owner else {
        reply(["version": 1, "status": "unsafe"]); return
      }
      let input = self.freshFacts(safety: true) | (removed ? VAULT_PRIVACY_DID_REMOVE : 0)
      guard self.context == owner else { reply(["version": 1, "status": "unsafe"]); return }
      let finished = self.report(VAULT_PRIVACY_REMOVED, owner, input, UInt64(cover), UInt64(selection), state.code)
      guard self.context == owner, finished.status != VaultStatusCode.viewingStale else {
        if self.context == owner { self.context = 0 }
        reply(["version": 1, "status": "unsafe"]); return
      }
      guard self.valid(finished, owner: owner), finished.status == 0,
            finished.reply != VAULT_PRIVACY_REPLY_RELEASED || (removed && finished.flags & (VAULT_PRIVACY_FLAG_HELD | VAULT_PRIVACY_FLAG_ATTACHED) == VAULT_PRIVACY_FLAG_ATTACHED &&
              finished.cover_epoch == UInt64(cover) && finished.selection_epoch == UInt64(selection) &&
              finished.state == state.code) else {
        if removed { self.reprotect(owner) }
        else { self.context = 0 }
        reply(["version": 1, "status": "unsafe"]); return
      }
      // Old contexts never reach these effects after attach rotates the binding.
      if removed, finished.reply != VAULT_PRIVACY_REPLY_RELEASED { self.reprotect(owner) }
      else { self.effects(finished) }
      self.answer(finished, reply: reply)
    }
  }
  private func answer(_ result: VaultPrivacyCoverResult, reply: ([String: Any]) -> Void) {
    switch result.reply {
    case VAULT_PRIVACY_REPLY_RELEASED: reply(["version": 1, "status": "released"])
    case VAULT_PRIVACY_REPLY_STALE:
      guard let current = snapshot() else { reply(["version": 1, "status": "unsafe"]); return }
      var fields = wire(current); fields["status"] = "stale"; reply(fields)
    default: reply(["version": 1, "status": "unsafe"])
    }
  }
}
