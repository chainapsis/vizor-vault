import Flutter
import Foundation
import UIKit

/// Relays the Rust camera permission snapshot to the OS prompt and Dart arm
/// handshake. It owns no storage root or decision.
final class IOSCameraPermissionBridge {
  private let sendEvent: (UInt32, UInt64) -> VaultLifecycleResult?
  private let methodChannel: () -> FlutterMethodChannel?
  private var reply: ((Result<Bool, IOSVaultFailure>) -> Void)?
  private var prompt: ((@escaping (Bool) -> Void) -> Void)?
  private var appliedTicket: UInt64 = 0
  private var appliedPhase: UInt32 = 0
  private var replied = false

  init(sendEvent: @escaping (UInt32, UInt64) -> VaultLifecycleResult?,
       channel: @escaping () -> FlutterMethodChannel?) {
    self.sendEvent = sendEvent; self.methodChannel = channel
  }

  func request(osStatus: UInt32, prompt: @escaping (@escaping (Bool) -> Void) -> Void,
               reply: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if self.reply != nil {
      // Rust answers a second request while the first is pending; leave the
      // first caller's reply and prompt untouched.
      let result = sendEvent(VAULT_LIFECYCLE_PERMISSION_REQUEST, UInt64(osStatus))
      let code: UInt32
      if let result, result.status == 0 {
        code = result.reply != 0 ? result.reply : VAULT_LIFECYCLE_REPLY_BUSY
      } else { code = VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE }
      deliver(code: code, reply: reply)
      return
    }
    self.reply = reply; self.prompt = prompt
    replied = false; appliedTicket = 0; appliedPhase = 0
    guard let result = sendEvent(VAULT_LIFECYCLE_PERMISSION_REQUEST, UInt64(osStatus)) else {
      finish(code: VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE); return
    }
    if result.reply != 0 { finish(code: result.reply) }
    else if result.status != 0 { finish(code: VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE) }
  }

  func effect() {
    precondition(Thread.isMainThread)
    let snapshot = vault_permission_snapshot(0)
    guard snapshot.ticket != 0 else { return }
    let fresh = appliedTicket != snapshot.ticket || appliedPhase != snapshot.phase
    if fresh { appliedTicket = snapshot.ticket; appliedPhase = snapshot.phase }
    switch snapshot.phase {
    case VAULT_PERMISSION_PHASE_ARM:
      if fresh {
        let ticket = snapshot.ticket
        let completed: (Bool) -> Void = { [weak self] accepted in
          let deliver: () -> Void = { self?.armCompleted(accepted, ticket: ticket) }
          if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
        }
        if let channel = methodChannel() {
          channel.invokeMethod("cameraPermissionTicketArmed", arguments: ["version": 1]) { value in
            var accepted = false
            if let map = value as? [String: Any], Set(map.keys) == ["version", "accepted"],
               let version = map["version"] as? Int, version == 1,
               let flag = map["accepted"] as? Bool { accepted = flag }
            completed(accepted)
          }
        } else { completed(false) }
      }
    case VAULT_PERMISSION_PHASE_PROMPT:
      if fresh {
        let ticket = snapshot.ticket
        if let prompt {
          prompt { [weak self] granted in
            let deliver: () -> Void = { self?.osCompleted(granted, ticket: ticket) }
            if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
          }
        } else { _ = sendEvent(VAULT_LIFECYCLE_PERMISSION_FAILED, ticket) }
      }
    case VAULT_PERMISSION_PHASE_COMPLETE, VAULT_PERMISSION_PHASE_REVOKED:
      if snapshot.outcome != 0 { finish(code: snapshot.outcome) }
    default: break
    }
    let after = vault_permission_snapshot(0)
    if after.ticket == snapshot.ticket && after.phase == snapshot.phase
        && after.outcome == snapshot.outcome {
      _ = sendEvent(VAULT_LIFECYCLE_EFFECTS_DONE, snapshot.ticket)
    }
  }

  private func armCompleted(_ accepted: Bool, ticket: UInt64) {
    precondition(Thread.isMainThread)
    _ = sendEvent(accepted ? VAULT_LIFECYCLE_PERMISSION_ARMED
                           : VAULT_LIFECYCLE_PERMISSION_FAILED, ticket)
  }

  private func osCompleted(_ granted: Bool, ticket: UInt64) {
    precondition(Thread.isMainThread)
    _ = sendEvent(granted ? VAULT_LIFECYCLE_PERMISSION_GRANTED
                          : VAULT_LIFECYCLE_PERMISSION_DENIED, ticket)
  }

  private func finish(code: UInt32) {
    guard !replied, let completion = reply else { return }
    replied = true; reply = nil; prompt = nil
    deliver(code: code, reply: completion)
  }

  private func deliver(code: UInt32, reply completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    switch code {
    case VAULT_LIFECYCLE_REPLY_PERMISSION_GRANTED: completion(.success(true))
    case VAULT_LIFECYCLE_REPLY_PERMISSION_DENIED: completion(.success(false))
    case VAULT_LIFECYCLE_REPLY_BUSY: completion(.failure(.busy))
    case VAULT_LIFECYCLE_REPLY_INTERRUPTED: completion(.failure(.inactive))
    default: completion(.failure(.unavailable))
    }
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
       presentCredential: ((IOSCredentialPrompt, @escaping () -> Bool) throws -> Void)? = nil,
       fallbackAttempt: IOSWalletPINAttemptFlow.Attempt? = nil) {
    self.owner = owner; self.use = use; self.identity = identity
    self.lifetime = lifetime; self.deadline = deadline
    self.presenter = presenter
    let presentationWindow = presenter.viewIfLoaded?.window
    window = presentationWindow; scene = presentationWindow?.windowScene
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
    switch result {
    case .success, .failure(.storage): finish(result)
    case .failure: finish(isCurrent ? result : .failure(.cancelled))
    }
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
    } else if wasEnabled && succeeded {
      // Verified removal cannot be undone by a late interruption.
      finish(configured)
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
