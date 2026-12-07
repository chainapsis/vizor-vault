import Foundation

/// A native operation's presentation handle. It retains callbacks and public
/// phase metadata, never a UIKit editor, credential String or custody grant.
final class IOSCredentialPrompt {
  typealias Completion = (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  typealias Handoff = (@escaping (Bool) -> Void) -> Void

  private var purpose: IOSWalletPINPurpose
  private var method: IOSWalletCredentialMethod
  private var feedback: IOSWalletPINFeedback
  private let allowsMethodSelection: Bool
  private var phaseBackAction: (() -> Void)?
  private var setupMethodBackAction: (() -> Void)?
  private var completion: Completion?
  private var inFlightCancellation: Completion?
  private var inputClosed = false
  private var nativeSettled = false
  private var released = false
  private var releaseWaiters: [(Bool) -> Void] = []
  private var registry: IOSCredentialPresentationCoordinator?
  private var entry: IOSCredentialPresentationCoordinator.Entry?
  private var flow: IOSCredentialFlow?
  private var vault: IOSCredentialVaultContext?
  private var signing: [String: Any]?
  private var handoff: Handoff?
  private var notice: ((@escaping () -> Void) -> Void)?
  private(set) var isAwaitingUnlockBiometrics = false
  var requiresCover: Bool { registry?.requiresCover == true }
  var awaitsRevokedRelease: Bool {
    guard nativeSettled, !released, let entry, let registry else { return false }
    return registry.awaitsRevokedRelease(entry)
  }
  #if DEBUG
  var testPurpose: IOSWalletPINPurpose { purpose }
  var testMethod: IOSWalletCredentialMethod { method }
  var testFeedback: IOSWalletPINFeedback { feedback }
  var testPhaseChanged: ((IOSWalletPINPurpose, IOSWalletPINFeedback) -> Void)?
  #endif

  init(purpose: IOSWalletPINPurpose, feedback: IOSWalletPINFeedback = .none,
       phaseBackAction: (() -> Void)? = nil,
       credentialMethod: IOSWalletCredentialMethod = .pin,
       allowsMethodSelection: Bool = false,
       setupMethodBackAction: (() -> Void)? = nil,
       completion: @escaping Completion) {
    self.purpose = purpose; self.feedback = feedback; method = credentialMethod
    self.phaseBackAction = phaseBackAction
    self.allowsMethodSelection = allowsMethodSelection
    self.setupMethodBackAction = setupMethodBackAction; self.completion = completion
  }

  func bind(registry: IOSCredentialPresentationCoordinator,
            flow: IOSCredentialFlow, vault: IOSCredentialVaultContext? = nil,
            signing: [String: Any]? = nil, current: @escaping () -> Bool,
            handoff: @escaping Handoff,
            notice: @escaping (@escaping () -> Void) -> Void) throws {
    precondition(Thread.isMainThread)
    guard self.registry == nil, !inputClosed else { throw IOSVaultFailure.busy }
    self.registry = registry; self.flow = flow; self.vault = vault
    self.signing = signing; self.handoff = handoff; self.notice = notice
    do {
      entry = try registry.admit(frame: frame(), current: current,
        submit: { [weak self] input in
          guard let self, !self.inputClosed, let callback = self.completion else {
            input.erase(); return
          }
          self.method = input.method
          self.completion = nil; self.inFlightCancellation = callback
          callback(.success(input))
        }, action: { [weak self] action in self?.received(action) },
        revoke: { [weak self] failure in self?.interrupt(failure) })
    } catch {
      self.registry = nil; self.handoff = nil; self.notice = nil
      throw error
    }
  }

  private func frame() -> IOSCredentialFrame {
    var actions: [IOSCredentialAction] = []
    if purpose == .unlock {
      // Cold entry had no close/back control. Native lifecycle/API cancellation
      // remains available without adding a public bypass from the unlock page.
    } else if purpose == .confirm && phaseBackAction != nil ||
        purpose == .set && setupMethodBackAction != nil {
      actions.append(.back)
    } else { actions.append(.cancel) }
    if allowsMethodSelection, purpose == .unlock {
      actions.append(method == .pin ? .switchToPassword : .switchToPin)
    }
    return .init(flow: flow ?? .unlock, purpose: purpose, method: method,
                 feedback: feedback, actions: actions, signing: signing, vault: vault)
  }

  private func received(_ action: IOSCredentialAction) {
    guard !inputClosed else { return }
    switch action {
    case .back:
      if purpose == .confirm, let back = phaseBackAction {
        phaseBackAction = nil; back()
      } else if purpose == .set, let back = setupMethodBackAction { back() }
      else { interrupt(.cancelled) }
    case .cancel: interrupt(.cancelled)
    case .switchToPin, .switchToPassword:
      guard allowsMethodSelection, purpose == .unlock,
            let entry, let registry else { return }
      method = action == .switchToPin ? .pin : .password
      registry.replace(entry, frame: frame(), preservingDelay: true)
    }
  }

  func replace(purpose: IOSWalletPINPurpose, feedback: IOSWalletPINFeedback,
               phaseBackAction: (() -> Void)? = nil,
               credentialMethod: IOSWalletCredentialMethod? = nil,
               completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard !inputClosed, !nativeSettled else { completion(.failure(.inactive)); return }
    self.purpose = purpose; self.feedback = feedback
    if let credentialMethod { method = credentialMethod }
    self.phaseBackAction = purpose == .confirm ? phaseBackAction : nil
    self.completion = completion; inFlightCancellation = nil
    isAwaitingUnlockBiometrics = false
    #if DEBUG
    testPhaseChanged?(purpose, feedback)
    #endif
    if let entry, let registry { registry.replace(entry, frame: frame()) }
  }

  /// Concealment is only a visual precondition. Original native currentness and
  /// deadline must still pass immediately before the OS provider is invoked.
  func concealForBiometrics(completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    guard !inputClosed, !nativeSettled, let entry, let registry else {
      completion(false); return
    }
    isAwaitingUnlockBiometrics = purpose == .unlock
    registry.concealForBiometrics(entry, completion: completion)
  }

  /// The serial credential worker may wait; the native main thread never does.
  func awaitBiometricConcealment(deadline: TimeInterval,
                                current: @escaping () -> Bool) throws {
    precondition(!Thread.isMainThread)
    guard deadline.isFinite, current() else { throw IOSVaultFailure.cancelled }
    let proof = HiddenProof()
    DispatchQueue.main.async { [weak self] in
      guard let self else { proof.complete(false); return }
      self.concealForBiometrics { proof.complete($0) }
    }
    let remaining = max(0, deadline - IOSMonotonicClock.now())
    guard proof.wait(seconds: remaining), current(), IOSMonotonicClock.now() < deadline else {
      throw IOSVaultFailure.cancelled
    }
  }

  private final class HiddenProof {
    private let lock = NSLock()
    private let signal = DispatchSemaphore(value: 0)
    private var accepted = false
    func complete(_ accepted: Bool) {
      lock.lock(); self.accepted = accepted; lock.unlock(); signal.signal()
    }
    func wait(seconds: TimeInterval) -> Bool {
      guard signal.wait(timeout: .now() + seconds) == .success else { return false }
      lock.lock(); defer { lock.unlock() }; return accepted
    }
  }

  func interrupt(_ failure: IOSVaultFailure = .cancelled) {
    precondition(Thread.isMainThread)
    guard !inputClosed else { return }
    inputClosed = true
    if let entry, let registry, registry.entry === entry {
      registry.revoke(failure, reason: failure == .screenCaptureActive ? "capture" : "cancelled")
    }
    let callback = completion ?? inFlightCancellation
    completion = nil; inFlightCancellation = nil
    phaseBackAction = nil; setupMethodBackAction = nil
    callback?(.failure(failure))
  }

  /// Called after the accepted credential worker and token cleanup have joined.
  /// It never delays the operation's native/storage terminal callback.
  func finishPresentation(completion: ((Bool) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if let completion {
      if released { completion(true) } else { releaseWaiters.append(completion) }
    }
    guard !nativeSettled else { return }
    nativeSettled = true; inputClosed = true
    self.completion = nil; inFlightCancellation = nil
    phaseBackAction = nil; setupMethodBackAction = nil
    guard let entry, let registry, let handoff else { didRelease(false); return }
    registry.finish(entry, handoff: handoff) { [self] safe in didRelease(safe) }
  }

  private func didRelease(_ safe: Bool) {
    released = safe
    registry = nil; entry = nil; handoff = nil; notice = nil
    let waiters = releaseWaiters; releaseWaiters.removeAll()
    waiters.forEach { $0(safe) }
  }

  func afterCredentialRelease(_ completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    if released { completion(true) } else { releaseWaiters.append(completion) }
  }

  func presentBiometricEnrollmentRetiredNotice(completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard let notice else { interrupt(.inactive); return }
    concealForBiometrics { [weak self] hidden in
      guard hidden, self?.inputClosed == false else { return }
      self?.finishPresentation { released in
        guard released else { return }
        notice(completion)
      }
    }
  }
}
