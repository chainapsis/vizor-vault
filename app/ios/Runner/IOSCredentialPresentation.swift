import Foundation

enum IOSCredentialFlow: String {
  case unlock, setupCreate, setupRestore, change, signing, phrase, account
  case removal, biometricRemoval, signingPolicy
}

enum IOSCredentialAction: String {
  case back, cancel, switchToPin, switchToPassword
}

struct IOSCredentialVaultContext {
  let name: String
  let number: Int
  var isValid: Bool {
    !name.isEmpty && name.utf8.count <= 128 && (1...5).contains(number) &&
      name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
  }
  var fields: [String: Any] { ["name": name, "number": number] }
}

struct IOSCredentialFrame {
  let flow: IOSCredentialFlow
  let purpose: IOSWalletPINPurpose
  let method: IOSWalletCredentialMethod
  let feedback: IOSWalletPINFeedback
  let actions: [IOSCredentialAction]
  var signing: [String: Any]?
  var vault: IOSCredentialVaultContext? = nil

  var purposeName: String {
    switch purpose {
    case .unlock: return "unlock"
    case .current: return "current"
    case .set: return "set"
    case .confirm: return "confirm"
    case .delete: return "delete"
    case .authorize: return "authorize"
    }
  }

  var feedbackName: String {
    switch feedback {
    case .none: return "none"
    case .mismatch: return "mismatch"
    case .confirmationMismatch: return "confirmationMismatch"
    case .duplicate: return "duplicate"
    case .delayed: return "delayed"
    }
  }

  var delayMilliseconds: UInt64 {
    if case .delayed(let milliseconds) = feedback { return milliseconds }
    return 0
  }

  var fields: [String: Any] {
    ["flow": flow.rawValue, "purpose": purposeName,
     "method": method == .pin ? "pin" : "password",
     "feedback": feedbackName, "remainingMs": delayMilliseconds,
     "actions": actions.map(\.rawValue), "vault": vault?.fields as Any? ?? NSNull(),
     "signing": signing as Any? ?? NSNull()]
  }

  var isValid: Bool {
    guard actions.count <= 3, Set(actions.map(\.rawValue)).count == actions.count,
          !(actions.contains(.switchToPin) && actions.contains(.switchToPassword)),
          delayMilliseconds <= 3_600_000 else { return false }
    switch flow {
    case .unlock: guard purpose == .unlock else { return false }
    case .setupCreate, .setupRestore: guard purpose == .set || purpose == .confirm else { return false }
    case .change: guard purpose == .current || purpose == .set || purpose == .confirm else { return false }
    case .removal: guard purpose == .delete else { return false }
    case .signing, .phrase, .account, .biometricRemoval, .signingPolicy:
      guard purpose == .authorize else { return false }
    }
    if purpose == .confirm {
      guard method == .pin, feedbackName == "none" else { return false }
    }
    if feedbackName == "duplicate" || feedbackName == "confirmationMismatch" {
      guard purpose == .set else { return false }
    }
    if [.unlock, .setupCreate, .setupRestore, .signing].contains(flow) {
      guard vault == nil else { return false }
    } else if let vault, !vault.isValid { return false }
    if feedbackName == "delayed" && delayMilliseconds == 0 { return false }
    if actions.contains(.switchToPin) || actions.contains(.switchToPassword) {
      guard flow == .unlock, purpose == .unlock else { return false }
      guard !actions.contains(method == .pin ? .switchToPin : .switchToPassword) else { return false }
    }
    guard flow == .signing else { return signing == nil }
    guard let signing, let kind = signing["kind"] as? String else { return false }
    if kind == "vote" || kind == "request" { return Set(signing.keys) == ["kind"] }
    guard kind == "amount", Set(signing.keys) == ["kind", "display"],
          let display = signing["display"] as? String,
          display.utf8.count <= 32 else { return false }
    return display.range(of: #"^[0-9]+(?:\.[0-9]{1,8})? (?:ZEC|TAZ)$"#,
                         options: .regularExpression) != nil
  }
}

