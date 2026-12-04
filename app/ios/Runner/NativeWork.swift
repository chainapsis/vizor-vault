import Foundation
import UIKit

/// The retained reset command owns exclusion through its worker and terminal
/// reply. It cannot retain a scan handle or dispatch any retired flat command.
final class IOSNativeResetWork {
  final class Call {
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    fileprivate var interruption: Bool?
    fileprivate var finishing = false
    fileprivate init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use) {
      self.owner = owner; self.use = use
    }
    var isCurrent: Bool { interruption == nil && !finishing && use.isCurrent }
    var verifiedInterruption: Bool? { interruption }
  }
  private let gate: IOSVaultStorageGate
  private var call: Call?
  init(gate: IOSVaultStorageGate) { self.gate = gate }
  deinit { call?.owner.abandon() }
  var hasOwner: Bool { call != nil }

  func reserve() throws -> Call {
    precondition(Thread.isMainThread)
    guard call == nil else { throw IOSVaultFailure.busy }
    let owner = try gate.reserveOwner()
    do {
      let value = Call(owner: owner, use: try owner.acquireUse())
      call = value
      return value
    } catch { owner.close(); throw error }
  }

  func interrupt(verified: Bool) {
    precondition(Thread.isMainThread)
    guard let call else { return }
    if !verified { call.use.block() }
    call.interruption = verified
  }

  func finish(_ value: Call, verified: Bool, reply: () -> Void) {
    precondition(Thread.isMainThread)
    guard call === value, !value.finishing else { return }
    value.finishing = true
    if !(value.interruption ?? verified) { value.use.block() }
    reply()
    // A lifecycle callback can reenter during the terminal reply.
    if value.interruption == false { value.use.block() }
    value.use.close(); value.owner.close(); call = nil
  }
}

final class IOSCameraPermissionOwner {
  private final class Request {
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    var reply: ((Bool) -> Void)?
    var interrupted = false
    var finished = false
    let waitForForegroundReturn: Bool
    var sawInactive = false
    var returnedToForeground = false
    var granted: Bool?
    init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use,
         waitForForegroundReturn: Bool, reply: @escaping (Bool) -> Void) {
      self.owner = owner; self.use = use; self.waitForForegroundReturn = waitForForegroundReturn; self.reply = reply
    }
  }
  private let gate: IOSVaultStorageGate
  private var current: Request?
  init(gate: IOSVaultStorageGate) { self.gate = gate }
  var isPending: Bool { current != nil }
  func request(_ osRequest: (@escaping (Bool) -> Void) -> Void,
               waitForForegroundReturn: Bool = false, reply: @escaping (Bool) -> Void) throws {
    precondition(Thread.isMainThread)
    guard current == nil else { throw IOSVaultFailure.busy }
    let owner = try gate.reserveOwner()
    let use: IOSVaultStorageGate.Use
    do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    let request = Request(owner: owner, use: use, waitForForegroundReturn: waitForForegroundReturn, reply: reply)
    current = request
    osRequest { granted in
      if Thread.isMainThread { self.receive(request, granted: granted) }
      else { DispatchQueue.main.async { self.receive(request, granted: granted) } }
    }
  }
  func willResignActive() {
    precondition(Thread.isMainThread)
    guard let current, current.waitForForegroundReturn, !current.interrupted else { return }
    current.sawInactive = true
    current.returnedToForeground = false
  }
  func didBecomeActive() {
    precondition(Thread.isMainThread)
    guard let current, current.sawInactive, !current.interrupted else { return }
    current.returnedToForeground = true
    finishIfReady(current)
  }
  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current else { return }
    current.interrupted = true
    let reply = current.reply; current.reply = nil
    reply?(false)
    // The OS callback can still be outstanding. Keep both root and use.
    finishIfReady(current)
  }
  private func receive(_ request: Request, granted: Bool) {
    precondition(Thread.isMainThread)
    guard current === request, !request.finished, request.granted == nil else { return }
    request.granted = granted
    finishIfReady(request)
  }
  private func finishIfReady(_ request: Request) {
    precondition(Thread.isMainThread)
    guard current === request, !request.finished, let granted = request.granted else { return }
    // A first-use OS callback can arrive before the prompt's inactive/active
    // callbacks. Keep the keyless exclusion until that foreground return.
    guard request.interrupted || !request.waitForForegroundReturn || request.returnedToForeground else { return }
    request.finished = true
    let reply = request.reply; request.reply = nil
    reply?(granted && !request.interrupted && request.use.isCurrent)
    request.owner.close(); request.use.close()
    current = nil
  }
}

