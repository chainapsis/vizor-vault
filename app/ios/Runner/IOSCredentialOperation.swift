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
    var revocationNotified = false
    var admitted = false
    var terminalStartReplyRequired = false
    var terminal: [String: Any]?
    var completing = false
    var biometricEnrollmentRetired = false
    var work: IOSPrivateWorkRegistration?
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
  private let workEffects: IOSPrivateWorkEffects
  private var active: Operation?
  private var covered = false
  // Only settled public receipts survive replacement; no input or capability does.
  private var terminals: [(String, [String: Any])] = []

  init(workEffects: IOSPrivateWorkEffects, safe: @escaping () -> Bool, selectedSession: @escaping () -> String?,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       sendRevoked: @escaping (String, String) -> Void) {
    self.safe = safe; self.selectedSession = selectedSession
    self.now = now; self.sendRevoked = sendRevoked
    self.workEffects = workEffects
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
    let operation = Operation(id: id, current: current, cancel: cancel, reply: reply)
    guard let work = workEffects.begin(VAULT_WORK_CREDENTIAL, retire: { [weak self, weak operation] reason in
      guard let self, let operation, self.active === operation else { return }
      self.revoke(reason: reason == .lock ? "lock" : reason == .unknown ? "selectionReplaced" : "background")
    }) else { reply(Self.failure(id, "busy")); return false }
    operation.work = work
    active = operation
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
    }, interrupted: { [weak self, weak operation] failure in
      guard let self, let operation, self.active === operation else { return }
      // Notify the exact peer before synchronous settlement, without converting
      // deliberate parent cancellation into a selection-replacement cause.
      if !operation.revoked {
        let reason: String? = switch failure {
        case .cancelled: nil
        case .screenCaptureActive: "capture"
        case .screenshotTaken: "screenshot"
        case .expired: "expired"
        default: "selectionReplaced"
        }
        self.revoke(notificationReason: reason ?? "selectionReplaced", cancellationReason: reason)
      }
      operation.eraseToken()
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

  /// Preserve an existing start-reply contract without granting protected admission.
  func requireTerminalStartReply() { active?.terminalStartReplyRequired = true }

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

  func suspend() { covered = true }

  func resume() {
    covered = false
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
    case .faceIDUnavailable: feedback = "faceIDUnavailable"
    case .touchIDUnavailable: feedback = "touchIDUnavailable"
    case .biometricsUnavailable: feedback = "biometricsUnavailable"
    case .biometricsLockedOut: feedback = "biometricsLockedOut"
    }
    operation.reply = nil
    operation.challengePending = false
    reply(["version": 1, "operation": operation.id, "next": "needCredential",
      "purpose": String(describing: prompt.purpose), "method": prompt.method == .pin ? "pin" : "password",
      "remainingDelayMs": delay, "feedback": feedback,
      "token": FlutterStandardTypedData(bytes: token.transportCopy())])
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
    guard operation.current(), prompt.isCurrent else { revoke(reason: "expired"); return }
    // The packet remains a synchronous borrow. Discard it and issue a new
    // token only on safe resume, preserving the original delay deadline.
    guard safe() else {
      guard covered, operation.work?.live == true else { revoke(reason: "expired"); return }
      operation.challengePending = true
      return
    }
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
    revoke(notificationReason: reason, cancellationReason: reason, allowRewind: allowRewind)
  }

  private func revoke(notificationReason: String?, cancellationReason: String?,
                      allowRewind: Bool = false) {
    guard let operation = active else { return }
    let alreadyRevoked = operation.revoked
    operation.revoked = true; operation.eraseToken()
    // A parent can interrupt the prompt before this exact work effect arrives.
    // The peer still needs its event to join the pending terminal cleanup.
    if let reason = notificationReason, !operation.revocationNotified {
      operation.revocationNotified = true
      sendRevoked(operation.id, reason)
    }
    guard !alreadyRevoked else { return }
    let handled = operation.cancel(allowRewind && operation.current() && safe(), cancellationReason)
    if !handled {
      operation.prompt?.interrupt(cancellationReason == "capture" ? .screenCaptureActive :
        cancellationReason == "screenshot" ? .screenshotTaken : .cancelled)
    }
  }

  func complete(id: String, value: Any?, cancelledChild: Bool = false) {
    precondition(Thread.isMainThread)
    guard let operation = active, operation.id == id, !operation.completing else { return }
    operation.completing = true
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
    } else if let purposeError, let payload = value as? [String: Any],
              payload["kind"] as? String == "sharedSpend",
              Self.requestRefusalCodes.contains(purposeError) {
      // Like numeric nativeStatus replies, the purpose failed even though the credential step settled.
      rawTerminal = done(id, outcome: "completed", value: payload, retired: operation.biometricEnrollmentRetired)
    } else if let purposeError {
      rawTerminal = purposeError == "cancelled" ? done(id, outcome: "cancelled", value: nil, retired: false) :
        Self.failure(id, Self.failureCode("vault_" + purposeError))
    } else {
      let payload = value as? [String: Any]
      let cancelled = cancelledChild || payload?["status"] as? String == "cancelled"
      rawTerminal = done(id, outcome: cancelled ? "cancelled" : "completed", value: payload,
        retired: !cancelled && operation.biometricEnrollmentRetired)
    }
    var terminal = FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(rawTerminal).count <=
      IOSCredentialWirePacket.maximumBytes ? rawTerminal : Self.failure(id, "unavailable")
    let payload = value as? [String: Any]
    let cleanupConfirmed = rawTerminal["code"] as? String != "cleanupUncertain" &&
      payload?["code"] as? String != "vault_storage" && purposeError != "storage"
    let cleanupSettled = operation.work?.end(confirmed: cleanupConfirmed) == true
    if !cleanupSettled { terminal = Self.failure(id, "cleanupUncertain") }
    operation.work = nil
    operation.terminal = terminal
    // The parent deadline can settle before the open keypad's own timer.
    if payload?["kind"] as? String == "sharedSpend", purposeError == "expired",
       operation.reply == nil, !operation.revocationNotified {
      operation.revocationNotified = true
      sendRevoked(operation.id, "expired")
    }
    let reply = operation.reply; operation.reply = nil
    let waiters = operation.revocationWaiters; operation.revocationWaiters.removeAll()
    active = nil
    terminals.append((id, terminal))
    if terminals.count > 8 { terminals.removeFirst() }
    // Only the original general-purpose start reply may retain its pre-admission
    // typed failure. Secret-channel calls always receive the closed step union.
    if cleanupSettled && !operation.admitted && !operation.terminalStartReplyRequired,
       value is FlutterError || purposeError != nil { reply?(value) }
    else { reply?(terminal) }
    waiters.forEach { $0(terminal) }
  }

  private func done(_ id: String, outcome: String, value: [String: Any]?, retired: Bool) -> [String: Any] {
    ["version": 1, "operation": id, "next": "done", "result": [
      "outcome": outcome, "selectionSession": (outcome == "completed" ? selectedSession() : nil) as Any? ?? NSNull(),
      "biometricEnrollmentRetired": retired, "value": value as Any? ?? NSNull()]]
  }

  private static let requestRefusalCodes = Set([
    IOSVaultFailure.invalidInput, .bindingMismatch, .signingFailed, .networkMismatch, .resourceLimit,
    .unsupportedAddress, .consensusBranchExpiry, .oneTimeAddressVerificationDisabled, .unsupportedRequest,
    .unsupportedVersion, .roundContinuationUnavailable, .externalSaplingRecipient, .orchardInflow,
    .saplingNewFunds, .mixedPurpose, .expiryOutOfRange, .pqTransparentNotOwned,
  ].compactMap { $0.signingErrorResult["code"] as? String })

  private static func failureCode(_ code: String) -> String {
    switch code {
    case "invalid_argument", "vault_invalid_input": return "invalidRequest"
    case "vault_busy": return "busy"
    case "vault_inactive": return "inactive"
    case "vault_denied": return "denied"
    case "vault_expired": return "expired"
    case "vault_custody_missing": return "custodyMissing"
    case "vault_custody_corrupt": return "custodyCorrupt"
    case "vault_storage": return "cleanupUncertain"
    default: return "unavailable"
    }
  }
}