/// Visual admission only. Native operation closures retain their own worker,
/// storage lease, candidate, original deadline and terminal result.
final class IOSCredentialPresentationCoordinator {
  enum Phase { case queued, arming, activating, visible, delayed, submitted, concealing, hidden, releasing, awaitingReady, awaitingNativeDrain, retired, fault }

  final class Entry {
    fileprivate var identity: IOSCredentialRouteIdentity
    fileprivate var frame: IOSCredentialFrame
    fileprivate var phase: Phase = .queued
    fileprivate let current: () -> Bool
    fileprivate let submit: (IOSWalletPIN) -> Void
    fileprivate let action: (IOSCredentialAction) -> Void
    fileprivate let revoke: (IOSVaultFailure) -> Void
    fileprivate var revoked = false
    fileprivate var nativeSettled = false
    fileprivate var ackTimer: Timer?
    fileprivate var delayTimer: Timer?
    fileprivate var hiddenWaiters: [() -> Void] = []
    fileprivate var finishWaiters: [(Bool) -> Void] = []
    fileprivate var delayDeadline: TimeInterval?
    fileprivate var resumeVisual: (() -> Void)?
    fileprivate var finishHandoff: ((@escaping (Bool) -> Void) -> Void)?

    fileprivate init(identity: IOSCredentialRouteIdentity, frame: IOSCredentialFrame,
                     current: @escaping () -> Bool,
                     submit: @escaping (IOSWalletPIN) -> Void,
                     action: @escaping (IOSCredentialAction) -> Void,
                     revoke: @escaping (IOSVaultFailure) -> Void) {
      self.identity = identity; self.frame = frame; self.current = current
      self.submit = submit; self.action = action; self.revoke = revoke
    }
    deinit { ackTimer?.invalidate(); delayTimer?.invalidate() }
  }

  typealias Send = (String, [String: Any], @escaping (Data?) -> Void) -> Void
  private static var nextID: Int64 = 0
  private let generation: Int64
  private let safe: () -> Bool
  private let cover: () -> Void
  private let coverChanged: () -> Void
  private let fault: () -> Void
  private let inputRetired: (IOSCredentialFlow) -> Void
  private let send: Send
  private let now: () -> TimeInterval
  private var attached = false
  private var readyForVisual = false
  private var retiredBinding = false
  private(set) var entry: Entry?

  init(generation: Int64, safe: @escaping () -> Bool, cover: @escaping () -> Void,
       coverChanged: @escaping () -> Void, fault: @escaping () -> Void,
       inputRetired: @escaping (IOSCredentialFlow) -> Void = { _ in },
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       send: @escaping Send) {
    precondition(generation > 0)
    self.generation = generation; self.safe = safe; self.cover = cover
    self.coverChanged = coverChanged; self.fault = fault; self.send = send
    self.inputRetired = inputRetired
    self.now = now
  }

  var hasPresentation: Bool { entry != nil }

  func awaitsRevokedRelease(_ candidate: Entry) -> Bool {
    self.entry === candidate && candidate.revoked && candidate.nativeSettled &&
      !retiredBinding && candidate.phase != .fault && candidate.phase != .retired
  }

  /// Native permanently conceals the exact retired engine hierarchy first.
  /// This visual successor never settles or abandons an accepted worker.
  @discardableResult
  func retireBindingUnderNativeCover(_ proof: () -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard proof() else { return false }
    retiredBinding = true
    if let entry {
      // The exact old hierarchy is permanently hidden by native code. Stop
      // its visual protocol before detaching the old messenger; only the
      // accepted native worker's actual drain can now retire this entry.
      entry.ackTimer?.invalidate(); entry.ackTimer = nil
      entry.delayTimer?.invalidate(); entry.delayTimer = nil
      entry.hiddenWaiters.removeAll(); entry.resumeVisual = nil
      entry.finishHandoff = nil; entry.phase = .awaitingNativeDrain
      let notify = !entry.revoked
      entry.revoked = true
      if notify { entry.revoke(.cancelled) }
      if entry.nativeSettled { retireCoveredEntry(entry) }
    }
    return true
  }

