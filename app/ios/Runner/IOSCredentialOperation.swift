import Foundation
import Flutter
import Security

/// One native operation's submission capabilities. Presentation never grants authority.
final class IOSCredentialOperationOwner {
  typealias Reply = (Any?) -> Void
  private final class Operation {
    let id: String
    let current: () -> Bool
    let cancel: (Bool, String?) -> Bool
    var reply: Reply?
    var revocationWaiters: [Reply] = []
    var prompt: IOSCredentialPrompt?
    var token: IOSWalletBytes?
    var delayDeadline: TimeInterval?
    var challengePending = false
    var revoked = false
    var admitted = false
    var terminal: [String: Any]?
    var biometricEnrollmentRetired = false
    init(id: String, current: @escaping () -> Bool, cancel: @escaping (Bool, String?) -> Bool, reply: @escaping Reply) {
      self.id = id; self.current = current; self.cancel = cancel; self.reply = reply
    }
    func eraseToken() { token?.erase(); token = nil }
    deinit { eraseToken() }
  }
  private let safe: () -> Bool
  private let selectedSession: () -> String?
  private let sendRevoked: (String, String) -> Void
  private let now: () -> TimeInterval
  private var active: Operation?
  // Only settled public receipts survive replacement; no input or capability does.
  private var terminals: [(String, [String: Any])] = []

  init(safe: @escaping () -> Bool, selectedSession: @escaping () -> String?,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       sendRevoked: @escaping (String, String) -> Void) {
    self.safe = safe; self.selectedSession = selectedSession
    self.now = now; self.sendRevoked = sendRevoked
  }

