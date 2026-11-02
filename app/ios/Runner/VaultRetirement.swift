import Foundation

enum IOSRetirementDiagnosticPhase: String, CaseIterable {
  case admission = "retirement-admission", sessionReset = "retirement-session-reset"
  case witnessPreparation = "retirement-witness-preparation", witnessCheck = "retirement-witness-check"
  case keychainPresence = "retirement-keychain-presence", keychainDelete = "retirement-keychain-delete"
  case keychainAbsence = "retirement-keychain-absence", witnessRemoval = "retirement-witness-removal"
  case witnessAbsence = "retirement-witness-absence", witnessClose = "retirement-witness-close"
  case viewingInvalidate = "retirement-viewing-invalidate", finalInventory = "retirement-final-inventory"
  case networkReset = "retirement-network-reset", confirmation = "retirement-confirmation"
  case mutation = "retirement-mutation", presentation = "retirement-presentation"
  case dismissal = "retirement-dismissal", presentationClear = "retirement-presentation-clear"
  case cancelPresentation = "retirement-cancel-presentation", cancelPermit = "retirement-cancel-permit"
  case cancelRequested = "retirement-cancel-requested", cancelInactive = "retirement-cancel-inactive"
  case cancelBackground = "retirement-cancel-background", cancelAttachment = "retirement-cancel-attachment"
  case cancelWindow = "retirement-cancel-window", cancelDisappearance = "retirement-cancel-disappearance"
  case cancelCapture = "retirement-cancel-capture", cancelActivationExpired = "retirement-cancel-activation-expired"
}

/// One attempt's first failure only. No provider text, attributes or wallet data.
/// It observes existing calls; it never retries, changes policy or grants removal.
final class IOSRetirementDiagnosticTrace {
  private let lock = NSLock()
  private var first: [String: Any]?

  func fail(_ phase: IOSRetirementDiagnosticPhase, osStatus: Int32? = nil, nativeStatus: UInt32? = nil) {
    lock.lock(); defer { lock.unlock() }
    guard first == nil else { return }
    var value: [String: Any] = ["version": 1, "phase": phase.rawValue]
    if let osStatus { value["osStatus"] = osStatus }
    if let nativeStatus { value["nativeStatus"] = nativeStatus }
    first = value
  }

  func observe<T>(_ phase: IOSRetirementDiagnosticPhase, _ action: () throws -> T) rethrows -> T {
    do { return try action() }
    catch { fail(phase); throw error }
  }

  var wire: [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    return first
  }
}

enum IOSVaultRetirementStatus: String { case removed, cancelled, absent }

protocol IOSVaultRetirementScheduling {
  func worker(_ action: @escaping () -> Void)
  func main(_ action: @escaping () -> Void)
  func timeout(_ action: @escaping () -> Void) -> () -> Void
}

extension IOSVaultRetirementScheduling {
  func timeout(_ action: @escaping () -> Void) -> () -> Void {
    let item = DispatchWorkItem(block: action)
    DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: item)
    return { item.cancel() }
  }
}

/// The lock covers only permit state, never a prompt, dispatch or deletion.
private final class IOSRetirementPermit {
  private enum State { case pending, authorized, committed, revoked }
  private let lock = NSLock()
  private var state = State.pending
  func authorize() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard state == .pending else { return false }; state = .authorized; return true
  }
  func consume() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard state == .authorized else { return false }; state = .committed; return true
  }
  @discardableResult func revoke() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard state != .committed else { return false }; state = .revoked; return true
  }
}

final class IOSVaultRetirementScheduler: IOSVaultRetirementScheduling {
  private let queue = DispatchQueue(label: "com.chainapsis.seal.vault-retirement")
  func worker(_ action: @escaping () -> Void) { queue.async(execute: action) }
  func main(_ action: @escaping () -> Void) { DispatchQueue.main.async(execute: action) }
}