  private func retireCoveredEntry(_ entry: Entry) {
    guard retiredBinding, self.entry === entry, entry.nativeSettled else { return }
    entry.ackTimer?.invalidate(); entry.delayTimer?.invalidate()
    entry.hiddenWaiters.removeAll(); entry.resumeVisual = nil; entry.finishHandoff = nil
    entry.phase = .retired; self.entry = nil
    let waiters = entry.finishWaiters; entry.finishWaiters.removeAll()
    coverChanged(); waiters.forEach { $0(true) }
  }
  var requiresCover: Bool {
    guard let entry else { return false }
    guard readyForVisual, !entry.revoked, entry.current(), safe() else { return true }
    switch entry.phase {
    case .visible, .delayed, .submitted: return false
    default: return true
    }
  }

  func admit(frame: IOSCredentialFrame, current: @escaping () -> Bool,
             submit: @escaping (IOSWalletPIN) -> Void,
             action: @escaping (IOSCredentialAction) -> Void,
             revoke: @escaping (IOSVaultFailure) -> Void) throws -> Entry {
    precondition(Thread.isMainThread)
    guard !retiredBinding, entry == nil else { throw IOSVaultFailure.busy }
    cover()
    guard frame.isValid, current(), safe(), Self.nextID < Int64.max else { throw IOSVaultFailure.inactive }
    Self.nextID += 1
    let entry = Entry(identity: .init(id: Self.nextID, generation: generation, revision: 1),
                      frame: frame, current: current, submit: submit, action: action, revoke: revoke)
    self.entry = entry
    entry.delayDeadline = frame.delayMilliseconds > 0
      ? now() + Double(frame.delayMilliseconds) / 1000 : nil
    publish(entry)
    return entry
  }

  func replace(_ entry: Entry, frame: IOSCredentialFrame, preservingDelay: Bool = false) {
    precondition(Thread.isMainThread)
    guard self.entry === entry, !entry.revoked, !entry.nativeSettled, frame.isValid else { return }
    let delayDeadline = preservingDelay ? entry.delayDeadline : frame.delayMilliseconds > 0
      ? now() + Double(frame.delayMilliseconds) / 1000 : nil
    conceal(entry, reason: "replaced") { [weak self, weak entry] in
      guard let self, let entry, self.entry === entry,
            !entry.revoked, !entry.nativeSettled, entry.phase == .hidden, entry.current(), self.advance(entry) else { return }
      entry.frame = frame
      entry.delayDeadline = delayDeadline
      entry.phase = .queued
      if !self.safe() || !self.readyForVisual {
        self.waitForReadiness(entry) { [weak self, weak entry] in
          guard let self, let entry, !entry.revoked, !entry.nativeSettled else { return }
          entry.phase = .queued; self.publish(entry)
        }
      } else { self.publish(entry) }
    }
  }