/// Detached shutdown owns the use even when the platform view is destroyed.
/// The session queue also drains a startRunning call accepted before closure.
enum IOSCameraShutdown {
  static func stop(on queue: DispatchQueue, use: IOSVaultStorageGate.Use?,
                   isRunning: @escaping () -> Bool, stopRunning: @escaping () -> Void,
                   completion: (() -> Void)? = nil) {
    queue.async {
      if isRunning() { stopRunning() }
      let stopped = !isRunning()
      DispatchQueue.main.async {
        if !stopped { use?.block() }
        use?.close()
        completion?()
      }
    }
  }
}

struct IOSBiometricSettingsProvider {
  let isEnabled: (IOSWalletCredentialIdentity) throws -> Bool
  let configure: (IOSWalletCredentialIdentity, Bool, @escaping () -> Bool,
                  @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void
  let authorizeRemoval: (IOSWalletCredentialIdentity, @escaping () -> Bool) throws -> IOSVaultBiometrics.RemovalAuthorization
  let retire: (IOSWalletCredentialIdentity) throws -> Void

  static let live = IOSBiometricSettingsProvider(
    isEnabled: { try IOSVaultBiometrics.shared.isEnabled($0) },
    configure: { identity, enable, current, completion in
      IOSVaultBiometrics.shared.configure(identity, enable: enable,
        current: current, completion: completion)
    },
    authorizeRemoval: { try IOSVaultBiometrics.shared.authorizeRemoval($0, current: $1) },
    retire: { try IOSVaultBiometrics.shared.retire($0) })
}

/// Retains the exact settings owner until accepted native work and any
/// enrollment retirement drain. Inactivity hides UI without renewing authority.
final class IOSBiometricSettingsOperation {
  enum CaptureState: Equatable { case safe, captured, unknown }
  private final class Authorization {
    private var bytes: Data
    init(_ bytes: Data) { self.bytes = bytes }
    deinit { erase() }
    func release(using release: (Data) throws -> Void) throws {
      defer { erase() }
      try release(bytes)
    }
    func erase() {
      bytes.resetBytes(in: bytes.startIndex..<bytes.endIndex)
      bytes.removeAll(keepingCapacity: false)
    }
  }
  private enum Phase {
    case idle, preparing
    case waitingForConfiguration(Bool), configuring(Bool), verifyingEnable
    case authorizingRemoval, waitingForRemovalResult(Result<IOSVaultBiometrics.RemovalAuthorization, IOSVaultFailure>)
    case waitingForFallback, authorizingFallback
    case waitingForResult(Bool, Result<Void, IOSVaultFailure>)
    case waitingForPolicyUpdate, updatingPolicy
    case waitingForPolicyResult(Result<Void, IOSVaultFailure>)
    case retiring, closed
  }

