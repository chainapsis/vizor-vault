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
  let retire: (IOSWalletCredentialIdentity) throws -> Void

  static let live = IOSBiometricSettingsProvider(
    isEnabled: { try IOSVaultBiometrics.shared.isEnabled($0) },
    configure: { identity, enable, current, completion in
      IOSVaultBiometrics.shared.configure(identity, enable: enable,
        current: current, completion: completion)
    },
    retire: { try IOSVaultBiometrics.shared.retire($0) })
}

enum IOSBiometricConfirmationReply {
  static func accepted(_ value: Any?, id: String) -> Bool {
    guard let source = value as? [String: Any],
          Set(source.keys) == ["version", "id", "confirmed"],
          let version = source["version"], let replyID = source["id"],
          IOSAccountReveal.parse(["version": version, "id": replyID]) == id,
          let confirmed = source["confirmed"] as? NSNumber,
          CFGetTypeID(confirmed) == CFBooleanGetTypeID() else { return false }
    return confirmed.boolValue
  }
}

/// Retains the exact first-factor owner until accepted native work and any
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
    case waitingForConfirmation(Bool), confirming(Bool), configuring(Bool)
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
  private let authorization: Authorization
  private let signingPolicyUpdate: ((@escaping () -> Bool) throws -> Void)?
  private let releaseAuthorization: (Data) throws -> Void
  private let presentConfirmation: (Bool, @escaping () -> Void, @escaping () -> Void) -> Void
  private var expiration: DispatchWorkItem?
  private var activationObservers: [NSObjectProtocol] = []
  private weak var departingCredential: IOSWalletPINViewController?
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private weak var presenter: UIViewController?
  private weak var window: UIWindow?
  private weak var scene: UIWindowScene?
  private var phase = Phase.idle

  #if DEBUG
  var testConfirmation: ((Bool, @escaping () -> Void, @escaping () -> Void) -> Void)?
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
       presentConfirmation: @escaping (Bool, @escaping () -> Void, @escaping () -> Void) -> Void,
       authorization: Data, releaseAuthorization: @escaping (Data) throws -> Void) {
    self.owner = owner; self.use = use; self.identity = identity
    self.lifetime = lifetime; self.deadline = deadline
    self.presenter = presenter
    let presentationWindow = presenter.viewIfLoaded?.window
    window = presentationWindow; scene = presentationWindow?.windowScene
    departingCredential = presenter.presentedViewController as? IOSWalletPINViewController
    self.worker = worker; self.provider = provider
    self.selectionIsCurrent = selectionIsCurrent
    self.foregroundAdmission = foregroundAdmission
    self.signingPolicyUpdate = signingPolicyUpdate
    self.presentConfirmation = presentConfirmation
    self.authorization = Authorization(authorization)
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
    departingCredential?.afterCredentialDismissal { [weak self] in self?.resume() }
    let expiration = DispatchWorkItem { [weak self] in self?.revoke() }
    self.expiration = expiration
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - IOSMonotonicClock.now()),
      execute: expiration)
    worker.async {
      let prepared: Result<Bool, IOSVaultFailure>
      do {
        guard self.use.isCurrent else { throw IOSVaultFailure.cancelled }
        try self.authorization.release(using: self.releaseAuthorization)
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
      phase = signingPolicyUpdate == nil ? .waitingForConfirmation(enabled) : .waitingForPolicyUpdate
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
    switch phase {
    case .waitingForConfirmation(let enabled): showConfirmation(enabled: enabled)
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
      if presented === departingCredential { return }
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

  private func showConfirmation(enabled: Bool) {
    guard let presenter else { revoke(); return }
    if let presented = presenter.presentedViewController {
      if presented === departingCredential { return }
      revoke(); return
    }
    phase = .confirming(enabled)
    let confirm: () -> Void = { [weak self] in self?.confirm(wasEnabled: enabled) }
    let cancel: () -> Void = { [weak self] in self?.revoke() }
    #if DEBUG
    if let testConfirmation {
      testConfirmation(enabled, { confirm() }, { cancel() }); return
    }
    #endif
    presentConfirmation(enabled, confirm, cancel)
  }

  private func confirm(wasEnabled: Bool) {
    guard case .confirming = phase else { return }
    guard isCurrent, foreground, captureState == .safe else { revoke(); return }
    phase = .configuring(wasEnabled)
    provider.configure(identity, !wasEnabled, { [weak self] in self?.isCurrent == true }) { configured in
      DispatchQueue.main.async {
        guard case .configuring = self.phase else { return }
        self.phase = .waitingForResult(wasEnabled, configured)
        if !self.isCurrent { self.settle(configured, wasEnabled: wasEnabled) }
        else { self.resume() }
      }
    }
  }

  private func settle(_ configured: Result<Void, IOSVaultFailure>, wasEnabled: Bool) {
    guard case .waitingForResult = phase else { return }
    if !wasEnabled, case .success = configured, !isCurrent {
      phase = .retiring
      worker.async {
        let settled = NativeBridge.settleExpiredBiometricEnable(configured,
          identity: self.identity, current: false, retire: self.provider.retire)
        DispatchQueue.main.async {
          guard case .retiring = self.phase else { return }
          self.phase = .idle
          self.finish(settled)
        }
      }
    } else { finish(configured) }
  }

  func revoke() {
    precondition(Thread.isMainThread)
    lifetime.close()
    switch phase {
    case .waitingForConfirmation, .confirming, .waitingForPolicyUpdate:
      finish(.failure(.cancelled))
    case .waitingForResult(let enabled, let configured): settle(configured, wasEnabled: enabled)
    case .waitingForPolicyResult(let result): settleSigningPolicy(result)
    // Accepted work must settle before its storage owner can be released.
    case .idle, .preparing, .configuring, .updatingPolicy, .retiring, .closed: break
    }
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    if case .closed = phase { return }
    phase = .closed
    lifetime.close()
    expiration?.cancel(); expiration = nil
    activationObservers.forEach(NotificationCenter.default.removeObserver)
    activationObservers.removeAll()
    authorization.erase()
    if case .failure(.storage) = result { use.block() }
    use.close(); owner.close()
    // Settling this exact bridge call retires its bound Flutter confirmation.
    let callback = completion; completion = nil
    callback?(result)
  }
}