/// Main-thread intent owns the reservation. Its serial worker alone prepares,
/// mutates and closes the held identity; commitment survives UI interruption.
final class IOSVaultRetirementFlow {
  typealias Completion = (Result<IOSVaultRetirementStatus, IOSVaultFailure>) -> Void
  private enum Phase { case new, preflight, confirming, authenticating, dispatching, closing, closed }
  let id: String
  let diagnostics: IOSRetirementDiagnosticTrace
  private let gate: IOSVaultStorageGate
  private let scheduler: IOSVaultRetirementScheduling
  private var foreground: (() -> Bool)?
  private var applicationActive: (() -> Bool)?
  private var presentationCurrent: (() -> Bool)?
  private var prepare: ((IOSVaultStorageGate.Removal) throws -> IOSPreparedVaultExpectationRemoval)?
  private var perform: ((IOSVaultStorageGate.Removal, IOSPreparedVaultExpectationRemoval) throws -> Void)?
  private var finalize: ((IOSVaultStorageGate.Removal) throws -> Void)?
  private var present: ((@escaping () -> Void, @escaping () -> Void) throws -> Void)?
  private var disable: (() -> Void)?
  private var dismiss: ((@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void)?
  private var authenticate: (((@escaping (IOSQrAutoCloseCredentialResult) -> Void)) -> () -> Void)?
  private var authenticationBusy: ((Bool) -> Void)?
  private var prompt: (() -> Void)?
  private var authenticationTimeout: (() -> Void)?
  private var authenticationResult: IOSQrAutoCloseCredentialResult?
  private let authenticationFailure: (IOSQrAutoCloseCredentialResult) -> Void
  private var credentialSucceeded = false
  private var permit: IOSRetirementPermit?
  private var phase = Phase.new
  private var reservation: IOSVaultStorageGate.Removal?
  private var prepared: IOSPreparedVaultExpectationRemoval?
  private var cancellation = false
  private var finishing = false
  private var terminal: Result<IOSVaultRetirementStatus, IOSVaultFailure>?
  private var launchReply: Completion?
  private var waiters: [Completion] = []
  var isClosed: Bool { phase == .closed }
  var hasTerminal: Bool { terminal != nil }
  var hasCredentialHandoff: Bool { phase == .authenticating }


  init(id: String, gate: IOSVaultStorageGate,
       scheduler: IOSVaultRetirementScheduling = IOSVaultRetirementScheduler(),
       diagnostics: IOSRetirementDiagnosticTrace = IOSRetirementDiagnosticTrace(),
       applicationActive: @escaping () -> Bool,
       foreground: @escaping () -> Bool, presentationCurrent: @escaping () -> Bool,
       prepare: @escaping (IOSVaultStorageGate.Removal) throws -> IOSPreparedVaultExpectationRemoval,
       perform: @escaping (IOSVaultStorageGate.Removal, IOSPreparedVaultExpectationRemoval) throws -> Void,
       finalize: @escaping (IOSVaultStorageGate.Removal) throws -> Void,
       present: @escaping (@escaping () -> Void, @escaping () -> Void) throws -> Void,
       disable: @escaping () -> Void,
       dismiss: @escaping (@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void,
       authenticationBusy: @escaping (Bool) -> Void = { _ in },
       authenticationFailure: @escaping (IOSQrAutoCloseCredentialResult) -> Void = { _ in },
       authenticate: @escaping (@escaping (IOSQrAutoCloseCredentialResult) -> Void) -> () -> Void = {
         IOSDeviceCredentialPrompt.authenticate(reason: IOSNativeCopy.retirementAuthenticationReason, completion: $0)
       }) {
    self.id = id; self.gate = gate; self.scheduler = scheduler
    self.diagnostics = diagnostics
    self.applicationActive = applicationActive
    self.foreground = foreground; self.presentationCurrent = presentationCurrent
    self.prepare = prepare; self.perform = perform; self.finalize = finalize; self.present = present
    self.disable = disable; self.dismiss = dismiss
    self.authenticate = authenticate; self.authenticationBusy = authenticationBusy
    self.authenticationFailure = authenticationFailure
  }

  func start(completion: @escaping Completion) {
    precondition(Thread.isMainThread && phase == .new)
    launchReply = completion
    do { reservation = try gate.reserveRemoval() }
    catch { diagnostics.fail(.admission); finish(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    phase = .preflight
    let reservation = self.reservation!, prepare = self.prepare!
    scheduler.worker {
      let opened = Result { try self.diagnostics.observe(.witnessPreparation) { try prepare(reservation) } }
      self.scheduler.main {
        self.prepared = try? opened.get()
        guard self.prepared != nil else { self.finish(.failure(.storage)); return }
        guard !self.cancellation, self.foreground?() == true else {
          self.closePrepared(.success(.cancelled)); return
        }
        self.phase = .confirming
        do { try self.present?({ self.confirm() }, { self.cancel { _ in } }) }
        catch {
          self.diagnostics.fail(.presentation)
          self.closePrepared((error as? IOSVaultFailure) == .storage ? .failure(.storage) : .success(.cancelled))
        }
      }
    }
  }

  /// Only the native controller receives this action; there is no channel API.
  func confirm() {
    precondition(Thread.isMainThread)
    guard phase == .confirming else { return }
    guard foreground?() == true, presentationCurrent?() == true else { cancel { _ in }; return }
    guard prepared != nil, reservation != nil, let authenticate else {
      diagnostics.fail(.confirmation); finish(.failure(.storage)); return
    }
    let attempt = IOSRetirementPermit()
    permit = attempt; phase = .authenticating; authenticationResult = nil; credentialSucceeded = false
    authenticationBusy?(true)
    guard phase == .authenticating, permit === attempt else { return }
    authenticationTimeout = scheduler.timeout { [weak self, weak attempt] in
      guard let self, let attempt else { return }
      if self.phase == .authenticating, self.permit === attempt, self.credentialSucceeded {
        self.cancel(reason: .cancelActivationExpired) { _ in }
      } else { self.credentialResult(.timedOut, attempt: attempt) }
    }
    let cancellation = authenticate { [weak self, weak attempt] outcome in
      guard let self, let attempt else { return }
      if Thread.isMainThread { self.credentialResult(outcome, attempt: attempt) }
      else { self.scheduler.main { self.credentialResult(outcome, attempt: attempt) } }
    }
    if phase == .authenticating && permit === attempt && authenticationResult == nil { prompt = cancellation }
    else { cancellation() }
  }

  private func credentialResult(_ outcome: IOSQrAutoCloseCredentialResult, attempt: IOSRetirementPermit) {
    precondition(Thread.isMainThread)
    guard phase == .authenticating, permit === attempt, authenticationResult == nil else { return }
    authenticationResult = outcome
    credentialSucceeded = outcome == .succeeded
    let cancel = prompt; prompt = nil
    if !credentialSucceeded { stopAuthenticationTimeout() }
    cancel?()
    resume()
  }

  private func stopAuthenticationTimeout() {
    let stop = authenticationTimeout; authenticationTimeout = nil; stop?()
  }

  /// Expected credential inactivity is covered; a result never bypasses active presentation.
  func resume() {
    precondition(Thread.isMainThread)
    guard phase == .authenticating, foreground?() == true,
          applicationActive?() == true, let outcome = authenticationResult else { return }
    guard presentationCurrent?() == true else {
      if credentialSucceeded { diagnostics.fail(.cancelPresentation) }
      cancel { _ in }; return
    }
    stopAuthenticationTimeout()
    guard let attempt = permit else { diagnostics.fail(.confirmation); finish(.failure(.storage)); return }
    guard outcome == .succeeded else {
      attempt.revoke(); permit = nil; authenticationResult = nil
      phase = .confirming; authenticationBusy?(false)
      authenticationFailure(outcome)
      return
    }
    guard attempt.authorize(), let reservation, let owned = prepared, let perform else {
      diagnostics.fail(.confirmation)
      finish(.failure(.storage)); return
    }
    phase = .dispatching
    disable?()
    scheduler.worker {
      var result: Result<IOSVaultRetirementStatus, IOSVaultFailure>
      do {
        try self.diagnostics.observe(.witnessCheck) { try owned.requireCurrent() }
        if attempt.consume() { try perform(reservation, owned); result = .success(.removed) }
        else { self.diagnostics.fail(.cancelPermit); result = .success(.cancelled) }
      } catch { self.diagnostics.fail(.mutation); result = .failure(.storage) }
      let closed = Result { try self.diagnostics.observe(.witnessClose) { try owned.close() } }
      if case .failure = closed { result = .failure(.storage) }
      if case .success(.removed) = result {
        do {
          guard let finalize = self.finalize else { throw IOSVaultFailure.storage }
          try finalize(reservation)
        } catch { self.diagnostics.fail(.finalInventory); reservation.block(); result = .failure(.storage) }
      }
      let delivered = result
      self.scheduler.main {
        if case .success = closed { self.prepared = nil }
        self.finish(delivered)
      }
    }
  }

  func inactive() {
    precondition(Thread.isMainThread)
    if !hasCredentialHandoff { cancel(reason: .cancelInactive) { _ in } }
  }

  func cancel(reason: IOSRetirementDiagnosticPhase = .cancelRequested, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    if let terminal { completion(terminal); return }
    if credentialSucceeded || (phase == .authenticating && reason != .cancelRequested) { diagnostics.fail(reason) }
    guard waiters.count < 64 else { completion(.failure(.busy)); return }
    waiters.append(completion)
    switch phase {
    case .preflight: cancellation = true
    case .confirming: closePrepared(.success(.cancelled))
    case .authenticating:
      permit?.revoke()
      let cancelPrompt = prompt; prompt = nil
      let cancelTimeout = authenticationTimeout; authenticationTimeout = nil
      phase = .closing
      cancelTimeout?(); cancelPrompt?()
      closePrepared(.success(.cancelled))
    case .dispatching: permit?.revoke()
    case .closing: break
    case .new: diagnostics.fail(.admission); finish(.failure(.storage))
    case .closed: preconditionFailure("Closed retirement requires an immutable receipt")
    }
  }

  func replay(completion: Completion) {
    precondition(Thread.isMainThread)
    completion(terminal ?? .failure(.busy))
  }

  private func closePrepared(_ outcome: Result<IOSVaultRetirementStatus, IOSVaultFailure>) {
    phase = .closing
    disable?()
    let owned = prepared
    scheduler.worker {
      let closed = Result { try self.diagnostics.observe(.witnessClose) { try owned?.close() } }
      self.scheduler.main {
        if case .success = closed { self.prepared = nil; self.finish(outcome) }
        else { self.finish(.failure(.storage)) }
      }
    }
  }

  private func finish(_ outcome: Result<IOSVaultRetirementStatus, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !finishing, !isClosed else { return }
    finishing = true; phase = .closing
    if case .failure(.storage) = outcome { reservation?.block() }
    var dismissed = false
    let closed: (Result<Void, IOSVaultFailure>) -> Void = { cleanup in
      precondition(Thread.isMainThread)
      guard !dismissed else { return }
      dismissed = true
      let result: Result<IOSVaultRetirementStatus, IOSVaultFailure>
      if case .success = cleanup { result = outcome }
      else { self.diagnostics.fail(.dismissal); self.reservation?.block(); result = .failure(.storage) }
      self.terminal = result
      let launch = self.launchReply; self.launchReply = nil
      let callbacks = self.waiters; self.waiters.removeAll()
      // Cache only the immutable status and any unverified file resource.
      // Never retain an old UIKit controller, bridge or Flutter result closure.
      self.foreground = nil; self.presentationCurrent = nil; self.prepare = nil; self.perform = nil; self.finalize = nil
      self.applicationActive = nil
      self.present = nil; self.disable = nil; self.dismiss = nil
      self.authenticate = nil; self.authenticationBusy = nil; self.permit = nil
      launch?(result)
      callbacks.forEach { $0(result) }
      self.reservation?.close(); self.reservation = nil; self.phase = .closed
    }
    if let dismiss { dismiss(closed) } else { closed(.success(())) }
  }
}

/// Process replay does not consume a receipt or cancel a different operation.
final class IOSVaultRetirementRegistry {
  static let process = IOSVaultRetirementRegistry()
  private var current: IOSVaultRetirementFlow?
  func diagnostics(for id: String) -> IOSRetirementDiagnosticTrace? {
    precondition(Thread.isMainThread)
    return current?.id == id ? current?.diagnostics : nil
  }
  func launch(id: String, create: () throws -> IOSVaultRetirementFlow,
              completion: @escaping IOSVaultRetirementFlow.Completion) {
    precondition(Thread.isMainThread)
    if let current, current.id == id, current.hasTerminal { current.replay(completion: completion); return }
    guard current == nil || current!.isClosed else { completion(.failure(.busy)); return }
    do {
      let flow = try create()
      precondition(flow.id == id)
      current = flow; flow.start(completion: completion)
    } catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)) }
  }
  func cancel(id: String, completion: @escaping IOSVaultRetirementFlow.Completion) {
    precondition(Thread.isMainThread)
    guard let current, current.id == id else { completion(.success(.absent)); return }
    current.cancel(completion: completion)
  }
  var hasCredentialHandoff: Bool { current?.hasCredentialHandoff == true }
  func inactive() { current?.inactive() }
  func resume() { current?.resume() }
  func interrupt() {
    precondition(Thread.isMainThread)
    current?.cancel(reason: .cancelBackground) { _ in }
  }
}