  private let owner: IOSVaultStorageGate.Owner
  private let use: IOSVaultStorageGate.Use
  private let identity: IOSWalletCredentialIdentity
  private let lifetime: NativeBridge.WalletAuthorizationDeadline
  private let deadline: TimeInterval
  private let selectionIsCurrent: () -> Bool
  private let foregroundAdmission: () -> Bool
  private let worker: DispatchQueue
  private let provider: IOSBiometricSettingsProvider
  private let authorization: Authorization?
  private let fallbackAttempt: IOSWalletPINAttemptFlow.Attempt?
  private let signingPolicyUpdate: ((@escaping () -> Bool) throws -> Void)?
  private let releaseAuthorization: (Data) throws -> Void
  private var expiration: DispatchWorkItem?
  private var activationObservers: [NSObjectProtocol] = []
  private weak var departingCredential: IOSCredentialPrompt?
  private let presentCredential: ((IOSCredentialPrompt, @escaping () -> Bool) throws -> Void)?
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private weak var presenter: UIViewController?
  private weak var window: UIWindow?
  private weak var scene: UIWindowScene?
  private var fallback: IOSWalletPINAttemptFlow?
  private var ownsNewEnrollment = false
  private var phase = Phase.idle

  #if DEBUG
  var testCaptureState: (() -> CaptureState)?
  #endif

  init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use,
       identity: IOSWalletCredentialIdentity,
       lifetime: NativeBridge.WalletAuthorizationDeadline, deadline: TimeInterval,
       presenter: UIViewController, worker: DispatchQueue,
       provider: IOSBiometricSettingsProvider,
       selectionIsCurrent: @escaping () -> Bool,
       foregroundAdmission: @escaping () -> Bool,
       signingPolicyUpdate: ((@escaping () -> Bool) throws -> Void)? = nil,
       authorization: Data?, releaseAuthorization: @escaping (Data) throws -> Void,
       departingCredential: IOSCredentialPrompt? = nil,
       presentCredential: ((IOSCredentialPrompt, @escaping () -> Bool) throws -> Void)? = nil,
       fallbackAttempt: IOSWalletPINAttemptFlow.Attempt? = nil) {
    self.owner = owner; self.use = use; self.identity = identity
    self.lifetime = lifetime; self.deadline = deadline
    self.presenter = presenter
    let presentationWindow = presenter.viewIfLoaded?.window
    window = presentationWindow; scene = presentationWindow?.windowScene
    self.departingCredential = departingCredential
    self.presentCredential = presentCredential
    self.worker = worker; self.provider = provider
    self.selectionIsCurrent = selectionIsCurrent
    self.foregroundAdmission = foregroundAdmission
    self.signingPolicyUpdate = signingPolicyUpdate
    self.authorization = authorization.map(Authorization.init)
    self.fallbackAttempt = fallbackAttempt
    self.releaseAuthorization = releaseAuthorization
  }

  deinit {
    expiration?.cancel()
    activationObservers.forEach(NotificationCenter.default.removeObserver)
    switch phase {
    case .closed: break
    default: lifetime.close(); use.block(); owner.abandon(); use.close()
    }
  }

  // Called by LocalAuthentication's background watcher as well as main-thread UI.
  var isCurrent: Bool {
    lifetime.isCurrent(deadline) && use.isCurrent && selectionIsCurrent()
  }

  var requiresPrivacyCover: Bool {
    if case .closed = phase { return false }
    return !isCurrent
  }