  /// Synchronous native protection precedes any Dart notification or OS prompt.
  func concealForBiometrics(_ entry: Entry, completion: @escaping (Bool) -> Void = { _ in }) {
    guard self.entry === entry, !entry.revoked, entry.current() else { completion(false); return }
    conceal(entry, reason: "biometric") { [weak self, weak entry] in
      guard let self, let entry else { completion(false); return }
      completion(self.entry === entry && !entry.revoked && entry.current() && entry.phase == .hidden)
    }
  }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    resumePendingVisual()
    guard readyForVisual, let entry, !entry.revoked, !entry.nativeSettled, entry.current(), safe() else { return }
    if entry.phase == .visible || entry.phase == .delayed {
      // An interrupted editor is empty on return; it needs a new exact frame,
      // not replay of the old activation or partial Dart input.
      replace(entry, frame: entry.frame, preservingDelay: true)
    } else if entry.phase == .queued { publish(entry) }
  }

  func willResignActive() {
    precondition(Thread.isMainThread)
    cover()
    readyForVisual = false
    guard let entry, !entry.revoked, !entry.nativeSettled else { return }
    switch entry.phase {
    case .queued, .arming, .activating, .visible, .delayed:
      // Dart retires every unsubmitted form when it loses foreground. Fence
      // pending frame/activation ACKs and their timers before any late reply;
      // readiness must conceal and present a fresh empty revision afterward.
      deferPresentation(entry)
    default: break // Accepted work and terminal hidden/release proofs still drain.
    }
  }

  func revoke(_ failure: IOSVaultFailure, reason: String) {
    precondition(Thread.isMainThread)
    guard !retiredBinding else { return }
    guard let entry else { return }
    cover()
    let notify = !entry.revoked
    entry.revoked = true
    conceal(entry, reason: reason, completion: {})
    if notify { entry.revoke(failure) }
  }

  /// The operation calls this only after accepted native work has drained.
  /// The handoff must install/ACK its actual opaque successor before replying.
  func finish(_ entry: Entry,
              handoff: @escaping (@escaping (Bool) -> Void) -> Void,
              completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    guard self.entry === entry else { completion(false); return }
    if retiredBinding {
      entry.finishWaiters.append(completion)
      entry.nativeSettled = true
      retireCoveredEntry(entry)
      return
    }
    guard entry.phase != .fault else { completion(false); return }
    entry.finishWaiters.append(completion)
    guard !entry.nativeSettled else { return }
    entry.nativeSettled = true
    entry.finishHandoff = handoff
    conceal(entry, reason: "completed") { [weak self, weak entry] in
      guard let self, let entry, self.entry === entry, entry.phase == .hidden else { return }
      self.finishHidden(entry)
    }
  }

  private func finishHidden(_ entry: Entry) {
    guard self.entry === entry, entry.phase == .hidden, entry.nativeSettled,
          let handoff = entry.finishHandoff else { return }
    handoff { [weak self, weak entry] ready in
        guard let self, let entry, self.entry === entry,
              entry.phase == .hidden, entry.nativeSettled else { return }
        guard ready else { self.fail(entry); return }
        entry.phase = .releasing
        self.invoke("releaseCredential", entry: entry, fields: entry.identity.fields) { data, identity in
          guard let rendered = identity.renderedResponse(data, surface: "released") else { self.fail(entry); return }
          if !rendered {
            self.waitForReadiness(entry) { [weak self, weak entry] in
              guard let self, let entry else { return }
              entry.hiddenWaiters.append { [weak self, weak entry] in
                guard let self, let entry else { return }
                self.finishHidden(entry)
              }
              self.sendConceal(entry, reason: "completed")
            }
            return
          }
          entry.phase = .retired; self.entry = nil
          entry.finishHandoff = nil
          let waiters = entry.finishWaiters; entry.finishWaiters.removeAll()
          self.coverChanged(); waiters.forEach { $0(true) }
        }
      }
  }

  func handle(_ method: String, fields: [String: IOSCredentialWirePacket.Value],
              packet: IOSCredentialWirePacket) -> IOSCredentialControlStatus {
    precondition(Thread.isMainThread)
    if method == "attach" || method == "detach" {
      guard Set(fields.keys) == ["version"], case .integer(1)? = fields["version"] else { return .invalidRequest }
      if method == "detach" {
        attached = false; readyForVisual = false
        revoke(.cancelled, reason: "replaced"); return .accepted
      }
      let wasReady = readyForVisual
      attached = true
      readyForVisual = true
      if !wasReady, let entry, !entry.revoked,
         entry.phase == .visible || entry.phase == .delayed {
        // Readiness itself cannot readmit the old revision while its fresh
        // visual transition waits for the attach reply to leave this handler.
        cover(); entry.delayTimer?.invalidate(); entry.delayTimer = nil
        entry.phase = .awaitingReady
        entry.resumeVisual = { [weak self, weak entry] in
          guard let self, let entry, self.entry === entry, !entry.revoked else { return }
          entry.phase = .queued
          self.replace(entry, frame: entry.frame, preservingDelay: true)
        }
      }
      // Attachment acknowledgement must not wait for a Flutter frame.
      DispatchQueue.main.async { [weak self] in
        if wasReady { self?.resumePendingVisual() }
        else { self?.didBecomeActive() }
      }
      return .accepted
    }
    let common: Set<String> = ["version", "id", "generation", "revision"]
    if method == "retireCredential" {
      guard Set(fields.keys) == common,
            let identity = IOSCredentialRouteIdentity(fields: fields) else { return .invalidRequest }
      guard !retiredBinding else { return .unavailable }
      guard let entry, !entry.revoked, !entry.nativeSettled,
            entry.phase != .fault, entry.phase != .retired,
            identity == entry.identity else { return .staleRoute }
      // Revocation needs no foreground, input or renewed authorization proof.
      // The exact owner's native worker still owns its real cleanup/drain.
      let flow = entry.frame.flow
      revoke(.inactive, reason: "unavailable")
      inputRetired(flow)
      return .accepted
    }
    guard method == "submitCredential" || method == "credentialAction" else { return .invalidRequest }
    let expected = method == "submitCredential" ? common.union(["primary", "confirmation"]) : common.union(["action"])
    guard Set(fields.keys) == expected,
          let identity = IOSCredentialRouteIdentity(fields: fields) else { return .invalidRequest }
    guard attached, let entry, !entry.revoked, identity == entry.identity else { return .staleRoute }
    guard readyForVisual, entry.current(), safe() else { cover(); return .inactive }
    if method == "credentialAction" {
      guard entry.phase == .visible || entry.phase == .delayed,
            let name = packet.string(fields["action"], maximum: 16),
            let action = IOSCredentialAction(rawValue: name), entry.frame.actions.contains(action) else { return .denied }
      guard entry.phase != .delayed || action == .back || action == .cancel else { return .denied }
      conceal(entry, reason: action == .back ? "back" : "cancelled") {
        guard self.entry === entry, !entry.revoked, entry.phase == .hidden, entry.current() else { return }
        entry.action(action)
      }
      return .accepted
    }
    guard entry.phase == .visible else { return .busy }
    let combined = entry.frame.method == .password && entry.frame.purpose == .set
    if !combined { guard case .null? = fields["confirmation"] else { return .invalidRequest } }
    guard let owned = packet.withInput(fields["primary"], {
      IOSWalletPIN.adoptingASCII($0, method: entry.frame.method)
    }) else { return .invalidRequest }
    if combined {
      let matches = packet.withInput(fields["confirmation"]) { bytes -> Bool? in
        guard (8...64).contains(bytes.count), bytes.allSatisfy({ (0x21...0x7e).contains($0) }) else { return nil }
        return owned.withBytes { first in
          guard first.count == bytes.count else { return false }
          var difference: UInt8 = 0
          for index in 0..<bytes.count { difference |= first[index] ^ bytes[index] }
          return difference == 0
        }
      }
      guard let matches else { owned.erase(); return .invalidRequest }
      if !matches {
        owned.erase()
        replace(entry, frame: .init(flow: entry.frame.flow, purpose: entry.frame.purpose,
          method: entry.frame.method, feedback: .confirmationMismatch,
          actions: entry.frame.actions, signing: entry.frame.signing, vault: entry.frame.vault))
        return .accepted
      }
    }
    entry.phase = .submitted
    entry.submit(owned)
    return .accepted
  }

  private func publish(_ entry: Entry) {
    guard self.entry === entry, attached, readyForVisual, !entry.revoked, !entry.nativeSettled, entry.phase == .queued else { return }
    cover()
    guard entry.current(), safe() else { fail(entry); return }
    if let deadline = entry.delayDeadline, now() >= deadline {
      guard advance(entry) else { return }
      entry.frame = .init(flow: entry.frame.flow, purpose: entry.frame.purpose,
        method: entry.frame.method, feedback: .none, actions: entry.frame.actions,
        signing: entry.frame.signing, vault: entry.frame.vault)
      entry.delayDeadline = nil
    }
    entry.phase = .arming
    var fields = entry.identity.fields
    entry.frame.fields.forEach { fields[$0] = $1 }
    if let deadline = entry.delayDeadline {
      fields["remainingMs"] = max(1, min(3_600_000, Int(ceil((deadline - now()) * 1000))))
    }
    invoke("presentCredential", entry: entry, fields: fields) { data, identity in
      let surface = entry.frame.method == .pin ? "pin" : "password"
      guard let rendered = identity.renderedResponse(data, surface: surface) else { self.fail(entry); return }
      if !rendered { self.deferPresentation(entry); return }
      guard !entry.revoked, entry.current(), self.safe() else { self.fail(entry); return }
      if entry.frame.delayMilliseconds > 0 {
        entry.phase = .delayed
        self.coverChanged()
        self.scheduleDelayEnd(entry)
      } else {
        entry.phase = .activating
        self.invoke("activateCredential", entry: entry, fields: entry.identity.fields) { data, identity in
          guard let accepted = identity.activationResponse(data) else { self.fail(entry); return }
          if !accepted { self.deferPresentation(entry); return }
          guard !entry.revoked, entry.current(), self.safe() else { self.fail(entry); return }
          entry.phase = .visible; self.coverChanged()
        }
      }
    }
  }

  private func scheduleDelayEnd(_ entry: Entry) {
    entry.delayTimer?.invalidate(); entry.delayTimer = nil
    guard self.entry === entry, !entry.revoked, entry.phase == .delayed, let deadline = entry.delayDeadline,
          entry.current(), safe() else { return }
    let remaining = deadline - now()
    if remaining <= 0 {
      replace(entry, frame: .init(flow: entry.frame.flow, purpose: entry.frame.purpose,
        method: entry.frame.method, feedback: .none, actions: entry.frame.actions,
        signing: entry.frame.signing, vault: entry.frame.vault))
      return
    }
    entry.delayTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self, weak entry] _ in
      guard let self, let entry else { return }
      // A timer wakes the owner; only its original monotonic deadline permits
      // a ready revision. Redraw, ACK latency and foreground never renew it.
      self.scheduleDelayEnd(entry)
    }
  }

  private func conceal(_ entry: Entry, reason: String, completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    cover()
    guard self.entry === entry else { return }
    entry.delayTimer?.invalidate(); entry.delayTimer = nil
    if entry.phase == .hidden { completion(); return }
    guard entry.phase != .retired, entry.phase != .fault, entry.phase != .releasing else { completion(); return }
    entry.hiddenWaiters.append(completion)
    if entry.phase == .concealing || entry.phase == .awaitingReady { return }
    sendConceal(entry, reason: reason)
  }

  private func sendConceal(_ entry: Entry, reason: String) {
    guard self.entry === entry else { return }
    if !attached || !readyForVisual {
      waitForReadiness(entry) { [weak self, weak entry] in
        guard let self, let entry else { return }
        self.sendConceal(entry, reason: reason)
      }
      return
    }
    entry.ackTimer?.invalidate()
    guard advance(entry) else { return }
    entry.phase = .concealing
    var fields = entry.identity.fields; fields["reason"] = reason
    invoke("concealCredential", entry: entry, fields: fields) { data, identity in
      guard let rendered = identity.renderedResponse(data, surface: "hidden") else { self.fail(entry); return }
      if !rendered {
        self.waitForReadiness(entry) { [weak self, weak entry] in
          guard let self, let entry else { return }
          self.sendConceal(entry, reason: reason)
        }
        return
      }
      entry.phase = .hidden
      let waiters = entry.hiddenWaiters; entry.hiddenWaiters.removeAll()
      waiters.forEach { $0() }
    }
  }

  private func deferPresentation(_ entry: Entry) {
    waitForReadiness(entry) { [weak self, weak entry] in
      guard let self, let entry, self.entry === entry,
            !entry.revoked, !entry.nativeSettled else { return }
      entry.phase = .queued
      // Replacement retains its pending empty frame if another inactivity
      // crosses the hidden ACK; readiness must never drop that continuation.
      self.replace(entry, frame: entry.frame, preservingDelay: true)
    }
  }

  private func waitForReadiness(_ entry: Entry, resume: @escaping () -> Void) {
    guard self.entry === entry else { return }
    cover(); readyForVisual = false
    entry.ackTimer?.invalidate(); entry.ackTimer = nil
    entry.delayTimer?.invalidate(); entry.delayTimer = nil
    entry.phase = .awaitingReady
    entry.resumeVisual = resume
  }

  private func resumePendingVisual() {
    guard attached, readyForVisual, let entry else { return }
    if entry.phase == .awaitingReady, entry.revoked || entry.nativeSettled {
      // A readiness continuation may have been replaced by cancellation while
      // its attach reply was leaving. Terminal hiding must still drain, even
      // during capture; it grants no input or renewed authorization.
      entry.resumeVisual = nil
      if entry.nativeSettled {
        entry.hiddenWaiters.append { [weak self, weak entry] in
          guard let self, let entry else { return }
          self.finishHidden(entry)
        }
      }
      sendConceal(entry, reason: entry.revoked ? "cancelled" : "completed")
      return
    }
    guard safe() else { return }
    if let resume = entry.resumeVisual {
      entry.resumeVisual = nil
      resume()
    } else if entry.phase == .queued, !entry.revoked {
      publish(entry)
    }
  }

  private func advance(_ entry: Entry) -> Bool {
    guard entry.identity.revision < Int64.max else { fail(entry); return false }
    entry.identity = .init(id: entry.identity.id, generation: entry.identity.generation,
                           revision: entry.identity.revision + 1)
    return true
  }

  private func invoke(_ method: String, entry: Entry, fields: [String: Any],
                      completion: @escaping (Data?, IOSCredentialRouteIdentity) -> Void) {
    let identity = entry.identity
    let phase = entry.phase
    entry.ackTimer?.invalidate()
    entry.ackTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self, weak entry] _ in
      guard let self, let entry, self.entry === entry, entry.identity == identity, entry.phase == phase else { return }
      self.fail(entry)
    }
    send(method, fields) { [weak self, weak entry] data in
      DispatchQueue.main.async {
        guard let self, let entry, self.entry === entry, entry.identity == identity, entry.phase == phase else { return }
        entry.ackTimer?.invalidate(); entry.ackTimer = nil
        completion(data, identity)
      }
    }
  }

  private func fail(_ entry: Entry) {
    guard self.entry === entry, entry.phase != .fault else { return }
    cover(); entry.phase = .fault
    entry.ackTimer?.invalidate(); entry.delayTimer?.invalidate()
    let finishWaiters = entry.finishWaiters; entry.finishWaiters.removeAll()
    entry.hiddenWaiters.removeAll()
    entry.resumeVisual = nil; entry.finishHandoff = nil
    fault()
    if !entry.revoked { entry.revoked = true; entry.revoke(.storage) }
    finishWaiters.forEach { $0(false) }
  }
}