  static func validID(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  static func failure(_ id: String, _ code: String) -> [String: Any] {
    ["version": 1, "operation": id, "next": "failed", "code": code]
  }
  var hasPrivateWork: Bool {
    guard let active else { return false }
    return active.terminal == nil && (active.prompt != nil || active.token != nil)
  }
  #if DEBUG
  var testAcceptsSubmission: Bool {
    guard let active, active.token != nil, active.prompt?.isCurrent == true, !active.revoked, safe() else { return false }
    return active.delayDeadline.map { now() >= $0 } ?? true
  }
  #endif
  var operationID: String? { active?.id }
  var isRevoked: Bool { active?.revoked == true }

  func begin(id: String, current: @escaping () -> Bool, cancel: @escaping (Bool, String?) -> Bool,
             reply: @escaping Reply) -> Bool {
    precondition(Thread.isMainThread)
    guard Self.validID(id) else { reply(Self.failure(String(repeating: "0", count: 64), "invalidRequest")); return false }
    guard active == nil else { reply(Self.failure(id, "busy")); return false }
    guard !terminals.contains(where: { $0.0 == id }) else { reply(Self.failure(id, "staleOperation")); return false }
    active = Operation(id: id, current: current, cancel: cancel, reply: reply)
    return true
  }

  func bind(_ prompt: IOSCredentialPrompt, current: @escaping () -> Bool,
            settled: @escaping () -> Void) throws {
    precondition(Thread.isMainThread)
    guard let operation = active, !operation.revoked, operation.prompt == nil,
          operation.current(), current(), safe() else { throw IOSVaultFailure.inactive }
    operation.prompt = prompt
    operation.admitted = true
    prompt.admit(current: { [weak operation] in
      guard let operation else { return false }
      return !operation.revoked && operation.current() && current()
    }, challenge: { [weak self, weak operation] in
      guard let self, let operation, self.active === operation else { return }
      self.newChallenge(operation)
    }, interrupted: { [weak operation] in
      operation?.revoked = true
      operation?.eraseToken()
    }, settled: { [weak operation, weak prompt] in
      if let operation, operation.prompt === prompt {
        operation.biometricEnrollmentRetired = operation.biometricEnrollmentRetired ||
          prompt?.biometricEnrollmentRetired == true
        operation.eraseToken(); operation.prompt = nil
      }
      settled()
    })
    newChallenge(operation)
  }

  func noteBiometricEnrollmentRetired() { active?.biometricEnrollmentRetired = true }
  func didAdmitSecurityOwner() { active?.admitted = true }

  private func newChallenge(_ operation: Operation) {
    operation.eraseToken()
    guard let prompt = operation.prompt, !operation.revoked, prompt.isCurrent,
          operation.current() else { _ = operation.cancel(false, nil); return }
    if case .delayed(let milliseconds) = prompt.feedback {
      guard milliseconds <= 3_600_000 else { _ = operation.cancel(false, nil); return }
      operation.delayDeadline = now() + Double(milliseconds) / 1000
    } else { operation.delayDeadline = nil }
    operation.challengePending = true
    if safe() { publishChallenge(operation) }
  }

  func resume() {
    guard let operation = active, operation.challengePending, !operation.revoked,
          operation.current(), operation.prompt?.isCurrent == true, safe() else { return }
    publishChallenge(operation)
  }

  private func publishChallenge(_ operation: Operation) {
    guard let prompt = operation.prompt, let reply = operation.reply else { return }
    let token = IOSWalletBytes(count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, 32, token.pointer) == errSecSuccess else {
      token.erase(); _ = operation.cancel(false, nil); return
    }
    operation.eraseToken(); operation.token = token
    let delay = operation.delayDeadline.map { max(0, min(3_600_000, Int(ceil(($0 - now()) * 1000)))) } ?? 0
    let feedback: String
    switch prompt.feedback {
    case .none: feedback = "none"
    case .mismatch, .delayed: feedback = "mismatch"
    case .confirmationMismatch: feedback = "confirmationMismatch"
    case .duplicate: feedback = "duplicate"
    case .biometricCancelled: feedback = "biometricCancelled"
    }
    operation.reply = nil
    operation.challengePending = false
    reply(["version": 1, "operation": operation.id, "next": "needCredential",
      "purpose": String(describing: prompt.purpose), "method": prompt.method == .pin ? "pin" : "password",
      "remainingDelayMs": delay, "feedback": feedback,
      "token": FlutterStandardTypedData(bytes: Data(bytes: token.pointer, count: 32))])
  }

  /// Packet bytes are synchronous borrows; adopt only the exact input before returning.
  func handle(_ method: String, fields: [String: IOSCredentialWirePacket.Value],
              packet: IOSCredentialWirePacket, reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    let id = packet.string(fields["operation"], maximum: 64) ?? String(repeating: "0", count: 64)
    guard case .integer(1)? = fields["version"], Self.validID(id) else {
      reply(Self.failure(id, "invalidRequest")); return
    }
    if method == "revoke" {
      guard Set(fields.keys) == ["version", "operation"] else { reply(Self.failure(id, "invalidRequest")); return }
      if let terminal = terminals.first(where: { $0.0 == id })?.1 { reply(terminal); return }
      guard let operation = active, operation.id == id else {
        reply(done(id, outcome: "absent", value: nil, retired: false)); return
      }
      operation.revocationWaiters.append(reply)
      revoke(reason: nil, allowRewind: true)
      return
    }
    guard ["verify", "commit"].contains(method),
          Set(fields.keys) == ["version", "operation", "token", "method", "primary", "confirmation"] else {
      reply(Self.failure(id, "invalidRequest")); return
    }
    guard let operation = active, operation.id == id, !operation.revoked,
          let prompt = operation.prompt, let token = operation.token else {
      reply(Self.failure(id, "staleOperation")); return
    }
    guard operation.reply == nil else { reply(Self.failure(id, "busy")); return }
    let matches = packet.withInput(fields["token"]) { bytes -> Bool? in
      guard bytes.count == 32 else { return false }
      var difference: UInt8 = 0
      for index in 0..<32 { difference |= token.pointer[index] ^ bytes[index] }
      return difference == 0
    } == true
    guard matches else { reply(Self.failure(id, "staleOperation")); return }
    operation.eraseToken()
    operation.reply = reply
    guard operation.current(), prompt.isCurrent, safe() else { revoke(reason: "expired"); return }
    let commits = prompt.purpose == .set || prompt.purpose == .confirm
    guard commits == (method == "commit"),
          let name = packet.string(fields["method"], maximum: 8),
          ["pin", "password"].contains(name),
          case let credentialMethod = name == "pin" ? IOSWalletCredentialMethod.pin : .password,
          prompt.accepts(credentialMethod),
          let owned = packet.withInput(fields["primary"], { IOSWalletPIN.adoptingASCII($0, method: credentialMethod) }) else {
      revoke(reason: nil); return
    }
    if let deadline = operation.delayDeadline, now() < deadline {
      owned.erase(); publishChallenge(operation); return
    }
    if prompt.purpose == .set && credentialMethod == .password {
      let matches = packet.withInput(fields["confirmation"]) { bytes -> Bool? in
        guard (8...64).contains(bytes.count), bytes.allSatisfy({ (0x21...0x7e).contains($0) }) else { return nil }
        return owned.withBytes { first in
          guard first.count == bytes.count else { return false }
          var difference: UInt8 = 0
          for index in 0..<bytes.count { difference |= first[index] ^ bytes[index] }
          return difference == 0
        }
      }
      guard let matches else { owned.erase(); revoke(reason: nil); return }
      if !matches { owned.erase(); prompt.confirmationMismatch(); return }
    } else {
      guard case .null? = fields["confirmation"] else { owned.erase(); revoke(reason: nil); return }
    }
    prompt.submit(owned)
  }

  func revoke(reason: String?, allowRewind: Bool = false) {
    guard let operation = active, !operation.revoked else { return }
    operation.revoked = true; operation.eraseToken()
    if let reason { sendRevoked(operation.id, reason) }
    let handled = operation.cancel(allowRewind && operation.current() && safe(), reason)
    if !handled { operation.prompt?.interrupt(reason == "capture" ? .screenCaptureActive : .cancelled) }
  }

  func complete(id: String, value: Any?, cancelledChild: Bool = false) {
    precondition(Thread.isMainThread)
    guard let operation = active, operation.id == id else { return }
    operation.eraseToken()
    operation.biometricEnrollmentRetired = operation.biometricEnrollmentRetired ||
      operation.prompt?.biometricEnrollmentRetired == true
    let prompt = operation.prompt; operation.prompt = nil
    prompt?.settle()
    let rawTerminal: [String: Any]
    let purposeError = (value as? [String: Any]).flatMap { payload -> String? in
      guard payload["phase"] as? String == "error", let result = payload["result"] as? [String: Any] else { return nil }
      return result["code"] as? String
    }
    if let error = value as? FlutterError {
      if error.code == "vault_cancelled" { rawTerminal = done(id, outcome: "cancelled", value: nil, retired: false) }
      else { rawTerminal = Self.failure(id, Self.failureCode(error.code)) }
    } else if let purposeError {
      rawTerminal = purposeError == "cancelled" ? done(id, outcome: "cancelled", value: nil, retired: false) :
        Self.failure(id, Self.failureCode("vault_" + purposeError))
    } else {
      let payload = value as? [String: Any]
      let cancelled = cancelledChild || payload?["status"] as? String == "cancelled"
      rawTerminal = done(id, outcome: cancelled ? "cancelled" : "completed", value: payload,
        retired: !cancelled && operation.biometricEnrollmentRetired)
    }
    let terminal = FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(rawTerminal).count <=
      IOSCredentialWirePacket.maximumBytes ? rawTerminal : Self.failure(id, "unavailable")
    operation.terminal = terminal
    let reply = operation.reply; operation.reply = nil
    let waiters = operation.revocationWaiters; operation.revocationWaiters.removeAll()
    active = nil
    terminals.append((id, terminal))
    if terminals.count > 8 { terminals.removeFirst() }
    // Only the original general-purpose start reply may retain its pre-admission
    // typed failure. Secret-channel calls always receive the closed step union.
    if !operation.admitted, value is FlutterError || purposeError != nil { reply?(value) }
    else { reply?(terminal) }
    waiters.forEach { $0(terminal) }
  }

  private func done(_ id: String, outcome: String, value: [String: Any]?, retired: Bool) -> [String: Any] {
    ["version": 1, "operation": id, "next": "done", "result": [
      "outcome": outcome, "selectionSession": (outcome == "completed" ? selectedSession() : nil) as Any? ?? NSNull(),
      "biometricEnrollmentRetired": retired, "value": value as Any? ?? NSNull()]]
  }

  private static func failureCode(_ code: String) -> String {
    switch code {
    case "invalid_argument", "vault_invalid_input": return "invalidRequest"
    case "vault_busy": return "busy"
    case "vault_inactive": return "inactive"
    case "vault_denied": return "denied"
    case "vault_expired": return "expired"
    case "vault_storage": return "cleanupUncertain"
    default: return "unavailable"
    }
  }
}

/// One bounded observation of a native word surface's actual terminal cleanup.
/// It carries public status/failure facts only; credentials finish before display.
final class IOSPhraseTerminalObservation {
  let id: String
  private let engine: ObjectIdentifier
  private var current = true
  private var consumed = false
  private var settled = false
  private var terminal: Any?
  private var waiter: ((Any?) -> Void)?

  init(id: String, engine: ObjectIdentifier) { self.id = id; self.engine = engine }

  func observe(id: String, engine: ObjectIdentifier, reply: @escaping (Any?) -> Void) {
    precondition(Thread.isMainThread)
    guard current, self.id == id, self.engine == engine else {
      reply(FlutterError(code: "vault_cancelled", message: "Phrase viewing is no longer current.", details: nil)); return
    }
    guard !consumed else {
      reply(FlutterError(code: waiter == nil ? "vault_cancelled" : "vault_busy",
        message: "Phrase terminal observation is already owned.", details: nil)); return
    }
    consumed = true
    if settled {
      let value = terminal; terminal = nil
      reply(value)
    } else { waiter = reply }
  }

  func finish(_ value: Any) {
    precondition(Thread.isMainThread)
    guard !settled else { return }
    settled = true
    if let reply = waiter {
      waiter = nil
      reply(value)
    } else if current { terminal = value }
  }

  func retire() {
    precondition(Thread.isMainThread)
    current = false; terminal = nil
    // An already admitted observer still waits for the real native cleanup.
  }
}