  func start(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard case .idle = phase else {
      completion(.failure(.cancelled)); return
    }
    self.completion = completion
    phase = .preparing
    // A scene callback may precede UIApplication's active state after an OS
    // prompt. Resume only when the original owner passes both foreground gates.
    for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
      activationObservers.append(NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main
      ) { [weak self] _ in self?.resume() })
    }
    departingCredential?.afterCredentialRelease { [weak self] released in
      guard let self else { return }
      guard released else { self.revoke(); return }
      self.departingCredential = nil; self.resume()
    }
    let expiration = DispatchWorkItem { [weak self] in self?.revoke() }
    self.expiration = expiration
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - IOSMonotonicClock.now()),
      execute: expiration)
    worker.async {
      let prepared: Result<Bool, IOSVaultFailure>
      do {
        // Revocation still has to release any accepted first-factor token.
        do { try self.authorization?.release(using: self.releaseAuthorization) }
        catch { throw IOSVaultFailure.storage }
        guard self.isCurrent else { throw IOSVaultFailure.cancelled }
        prepared = .success(self.signingPolicyUpdate == nil
          ? try self.provider.isEnabled(self.identity) : false)
      } catch { prepared = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async { self.prepared(prepared) }
    }
  }

  private func prepared(_ result: Result<Bool, IOSVaultFailure>) {
    guard case .preparing = phase else { return }
    phase = .idle
    switch result {
    case .failure(let failure): finish(.failure(failure))
    case .success(let enabled):
      phase = signingPolicyUpdate == nil ? .waitingForConfiguration(enabled) : .waitingForPolicyUpdate
      resume()
    }
  }

  private var samePresentation: Bool {
    guard let presenter, let window, let scene else { return false }
    return presenter.viewIfLoaded?.window === window && window.windowScene === scene
  }

  private var foreground: Bool {
    samePresentation && foregroundAdmission() &&
      UIApplication.shared.applicationState == .active && scene?.activationState == .foregroundActive
  }

  private var captureState: CaptureState {
    #if DEBUG
    if let testCaptureState { return testCaptureState() }
    #endif
    guard samePresentation, let presenter, let scene else { return .unknown }
    if scene.screen.isCaptured { return .captured }
    if #available(iOS 17.0, *) {
      switch presenter.traitCollection.sceneCaptureState {
      case .inactive: return .safe
      case .active: return .captured
      case .unspecified: return .unknown
      @unknown default: return .unknown
      }
    }
    return .safe
  }

  func captureProtectionChanged() {
    precondition(Thread.isMainThread)
    if !samePresentation || captureState == .captured || (foreground && captureState != .safe) {
      revoke()
    }
  }

  func resume() {
    precondition(Thread.isMainThread)
    if !samePresentation || !isCurrent || captureState == .captured ||
        (foreground && captureState != .safe) {
      revoke(); return
    }
    guard foreground else { return }
    guard departingCredential == nil else { return }
    if let presented = presenter?.presentedViewController {
      revoke(); return
    }
    switch phase {
    case .waitingForConfiguration(let enabled): configure(wasEnabled: enabled)
    case .waitingForRemovalResult(let result): receiveRemoval(result)
    case .waitingForFallback: authorizeFallback()
    case .waitingForResult(let enabled, let configured): settle(configured, wasEnabled: enabled)
    case .waitingForPolicyUpdate: updateSigningPolicy()
    case .waitingForPolicyResult(let result): settleSigningPolicy(result)
    default: break
    }
  }

  private func updateSigningPolicy() {
    guard case .waitingForPolicyUpdate = phase,
          let signingPolicyUpdate, let presenter else { revoke(); return }
    if let presented = presenter.presentedViewController {
      revoke(); return
    }
    phase = .updatingPolicy
    worker.async {
      let updated: Result<Void, IOSVaultFailure>
      do {
        try self.lifetime.commit(self.deadline) {
          guard self.isCurrent else { throw IOSVaultFailure.cancelled }
          try signingPolicyUpdate({ self.isCurrent })
          guard self.isCurrent else { throw IOSVaultFailure.cancelled }
        }
        updated = .success(())
      } catch { updated = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async {
        guard case .updatingPolicy = self.phase else { return }
        self.phase = .waitingForPolicyResult(updated)
        if !self.isCurrent { self.settleSigningPolicy(updated) }
        else { self.resume() }
      }
    }
  }

  private func settleSigningPolicy(_ result: Result<Void, IOSVaultFailure>) {
    guard case .waitingForPolicyResult = phase else { return }
    // A policy write never owns a new enrollment. Late cancellation cannot
    // retire the existing enrolled factor; storage uncertainty still blocks.
    if case .failure(.storage) = result { finish(result) }
    else { finish(isCurrent ? result : .failure(.cancelled)) }
  }

  private func configure(wasEnabled: Bool) {
    guard case .waitingForConfiguration = phase else { return }
    guard isCurrent, samePresentation, captureState == .safe else { revoke(); return }
    if wasEnabled {
      phase = .authorizingRemoval
      worker.async {
        let result: Result<IOSVaultBiometrics.RemovalAuthorization, IOSVaultFailure>
        do {
          guard self.isCurrent else { throw IOSVaultFailure.cancelled }
          result = .success(try self.provider.authorizeRemoval(self.identity, { self.isCurrent }))
        } catch { result = .failure((error as? IOSVaultFailure) ?? .storage) }
        DispatchQueue.main.async {
          guard case .authorizingRemoval = self.phase else { return }
          self.phase = .waitingForRemovalResult(result)
          if !self.isCurrent { self.revoke() } else { self.resume() }
        }
      }
      return
    }
    phase = .configuring(false)
    provider.configure(identity, true, { [weak self] in self?.isCurrent == true }) { configured in
      DispatchQueue.main.async {
        guard case .configuring(false) = self.phase else { return }
        guard case .success = configured else {
          self.phase = .waitingForResult(false, configured)
          if !self.isCurrent { self.settle(configured, wasEnabled: false) } else { self.resume() }
          return
        }
        self.ownsNewEnrollment = true
        self.phase = .verifyingEnable
        self.worker.async {
          let verified: Result<Void, IOSVaultFailure>
          do {
            guard try self.provider.isEnabled(self.identity) else { throw IOSVaultFailure.storage }
            verified = .success(())
          } catch { verified = .failure(.storage) }
          DispatchQueue.main.async {
            guard case .verifyingEnable = self.phase else { return }
            self.phase = .waitingForResult(false, verified)
            if !self.isCurrent { self.settle(verified, wasEnabled: false) } else { self.resume() }
          }
        }
      }
    }
  }

  private func receiveRemoval(_ result: Result<IOSVaultBiometrics.RemovalAuthorization, IOSVaultFailure>) {
    guard case .waitingForRemovalResult = phase else { return }
    switch result {
    case .failure(let failure): finish(.failure(failure))
    case .success(.authorized): disable()
    case .success(.credentialRequired):
      phase = .waitingForFallback
      resume()
    }
  }

  private func authorizeFallback() {
    guard case .waitingForFallback = phase, let fallbackAttempt, let presenter else {
      finish(.failure(.storage)); return
    }
    phase = .authorizingFallback
    let flow = IOSWalletPINAttemptFlow(purpose: .authorize, credentialMethod: identity.method,
      worker: worker, presenter: { [weak self, weak presenter] controller in
        guard let self, let presenter, self.isCurrent, self.foreground,
              self.captureState == .safe, presenter.presentedViewController == nil else {
          throw IOSVaultFailure.cancelled
        }
        self.departingCredential = controller
        controller.afterCredentialRelease { [weak self] released in
          guard let self else { return }
          guard released else { self.revoke(); return }
          self.departingCredential = nil; self.resume()
        }
        guard let presentCredential = self.presentCredential else { throw IOSVaultFailure.inactive }
        try presentCredential(controller, { [weak self] in self?.isCurrent == true })
      }, attempt: { [weak self] pin, current in
        guard let self else { throw IOSVaultFailure.cancelled }
        return try fallbackAttempt(pin, { self.isCurrent && current() })
      })
    fallback = flow
    flow.start { [weak self] result in self?.receiveFallback(result) }
  }

  private func receiveFallback(_ result: Result<IOSWalletAttemptResult, IOSVaultFailure>) {
    guard case .authorizingFallback = phase else { return }
    fallback = nil
    switch result {
    case .success(let attempt) where attempt.outcome == .ok && attempt.continuation.count == 32 &&
      attempt.continuation.contains(where: { $0 != 0 }):
      // A revoked flow may still return an accepted Rust continuation. Always
      // drain that exact token, including when removal is no longer authorized.
      disable(pendingAuthorization: attempt.continuation)
    case .failure(let failure): finish(.failure(failure))
    default: finish(.failure(.storage))
    }
  }

  private func disable(pendingAuthorization: Data? = nil) {
    phase = .configuring(true)
    let pending = pendingAuthorization.map(Authorization.init)
    worker.async {
      var released = false
      var result: Result<Void, IOSVaultFailure>
      do {
        try self.lifetime.commit(self.deadline) {
          guard self.isCurrent else { throw IOSVaultFailure.cancelled }
          if let pending {
            released = true
            do { try pending.release(using: self.releaseAuthorization) }
            catch { throw IOSVaultFailure.storage }
          }
          guard self.isCurrent else { throw IOSVaultFailure.cancelled }
          do {
            try self.provider.retire(self.identity)
            guard try !self.provider.isEnabled(self.identity) else { throw IOSVaultFailure.storage }
          } catch { throw IOSVaultFailure.storage }
          guard self.isCurrent else { throw IOSVaultFailure.cancelled }
        }
        result = .success(())
      } catch { result = .failure((error as? IOSVaultFailure) ?? .storage) }
      if let pending, !released {
        do { try pending.release(using: self.releaseAuthorization) }
        catch { result = .failure(.storage) }
      }
      DispatchQueue.main.async {
        guard case .configuring(true) = self.phase else { return }
        self.phase = .waitingForResult(true, result)
        if !self.isCurrent { self.settle(result, wasEnabled: true) } else { self.resume() }
      }
    }
  }

  private func settle(_ configured: Result<Void, IOSVaultFailure>, wasEnabled: Bool) {
    guard case .waitingForResult = phase else { return }
    let succeeded: Bool
    if case .success = configured { succeeded = true } else { succeeded = false }
    if !wasEnabled, ownsNewEnrollment, !isCurrent || !succeeded {
      phase = .retiring
      worker.async {
        let settled: Result<Void, IOSVaultFailure>
        do {
          try self.provider.retire(self.identity)
          guard try !self.provider.isEnabled(self.identity) else { throw IOSVaultFailure.storage }
          if case .failure(.storage) = configured { settled = .failure(.storage) }
          else { settled = .failure(.cancelled) }
        } catch { settled = .failure(.storage) }
        DispatchQueue.main.async {
          guard case .retiring = self.phase else { return }
          self.phase = .idle
          self.finish(settled)
        }
      }
    } else if case .failure(.storage) = configured { finish(configured) }
    else { finish(isCurrent ? configured : .failure(.cancelled)) }
  }

  func revoke() {
    precondition(Thread.isMainThread)
    lifetime.close()
    switch phase {
    case .waitingForRemovalResult(.failure(.storage)):
      finish(.failure(.storage))
    case .waitingForConfiguration, .waitingForRemovalResult, .waitingForFallback, .waitingForPolicyUpdate:
      finish(.failure(.cancelled))
    case .authorizingFallback: fallback?.cancel()
    case .waitingForResult(let enabled, let configured): settle(configured, wasEnabled: enabled)
    case .waitingForPolicyResult(let result): settleSigningPolicy(result)
    // Accepted work must settle before its storage owner can be released.
    case .idle, .preparing, .authorizingRemoval, .configuring, .verifyingEnable,
         .updatingPolicy, .retiring, .closed: break
    }
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    if case .closed = phase { return }
    phase = .closed
    lifetime.close()
    expiration?.cancel(); expiration = nil
    activationObservers.forEach(NotificationCenter.default.removeObserver)
    activationObservers.removeAll()
    authorization?.erase()
    if case .failure(.storage) = result { use.block() }
    fallback = nil
    use.close(); owner.close()
    let callback = completion; completion = nil
    callback?(result)
  }
}
