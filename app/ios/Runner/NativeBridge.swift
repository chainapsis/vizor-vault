import AVFoundation
import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit

/// Configuration advice only. No credential prompt or custody grant is created.
enum IOSScreenLockAdvice {
  static func response(available: Bool, error: NSError?) -> [String: Any] {
    let state: String
    if available { state = "set" }
    else if error?.domain == LAError.errorDomain && error?.code == LAError.passcodeNotSet.rawValue {
      state = "notSet"
    } else { state = "unknown" }
    return ["version": 1, "state": state]
  }

  static func read() -> [String: Any] {
    let context = LAContext()
    defer { context.invalidate() }
    var error: NSError?
    let available = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    return response(available: available, error: error)
  }
}

/// UI-only launcher. It accepts no caller URL, package, permission or custody command.
enum IOSApplicationSettingsLauncher {
  static let failureCode = "application_settings_unavailable"

  @discardableResult
  static func route(_ call: FlutterMethodCall,
                    open: (URL, @escaping (Bool) -> Void) -> Void,
                    result: @escaping FlutterResult) -> Bool {
    guard call.method == "openApplicationSettings" else { return false }
    precondition(Thread.isMainThread)
    func unavailable() {
      result(FlutterError(code: failureCode, message: "App settings could not be opened.", details: nil))
    }
    guard IOSPresentationRequest.read(call.arguments),
          let url = URL(string: UIApplication.openSettingsURLString) else {
      unavailable(); return true
    }
    open(url) { opened in
      if opened { result(nil) } else { unavailable() }
    }
    return true
  }
}

enum IOSSharedSpendResponseFrameRouter {
  typealias Reply = Result<[String: Any], IOSVaultFailure>
  typealias Completion = (String, Reply) -> Void

  @discardableResult
  static func route(
    _ arguments: Any?,
    signingRoundFrame: (
      String, String, Int, @escaping (Reply) -> Void
    ) -> Void,
    completion: @escaping Completion
  ) -> Bool {
    guard let candidate = IOSSigningRoundRequest.frame(arguments) else { return false }
    signingRoundFrame(candidate.id, candidate.displayId, candidate.index) {
      completion(candidate.id, $0)
    }
    return true
  }
}

enum IOSAppVersionMetadata {
  static func supportedUpgrade(
    read: () -> VaultMobileBuffer = vault_supported_network_upgrade_name,
    free: (VaultMobileBuffer) -> Void = vault_mobile_free
  ) -> String? {
    let buffer = read()
    defer { free(buffer) }
    guard let data = buffer.data, buffer.len > 0, buffer.len <= 80 else { return nil }
    let bytes = UnsafeBufferPointer(start: data, count: buffer.len)
    guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
    return String(bytes: bytes, encoding: .utf8)
  }

  static func payload(name: String?, build: String?, supportedNetworkUpgrade: String?) -> [String: Any] {
    func valid(_ value: String?) -> Bool {
      guard let value, !value.isEmpty, value.utf8.count <= 80 else { return false }
      return value.utf8.allSatisfy { (32...126).contains($0) }
    }
    guard let name, let build, let supportedNetworkUpgrade,
          valid(name), valid(build), valid(supportedNetworkUpgrade) else {
      return ["version": 1, "name": NSNull(), "build": NSNull(), "supportedNetworkUpgrade": NSNull()]
    }
    return ["version": 1, "name": name, "build": build, "supportedNetworkUpgrade": supportedNetworkUpgrade]
  }
}

final class IOSLifecycleGate {
  struct Ticket: Equatable {
    fileprivate let generation: UInt64
  }

  private let lock = NSLock()
  private var isActive = false
  private var generation: UInt64 = 0
  private let admission: () -> Bool

  init(admission: @escaping () -> Bool = { true }) { self.admission = admission }

  /// OS foreground truth for public cleanup/guidance, never protected admission.
  var foregroundActive: Bool {
    lock.lock(); defer { lock.unlock() }
    return isActive
  }

  func didBecomeActive() {
    lock.lock()
    generation &+= 1
    isActive = true
    lock.unlock()
  }

  func didBecomeInactive() {
    lock.lock()
    generation &+= 1
    isActive = false
    lock.unlock()
  }

  func ticketIfActive() -> Ticket? {
    guard admission() else { return nil }
    lock.lock()
    defer { lock.unlock() }
    return isActive ? Ticket(generation: generation) : nil
  }

  func isCurrent(_ ticket: Ticket) -> Bool {
    guard admission() else { return false }
    lock.lock()
    defer { lock.unlock() }
    return isActive && ticket.generation == generation
  }
}

/// Resolves display-only selected-wallet reads without consulting the base
/// multi-wallet store while a passphrase-derived wallet is active. A missing
/// current context remains an explicit failure rather than an empty value.
enum IOSSelectedWalletPresentationRead {
  static func resolve<Value>(
    context: IOSAvatarContext?,
    loadBase: () throws -> Value
  ) throws -> Value? {
    guard let context else { throw IOSVaultFailure.unavailable }
    switch context.kind {
    case .base: return try loadBase()
    case .hidden: return nil
    }
  }
}

/// The Flutter contract represents the default account name as null. The
/// native wallet document stores that same state as an empty string.
enum IOSAccountNameChannelValue {
  static func encode(_ value: String?) -> Any {
    guard let value, !value.isEmpty else { return NSNull() }
    return value
  }
}

/// Non-secret Flutter entry point into the process-wide Rust mobile session owner.
///
/// Payloads stay as bounded UTF-8 JSON bytes. This bridge deliberately exposes
/// no secret payload or generic signing/authorization operation.
#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
struct IOSAppE2ERuntimeSnapshot {
  let canonicalSigningOwner: Bool
  let unifiedOwner: Bool
  let addressOwner: Bool
  let unifiedPassive: Bool
  let sharedOwner: Bool
  let sharedPhase: String?
  let responseLeaseRetained: Bool
  let framesRetained: Bool
  let cleanupFault: Bool
  let cameraOwner: Bool
  let vaultBusy: Bool
  let storageOwner: Bool
  let storageCleanupFault: Bool
  let canonicalCleanupFault: Bool
  let unifiedCleanupFault: Bool
}
#endif

final class NativeBridge: IOSSelectedWalletAuthorizationHost {
  /// Keeps one 120-second authorization deadline. Credential operations start
  /// before submission; Settings biometric toggles start at native admission.
  final class WalletAuthorizationDeadline {
    static let duration: TimeInterval = 120

    private let lock = NSRecursiveLock()
    private let now: () -> TimeInterval
    private var candidate: TimeInterval?
    private var terminal = false

    init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
      self.now = now
    }

    func beginCredentialAttempt() {
      begin()
    }

    func beginBiometricSettings() {
      begin()
    }

    private func begin() {
      lock.lock(); defer { lock.unlock() }
      guard !terminal else { return }
      candidate = now() + Self.duration
    }

    var successfulAttemptDeadline: TimeInterval? {
      lock.lock(); defer { lock.unlock() }
      return terminal ? nil : candidate
    }

    func isCurrent(_ deadline: TimeInterval) -> Bool {
      lock.lock(); defer { lock.unlock() }
      return !terminal && now() < deadline
    }

    /// Only noninteractive storage publication runs under this fence.
    func commit(_ deadline: TimeInterval, _ body: () throws -> Void) throws {
      lock.lock(); defer { lock.unlock() }
      guard !terminal, now() < deadline else { throw IOSVaultFailure.cancelled }
      try body()
    }

    func close() {
      lock.lock()
      terminal = true
      lock.unlock()
    }
  }

  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  static let shared = IOSAppE2E.makeBridge()
  #else
  static let shared = NativeBridge()
  #endif

  static let channelName = "com.keplr.vizor.vault/native"
  static let maximumPayloadBytes = 256 * 1024
  static let custodyAdmission = Notification.Name("com.keplr.vizor.vault.nativeCustodyAdmission")
  static let custodyResumed = Notification.Name("com.keplr.vizor.vault.nativeCustodyResumed")

  static func multiWalletChannelCode(_ failure: IOSVaultFailure) -> String {
    failure == .resourceLimit ? "vault_wallet_full" : failure.channelCode
  }

  static func biometricSettingsResponse(
    _ configured: Result<Void, IOSVaultFailure>,
    settingsUse: IOSVaultStorageGate.Use? = nil
  ) -> Any {
    switch configured {
    case .success:
      return ["version": 1, "status": "configured"]
    case .failure(.cancelled):
      return ["version": 1, "status": "cancelled"]
    case .failure(.storage):
      settingsUse?.block()
      return flutterError(
        code: "vault_storage", message: "Biometric settings could not be changed.")
    case .failure(let failure):
      return flutterError(
        failure: failure, message: "Biometric settings could not be changed.")
    }
  }

  static func settleExpiredBiometricEnable(
    _ configured: Result<Void, IOSVaultFailure>,
    identity: IOSWalletCredentialIdentity,
    current: Bool,
    retire: (IOSWalletCredentialIdentity) throws -> Void
  ) -> Result<Void, IOSVaultFailure> {
    guard case .success = configured, !current else { return configured }
    do {
      try retire(identity)
      return .failure(.cancelled)
    } catch {
      return .failure(.storage)
    }
  }

  static func settleWalletAttemptOwnership(
    _ result: Result<IOSWalletAttemptResult, IOSVaultFailure>,
    owner: IOSVaultStorageGate.Owner,
    use: IOSVaultStorageGate.Use,
    retainOwnershipWhen: ((IOSWalletAttemptResult) -> Bool)?
  ) -> (IOSVaultStorageGate.Owner, IOSVaultStorageGate.Use)? {
    if case .failure(.storage) = result { use.block() }
    if case .success(let value) = result, retainOwnershipWhen?(value) == true {
      return (owner, use)
    }
    use.close()
    owner.close()
    return nil
  }

  private let rustQueue = DispatchQueue(label: "com.keplr.vizor.vault.native-rust")
  private lazy var lifecycleGate = IOSLifecycleGate(admission: { [weak self] in
    self?.autoLock.admitsProtectedWork() == true
  })
  private var protectedDataObserver: NSObjectProtocol?
  private var protectedDataAvailableObserver: NSObjectProtocol?
  private var wordCoverObserver: NSObjectProtocol?
  private var wordCoverReason: String?
  private var wordDisplayCleanupFault = false
  private lazy var autoLock = IOSAutoLockController(
    protectedDataAvailable: { [weak self] in self?.protectedDataAvailable == true },
    requestLock: { [weak self] in
      let lock: () -> Void = { [weak self] in
        self?.installCredentialCover()
        self?.lockMultiWalletAfterBackground()
      }
      if Thread.isMainThread { lock() } else { DispatchQueue.main.async(execute: lock) }
    })
  private var protectedDataAvailable: Bool {
    #if DEBUG
    if let testProtectedDataAvailable { return testProtectedDataAvailable() }
    #endif
    return UIApplication.shared.isProtectedDataAvailable
  }
  private let cameraAdmissions = IOSCameraAdmissionRegistry()
  private let captureCleanupRegistry = IOSCaptureCleanupRegistry()
  private let rustAdmission: IOSRustAdmission
  let vault: IOSVaultCoordinator
  private let multiWallet: IOSMultiWalletStore
  private var biometricSettings: IOSBiometricSettingsOperation?
  #if DEBUG
  var testBiometricSettingsProvider: IOSBiometricSettingsProvider?
  #endif
  private var biometricSettingsProvider: IOSBiometricSettingsProvider {
    #if DEBUG
    return testBiometricSettingsProvider ?? .live
    #else
    return .live
    #endif
  }
  private var walletAttempt: IOSWalletPINAttemptFlow?
  private var walletAttemptKind: IOSWalletAttemptKind?
  private var walletAttemptRequestId: String?
  private var walletPasscodeChange: IOSWalletPasscodeChangeFlow?
  private var walletPasscodeChangeRequestId: String?
  private var walletPasscodeChangeReply: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var completedPasscodeChangeParents: [(id: String, expired: Bool)] = []
  private var credentialChannel: IOSCredentialChannel?
  private var credentialPrompt: IOSCredentialPrompt?
  private var credentialMessenger: FlutterBinaryMessenger?
  private weak var privacyWindow: UIWindow?
  private var credentialBackgroundEpoch: UInt64 = 0
  private var privateWorkEffects = IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }
  private lazy var credentialOperations = IOSCredentialOperationOwner(
    workEffects: privateWorkEffects,
    safe: { [weak self] in
      guard let self else { return false }
      return self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe
    }, selectedSession: { [weak self] in try? self?.multiWallet.selectionSession().wire },
    sendRevoked: { [weak self] operation, reason in
      self?.credentialChannel?.invoke("operationRevoked",
        fields: ["version": 1, "operation": operation, "reason": reason]) { _ in }
    })
  private lazy var privacyCover: IOSAppPrivacyCover = IOSAppPrivacyCover(
    safe: { [weak self] in
      guard let self, let window = self.privacyWindow else { return false }
      return self.wordDisplayBorrow?.isOpen != true && self.setupFlow?.quizDisplayActive != true && !self.wordDisplayCleanupFault &&
        self.lifecycleGate.foregroundActive && self.protectedDataAvailable &&
        self.accountDisplayIsSafe && !self.blocksPrivacyCoverRemoval &&
        self.recoveryPresentationSource()?.viewIfLoaded?.window === window
    }, facts: { [weak self] in self?.privacyNativeFacts ?? 32 },
    install: { [weak self] in
      if let window = self?.recoveryPresentationSource()?.viewIfLoaded?.window {
        IOSScanPreviewHost.installPrivacyCover(in: window)
      }
    }, release: { [weak self] permissionIsCurrent, completion in
      guard let self, let window = self.privacyWindow else { completion(false); return }
      let context = self.privacyCover.nativeContext
      let engine = self.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
      IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window,
        captureSafe: self.accountDisplayIsSafe, cleanupRequiresCover: self.blocksPrivacyCoverRemoval,
        stillSafe: { [weak self, weak window] in
          guard let self, let window else { return false }
          return permissionIsCurrent() && self.privacyCover.nativeContext == context &&
            self.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == engine &&
            self.privacyWindow === window && self.lifecycleGate.foregroundActive &&
            self.accountDisplayIsSafe && !self.blocksPrivacyCoverRemoval
        }, completion: completion)
    },
    send: { [weak self] fields in self?.credentialChannel?.invoke("privacyCover", fields: fields) { _ in } })
  #if DEBUG
  var testCredentialPrompt: IOSCredentialPrompt? { credentialPrompt }
  var testCredentialInputIsActive: Bool { credentialOperations.testAcceptsSubmission }
  var testPrivacyPeerAttached: Bool { credentialChannel?.peerAttached == true }
  var testScreenshotBlocked: (() -> Void)?
  func testEnqueueRustWork(_ work: @escaping () -> Void) { rustQueue.async(execute: work) }
  var testBackgroundLockIsInFlight: Bool { sessionLockTask != nil || sessionLockInFlight }
  var testBackgroundLockWorkersDrained: Bool { !sessionLifecycleFenceQueued && !testBackgroundLockIsInFlight }
  #endif
  private lazy var selectedAuthorizationPresenter = IOSSelectedWalletAuthorizationPresenter(
    host: self, store: multiWallet, worker: rustQueue)
  private let multiWalletMutationLock = NSLock()
  // Existing OS worker cancellation fence, never a Dart session revision.
  private var multiWalletMutationEpoch: UInt64 = 1
  private var sessionSnapshot = IOSSessionSnapshot()
  private enum EntrySelectionFence: Equatable {
    case selected(IOSWalletSelectionSession)
    case absent
    case unavailable
  }
  // Scheduling resource only; Rust owns whether this executor is current.
  private var sessionLockTask: UInt64?
  // Reply fan-out for the same Rust executor, not session/admission authority.
  private var sessionLockWaiters: [UInt64: [(VaultSessionTransitionResult) -> Void]] = [:]
  private var sessionLockReply: (UInt64, VaultSessionTransitionResult)?
  private var sessionTransitions: IOSSessionTransitions { vault.sessionTransitions }
  private var sessionLockPending: Bool {
    sessionTransitions.state().flags & IOSSessionTransitions.Flag.lockPending != 0
  }
  private var sessionLockInFlight: Bool {
    sessionTransitions.state().flags & IOSSessionTransitions.Flag.inFlight != 0
  }
  private var sessionLockFailed: Bool {
    sessionTransitions.state().flags & IOSSessionTransitions.Flag.lockFailed != 0
  }
  private var backgroundRetirementTask: UIBackgroundTaskIdentifier = .invalid
  private var multiWalletForegroundResumePending = false
  // One foreground request may wait behind an already running Rust executor.
  // Consumed when a new attempt starts; expiry alone never schedules a loop.
  private var sessionLockForegroundRetryPending = false
  // Request policy only: Rust still owns the admission fence and exact drain.
  private var sessionLockNeedsExplicitRetry = false
  private var sessionLockRequestGeneration: UInt64 = 0
  // Scheduling only; Rust remains the authority for pending Lock and receipts.
  private var sessionLifecycleFenceQueued = false
  private func userLockRetryIsRequired() -> Bool {
    if !sessionLockNeedsExplicitRetry { return false }
    if !sessionLockPending { sessionLockNeedsExplicitRetry = false }
    return sessionLockNeedsExplicitRetry
  }
  private var multiWalletCleanupFault = false
  private var storageGate: IOSVaultStorageGate { vault.storageGate }
  private lazy var nativeReset = IOSNativeResetWork(gate: storageGate)
  private lazy var cameraPermission = IOSCameraPermissionOwner(gate: storageGate)
  private let recoveryAdmission = IOSRecoveryAdmission()
  private var recoveryPresenter: IOSRecoveryOwner?
  private var setupFlow: IOSSetupFlowOwner?
  private static var setupFlowGeneration: Int64 = 0
  #if DEBUG
  private var testRecoveryCommitter: IOSMultiWalletRecoveryCommitter?
  #endif
  private let phraseAdmission = IOSRecoveryAdmission()
  private var phrasePresenter: IOSPhraseDisplayOwner?
  private var phraseAuthorizationReady: (() -> Void)?
  private var wordDisplayBorrow: IOSWordDisplayBorrow?
  private var wordDisplayEngine: ObjectIdentifier?
  private var quizAdvancePending = false
  private var quizCleanupResult: Bool?
  private var quizReadCleanup: ((Bool) -> Void)?
  private var completedPhraseParents: [String] = []
  private let passphraseAdmission = IOSRecoveryAdmission()
  private var extraWordInput: IOSExtraWordInputOwner?

  private func handleExtraWord(_ method: String,
    fields: [String: IOSCredentialWirePacket.Value], packet: IOSCredentialWirePacket,
    reply: @escaping (Any?) -> Void) {
    let id = packet.string(fields["id"], maximum: 64) ?? String(repeating: "0", count: 64)
    let keys: Set<String> = method == "extraWord.submit"
      ? ["version", "id", "token", "primary", "confirmation"] : ["version", "id"]
    guard Set(fields.keys) == keys, case .integer(1)? = fields["version"],
          IOSCredentialOperationOwner.validID(id) else {
      reply(IOSExtraWordInputOwner.failure(id, .storage)); return
    }
    if method == "extraWord.begin" {
      guard lifecycleGate.ticketIfActive() != nil else {
        reply(IOSExtraWordInputOwner.failure(id, .inactive)); return
      }
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        reply(IOSExtraWordInputOwner.failure(id, .storage)); return
      }
      guard extraWordInput?.hasWork != true, !custodyUnavailable, !cameraAdmissions.hasOwner else {
        reply(IOSExtraWordInputOwner.failure(id, .busy)); return
      }
      guard accountDisplayIsSafe, !privacyCover.requiresCover else {
        reply(IOSExtraWordInputOwner.failure(id, .unavailable)); return
      }
      let root: IOSVaultStorageGate.Owner
      do { root = try storageGate.reserveOwner() }
      catch {
        reply(IOSExtraWordInputOwner.failure(id, (error as? IOSVaultFailure) ?? .storage)); return
      }
      if let failure = passphraseAdmission.reserve() {
        root.close(); reply(IOSExtraWordInputOwner.failure(id, failure)); return
      }
      let owner = IOSExtraWordInputOwner(id: id, coordinator: vault, storageOwner: root) { [weak self] outcome in
        guard let self else { root.abandon(); return }
        if case .failure(.storage) = outcome { root.block() }
        self.passphraseAdmission.finish(outcome)
        root.close()
        self.notifyPrivacyCoverMayBeRemovedIfSafe()
      }
      rustAdmission.transition { extraWordInput = owner }
      guard privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
        protect: { [weak self] in self?.passphraseAdmission.latchFault(); self?.privacyCover.require() },
        retire: { [weak owner] _ in owner?.close() }) != nil else {
        owner.close { _ in reply(IOSExtraWordInputOwner.failure(id, .busy)) }; return
      }
      owner.begin { reply($0) }
      return
    }
    guard let owner = extraWordInput, owner.id == id else {
      if method == "extraWord.cancel", !passphraseAdmission.hasFault, !vault.hasCleanupFault {
        reply(["version": 1, "id": id, "status": "absent"])
      } else { reply(IOSExtraWordInputOwner.failure(id, .cancelled)) }
      return
    }
    switch method {
    case "extraWord.submit":
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, !privacyCover.requiresCover else {
        owner.close { _ in reply(IOSExtraWordInputOwner.failure(id, .inactive)) }; return
      }
      owner.submit(fields: fields, packet: packet) { reply($0) }
    case "extraWord.await": owner.awaitOpened { reply($0) }
    case "extraWord.cancel":
      guard !passphraseAdmission.hasFault, !vault.hasCleanupFault else {
        reply(IOSExtraWordInputOwner.failure(id, .storage)); return
      }
      owner.close { reply($0) }
    default: reply(IOSExtraWordInputOwner.failure(id, .storage))
    }
  }
  private var accountRevealObservation: (id: String, value: [String: Any], current: () -> Bool)?
  private var accountRevealId: String?
  private var accountDisplayId: String?
  private var responseDisplayId: String?
  private var presentationStore: IOSVaultPresentationStore { IOSVaultPresentationStore.forApp() }
  private lazy var oneTimeAddressVerification = IOSExperimentalSettings(
    store: presentationStore, preference: .oneTimeAddressVerification,
    publish: { vault_one_time_address_verification_policy_set($0 ? 1 : 0) }
  )

  private func bootstrapExperimentalSettings() {
    for setting in [oneTimeAddressVerification] where !setting.isInitialized {
      _ = rustAdmission.withPolicyBarrier { setting.bootstrap() }
    }
  }

  private func experimentalSetting(_ method: String) -> IOSExperimentalSettings? {
    switch method {
    case "oneTimeAddressVerificationRead", "oneTimeAddressVerificationSet": return oneTimeAddressVerification
    default: return nil
    }
  }

  private static func experimentalResponse(
    _ value: Result<Bool, IOSPresentationFailure>, _ preference: IOSExperimentalPreference
  ) -> Any {
    switch value {
    case .success(let enabled): return ["version": 1, "enabled": enabled]
    case .failure(.busy):
      return flutterError(code: "vault_busy", message: "Finish the current task before changing this setting.")
    case .failure:
      return flutterError(code: preference.unavailableCode,
                          message: "The experimental setting could not be saved or checked.")
    }
  }
  private var qrPresentation: IOSQrPresentationController<IOSSceneQrPresentationEffects>?
  private let idlePreferences = IOSIdlePreferenceController.shared
  private lazy var requestKeepAwake = IOSRequestKeepAwakeController(idle: idlePreferences)
  private var accountStorageOwner: IOSVaultStorageGate.Owner?
  private let accountCleanup = IOSAccountCleanup()
  private lazy var preparedRoundHandoff = IOSSigningRoundCoordinator.PreparedHandoff(
    prepare: { [unowned self] hidden, completion in
      let ticket = self.rustAdmission.ticket()
      let handle = IOSNativeHandle(hidden)
      self.rustQueue.async {
        defer { handle.close() }
        let result = self.rustAdmission.dispatch(ticket) {
          IOSNativeHandle(vault_round_prepare_hidden(handle.value))
        }
        DispatchQueue.main.async {
          defer { result?.close() }
          if let result {
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordSigningRoundHiddenAcknowledgement(status: result.value.status, outcome: result.value.outcome)
            #endif
            completion(result.value)
          }
          else {
            var failure = VaultRoundPreparedResult(); failure.status = 6
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordSigningRoundHiddenAcknowledgement(status: failure.status, outcome: failure.outcome)
            #endif
            completion(failure)
          }
        }
      }
    },
    review: { [unowned self] prepared, deadline, owner, completion in
      let expected = IOSPreparedRoundSnapshot(
        binding: withUnsafeBytes(of: prepared.review_binding) { Array($0) },
        byteCount: Int(prepared.review_bytes))
      self.vault.withStorageOwner(owner) {
        self.vault.reviewSigningRound(token: prepared.candidate, deadline: deadline,
          completion: completion, prepared: expected)
      }
    },
    commit: { [unowned self] candidate, binding, deadline, owner, completion in
      let ticket = self.rustAdmission.ticket()
      let lifecycle = self.lifecycleGate.ticketIfActive()
      let handle = IOSNativeHandle(candidate)
      self.rustQueue.async {
        defer { handle.close() }
        let result = self.rustAdmission.dispatch(ticket) { () -> IOSNativeHandle<VaultRoundCommitResult> in
          guard let lifecycle, self.lifecycleGate.isCurrent(lifecycle),
                owner.isCurrent, IOSMonotonicClock.now() < deadline else {
            var failure = VaultRoundCommitResult(); failure.status = 6
            return IOSNativeHandle(failure)
          }
          return binding.withUnsafeBufferPointer {
            IOSNativeHandle(vault_round_commit_prepared(handle.value, $0.baseAddress, $0.count))
          }
        }
        DispatchQueue.main.async {
          defer { result?.close() }
          if let result { completion(result.value) }
          else {
            var failure = VaultRoundCommitResult(); failure.status = 6
            completion(failure)
          }
        }
      }
    },
    state: { [unowned self] candidate, deadline, completion in
      let handle = IOSNativeHandle(candidate)
      self.rustQueue.async {
        defer { handle.close() }
        var receipt = self.rustAdmission.withPolicyBarrier { vault_round_prepared_state(handle.value) }
        while receipt.status == 4, IOSMonotonicClock.now() < deadline {
          Thread.sleep(forTimeInterval: min(0.01, max(0, deadline - IOSMonotonicClock.now())))
          receipt = self.rustAdmission.withPolicyBarrier { vault_round_prepared_state(handle.value) }
        }
        let result = IOSNativeHandle(receipt)
        withUnsafeMutableBytes(of: &receipt) { IOSSharedSpendBytes.erase($0) }
        DispatchQueue.main.async { defer { result.close() }; completion(result.value) }
      }
    },
    abort: { [unowned self] candidate, deadline, completion in
      let handle = IOSNativeHandle(candidate)
      self.rustQueue.async {
        defer { handle.close() }
        var result = self.rustAdmission.transition { vault_round_abort_prepared(handle.value) }
        while result.status == 4, IOSMonotonicClock.now() < deadline {
          Thread.sleep(forTimeInterval: min(0.01, max(0, deadline - IOSMonotonicClock.now())))
          result = self.rustAdmission.withPolicyBarrier { vault_round_abort_prepared(handle.value) }
        }
        let reply = result
        DispatchQueue.main.async { completion(reply) }
      }
    },
    retire: { [unowned self] candidate, previous, deadline, completion in
      let handles = ([candidate] + (previous.map { [$0] } ?? [])).map { IOSNativeHandle($0) }
      self.rustQueue.async {
        defer { handles.forEach { $0.close() } }
        var outcome: UInt32 = 0
        for handle in handles {
          var status = self.rustAdmission.transition { vault_round_terminal_cancel(handle.value) }
          while status == 4, IOSMonotonicClock.now() < deadline {
            Thread.sleep(forTimeInterval: min(0.01, max(0, deadline - IOSMonotonicClock.now())))
            status = self.rustAdmission.withPolicyBarrier { vault_round_terminal_cancel(handle.value) }
          }
          if ![UInt32(0), 2, 5].contains(status) { outcome = status; break }
        }
        let status = outcome
        DispatchQueue.main.async { completion(status) }
      }
    }
  )
  private lazy var signingRounds = IOSSigningRoundCoordinator(
    workEffects: privateWorkEffects, retireRoot: { [weak self] root in self?.retireScanRoot(root) },
    foreground: { [unowned self] in
      self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe
    },
    acknowledge: { [unowned self] hidden, completion in
      let ticket = self.rustAdmission.ticket()
      let handle = IOSNativeHandle(hidden)
      self.rustQueue.async {
        let reply = self.rustAdmission.dispatch(ticket) {
          var native = vault_round_acknowledge_hidden(handle.value)
          defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
          return IOSNativeHandle(native)
        }
        handle.close()
        DispatchQueue.main.async {
          if let reply {
            defer { reply.close() }
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordSigningRoundHiddenAcknowledgement(
              status: reply.value.status, outcome: reply.value.outcome)
            #endif
            completion(reply.value)
          }
          else {
            var failure = VaultRoundHiddenAcknowledgeResult()
            failure.status = 6
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordSigningRoundHiddenAcknowledgement(
              status: failure.status, outcome: failure.outcome)
            #endif
            completion(failure)
          }
        }
      }
    },
    review: { [unowned self] token, deadline, owner, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.reviewSigningRound(token: token, deadline: deadline, completion: completion)
      }
    },
    finish: { [unowned self] review, binding, pinDetail, owner, diagnostics, admitted, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.finishSigningRound(
          review: review, binding: binding, pinDisplayDetail: pinDetail,
          admitted: admitted, diagnostics: diagnostics, completion: completion)
      }
    },
    redisplay: { [unowned self] response, deadline, owner, diagnostics, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.redisplaySigningRound(
          response: response, deadline: deadline,
          diagnostics: diagnostics, completion: completion)
      }
    },
    frame: { [unowned self] response, index, metadata, owner, fence, diagnostics, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.signingRoundFrame(response: response, index: index, metadata: metadata,
          fence: fence,
          diagnostics: diagnostics, completion: completion)
      }
    },
    cancelIntake: { [unowned self] scan in
      #if DEBUG
      if let testSigningRoundCancelIntake { return testSigningRoundCancelIntake(scan) }
      #endif
      return self.rustAdmission.transition { vault_round_cancel_intake(scan) }
    },
    drainIntake: { [unowned self] scan, deadline, completion in
      let handle = IOSNativeHandle(scan)
      self.rustQueue.async {
        defer { handle.close() }
        var status = self.rustAdmission.transition { vault_round_cancel_intake(handle.value) }
        while status == 4, IOSMonotonicClock.now() < deadline {
          Thread.sleep(forTimeInterval: min(0.01, max(0, deadline - IOSMonotonicClock.now())))
          status = self.rustAdmission.transition { vault_round_cancel_intake(handle.value) }
        }
        DispatchQueue.main.async { completion(status) }
      }
    },
    concealRequest: { [unowned self] token in
      self.rustAdmission.transition { vault_round_conceal_request(token) }
    },
    terminalCancel: { [unowned self] token in
      self.rustAdmission.transition { vault_round_terminal_cancel(token) }
    },
    clearCamera: { [unowned self] alias in
      self.clearSigningRoundCamera(alias)
    },
    concealDisplay: { [unowned self] displayId in
      _ = self.qrPresentation?.end(id: displayId)
      if self.responseDisplayId == displayId { self.responseDisplayId = nil }
    },
    endKeepAwake: { [unowned self] id in _ = self.requestKeepAwake.end(id: id) },
    event: { [unowned self] event in
      self.handleSigningRoundEvent(event)
    }, preparedHandoff: preparedRoundHandoff
  )
  private var addressWork: IOSPrivateWork = IOSRustPrivateWork(kind: VAULT_WORK_ADDRESS_SCAN)
  private lazy var addressScans = IOSVaultAddressScan(coordinator: vault,
    foreground: { [unowned self] in self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe },
    cameraOccupied: { [unowned self] in self.cameraAdmissions.hasOwner },
    beginNative: { [unowned self] in self.rustAdmission.transition { vault_address_scan_begin() } },
    registerCamera: { [unowned self] handle in self.rustAdmission.transition { self.cameraAdmissions.beginScan(handle, purpose: .receiveAddress) } },
    clearCamera: { [unowned self] handle in
      let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }; close?()
    },
    cancelNative: { [unowned self] handle in self.rustAdmission.transition { vault_native_cancel_handle(handle) } },
    revoke: { [unowned self] id in
      self.channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "addressScan", "id": id])
    },
    protect: { NotificationCenter.default.post(name: NativeBridge.accountDisplayRevoked, object: nil) },
    work: addressWork, workEffects: privateWorkEffects)
  private let scanPreviewPresentation = IOSScanPreviewPresentation()

  private lazy var unifiedScans: IOSUnifiedScanCoordinator = IOSUnifiedScanCoordinator(
    workEffects: privateWorkEffects, retireRoot: { [weak self] root in self?.retireScanRoot(root) },
    storageGate: storageGate,
    beginNative: { [unowned self] in
      self.rustAdmission.transition { vault_unified_scan_begin() }
    },
    adoptAddressNative: { [unowned self] token, frame, completion in
      let ticket = self.rustAdmission.ticket()
      self.rustQueue.async {
        let value = self.rustAdmission.dispatch(ticket) {
          frame.withBytes {
            vault_unified_scan_adopt_address(token, $0.baseAddress, $0.count)
          }
        } ?? nil
        DispatchQueue.main.async { completion(value ?? nil) }
      }
    },
    adoptRoundNative: { [unowned self] token, frame, completion in
      let ticket = self.rustAdmission.ticket()
      self.rustQueue.async {
        let value = self.rustAdmission.dispatch(ticket) {
          frame.withBytes {
            vault_unified_scan_adopt_round(token, $0.baseAddress, $0.count)
          }
        } ?? nil
        DispatchQueue.main.async {
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordUnifiedNativeAdoptionForE2E(token: token, result: value ?? nil)
          #endif
          completion(value ?? nil)
        }
      }
    },
    prepareRoundHandle: { [unowned self] in
      self.signingRounds.prepareUnifiedHandle()
    },
    cancelNeutral: { [unowned self] token in
      self.rustAdmission.transition { vault_native_cancel_handle(token) }
    },
    classifyAddress: { [unowned self] bytes in
      var owned = bytes
      defer { owned.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      return self.rustAdmission.transition {
        owned.withUnsafeBufferPointer {
          IOSAddressClassification.classify($0)
        }
      } ?? nil
    },
    selectedNetwork: { IOSVaultNetwork.selected },
    registerCamera: { [unowned self] handle in
      self.rustAdmission.transition {
        self.cameraAdmissions.beginScan(handle, purpose: .unified)
      }
    },
    clearCamera: { [unowned self] handle in
      let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }
      close?()
    },
    closeCamera: { [unowned self] admission, completion in
      self.closeUnifiedCamera(admission, completion: completion)
    },
    transferCamera: { [unowned self] admission, selected in
      self.cameraAdmissions.transfer(
        admission, to: selected, purpose: .requestReview) != nil
    },
    captureRegistry: captureCleanupRegistry,
    releaseCaptureRoot: { [unowned self] record in
      self.cameraAdmissions.releaseCapture(record.identity)
    },
    adoptAddress: { [unowned self] id, native, root, frame, stopped, network, bindCapture in
      self.addressScans.adoptUnified(
        id: id, native: native,
        storageOwner: root, candidate: frame, stopped: stopped, network: network,
        bindCapture: bindCapture)
    },
    adoptRound: { [unowned self] id, native, root, selectedHandle, stopped in
      let adopted = self.signingRounds.adoptUnified(
        id: id, result: native,
        storageOwner: root, selectedHandle: selectedHandle, stopped: stopped,
        registerCamera: { alias in
          self.rustAdmission.transition {
            self.cameraAdmissions.beginScan(alias, purpose: .requestReview)
          }
        },
        cameraStoppedNative: { token in
          self.rustAdmission.transition { vault_round_camera_stopped(token) }
        })
      guard case .success(let selected) = adopted else {
        return adopted.map { ($0.session, $0.requestState) }
      }
      guard self.signingRounds.activateKeepAwake(
        id: id, begin: { self.requestKeepAwake.begin(id: $0) }) else {
        self.signingRounds.terminate(id: id) { _ in }
        return .failure(.busy)
      }
      return .success((selected.session, selected.requestState))
    },
    cancelSelected: { [unowned self] selection, id, handle, userCancelled, completion in
      switch selection {
      case .address:
        _ = self.addressScans.cancel(id: id, userCancelled: userCancelled)
        self.addressScans.acknowledgeHidden(id: id) { result in
          completion(result.map { _ in () })
        }
      case .request:
        self.signingRounds.terminate(id: id) { result in
          completion(result.map { _ in () })
        }
      }
    },
    selectedStateChanged: { [unowned self] value in
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      if IOSFirstScanProbe.enabled, let revision = value["revision"] as? Int64 {
        IOSFirstScanProbe.record("selectedScanStateChanged", ["revision": revision])
      }
      #endif
      self.channel?.invokeMethod("selectedScanStateChanged", arguments: value)
    },
    event: { [unowned self] value in
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSAppE2E.recordUnifiedEventForE2E(value)
      #endif
      self.channel?.invokeMethod("unifiedScanEvent", arguments: value)
    },
    keepAwake: { [unowned self] id, visible in
      let owner = "scan:\(id)"
      if visible { _ = self.idlePreferences.begin(owner: owner) }
      else { _ = self.idlePreferences.end(owner: owner) }
    })
  private func handleSigningRoundEvent(_ event: [String: Any]) {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if IOSAppE2E.isSourcePartBoundaryEnabled {
      IOSAppE2E.recordSharedSpendEvent(event)
    }
    #endif
    let id = event["id"] as? String
    unifiedScans.observeSelectedEvent(event) {
      id.map(self.unifiedScans.selectedCaptureClosed(id:)) == true
    }
    channel?.invokeMethod("sharedSpendEvent", arguments: event)
  }
  var hasPhrasePresentation: Bool { phrasePresenter != nil }
  var hasPrivateAccountDisplay: Bool { accountDisplayId != nil || accountCleanup.isBusy }
  var hasAccountReveal: Bool { accountRevealId != nil || accountDisplayId != nil || accountCleanup.isBusy }
  var hasPrivatePresentation: Bool { credentialOperations.hasPrivateWork || walletPasscodeChange != nil || setupFlow?.isTerminal == false || biometricSettings != nil || scanPreviewPresentation.hasWork || phraseAdmission.unavailable || passphraseAdmission.unavailable || hasAccountReveal || signingRounds.hasPrivatePresentation || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasPrivatePresentation }
  var hasRecoveryInput: Bool { recoveryPresenter?.restoreInputActive == true }
  /// Bound by the scene; owners with their own screenshot observers consult it
  /// so a confirmed shield keeps their flow.
  var screenshotShieldConfirmed: () -> Bool = { false }
  func recoveryInputScreenshotTaken() {
    guard hasRecoveryInput else { return }
    privacyCover.require(republish: true)
    if let setupFlow, !setupFlow.isTerminal { setupFlow.interrupt(.screenshotTaken) }
    else { recoveryPresenter?.interrupt() }
  }
  /// Informational only: the current flow, cover and owners are unchanged.
  func screenshotBlocked() {
    precondition(Thread.isMainThread)
    #if DEBUG
    testScreenshotBlocked?()
    #endif
    channel?.invokeMethod("screenshotBlocked", arguments: ["version": 1])
  }
  var requiresPrivacyCover: Bool {
    privacyCover.requiresCover || blocksPrivacyCoverRemoval
  }
  private var blocksPrivacyCoverRemoval: Bool {
    let guidance = privacyCover.isPublicGuidance
    return !protectedDataAvailable || wordDisplayCleanupFault ||
      (!guidance && (autoLock.requiresCover || multiWalletCleanupFault || sessionLifecycleFenceQueued || sessionLockPending ||
        recoveryAdmission.hasFault || phraseAdmission.hasFault || passphraseAdmission.hasFault || vault.hasCleanupFault)) ||
      biometricSettings?.requiresPrivacyCover == true ||
      // An admitted account display is private content, not pending cleanup.
      // hasAccountReveal retains lifecycle/capture revocation for that content.
      scanPreviewPresentation.requiresPrivacyCover || accountCleanup.isBusy || signingRounds.requiresPrivacyCover ||
      addressScans.requiresPrivacyCover || unifiedScans.requiresPrivacyCover
  }
  /// Raw OS observations only. Deferred inventory is not a native decision
  /// about the selected/viewing identity or an outstanding Rust Lock.
  private var privacyNativeFacts: UInt32 {
    var facts: UInt32 = 0
    if lifecycleGate.foregroundActive, protectedDataAvailable,
       privacyWindow != nil, accountDisplayIsSafe { facts |= 4 }
    if wordDisplayBorrow?.isOpen == true || setupFlow?.quizDisplayActive == true { facts |= 16 }
    if wordDisplayCleanupFault || multiWalletCleanupFault || recoveryAdmission.hasFault ||
       phraseAdmission.hasFault || passphraseAdmission.hasFault || vault.hasCleanupFault { facts |= 32 }
    guard protectedDataAvailable, privacyWindow != nil, !custodyUnavailable,
          credentialOperations.operationID == nil, walletPasscodeChange == nil,
          setupFlow?.isTerminal != false, !recoveryAdmission.unavailable,
          !phraseAdmission.unavailable, !passphraseAdmission.unavailable,
          !hasAccountReveal, !signingRounds.hasOwner else { return facts }
    let observation: IOSVaultStorageGate.Observation
    do { observation = try storageGate.acquireObservation() }
    catch IOSVaultFailure.busy { return facts }
    catch { return facts | 3 }
    defer { observation.close() }
    switch inspectVaultInventory() {
    case .empty: return facts | 1
    case .locked: return facts | 2
    default: return facts | 3
    }
  }
  private var sessionNativeCleanupFault: Bool {
    wordDisplayCleanupFault || multiWalletCleanupFault || storageGate.hasCleanupFault ||
      recoveryAdmission.hasFault || phraseAdmission.hasFault || passphraseAdmission.hasFault ||
      vault.hasCleanupFault || signingRounds.hasCleanupFault || addressScans.hasCleanupFault ||
      unifiedScans.hasCleanupFault
  }

  // Transport failure is terminal for this bridge, not a session revision.
  private var sessionDeliveryFailed = false
  private func sessionDeliveryDidFail() {
    precondition(Thread.isMainThread)
    guard !sessionDeliveryFailed else { return }
    sessionDeliveryFailed = true
    recoveryAdmission.latchFault()
    // Use the existing unknown-outcome retirement and immediate-lock effects.
    // The latch precedes effects: revocation can publish another event.
    resetSensitiveState()
  }

  @discardableResult
  private func publishSessionState() -> Bool {
    precondition(Thread.isMainThread)
    guard !sessionDeliveryFailed else { return false }
    guard let fields = sessionSnapshot.fields(nativeFault: sessionNativeCleanupFault),
          let channel = credentialChannel else {
      sessionDeliveryDidFail(); return false
    }
    let sent = channel.invoke("sessionState", fields: fields) { [weak self, weak channel] data in
      // A detached engine's late callback cannot retire its successor.
      guard let self, let channel, self.credentialChannel === channel else { return }
      // Before privacyAttach, a missing receiver is known bootstrap absence.
      if data == nil && channel.peerAttached { self.sessionDeliveryDidFail() }
    }
    if !sent { sessionDeliveryDidFail() }
    return sent && !sessionDeliveryFailed
  }

  private func contextError(_ failure: IOSSessionSnapshot.Failure, completion: Bool) -> FlutterError {
    let fields = sessionSnapshot.fields(nativeFault: sessionNativeCleanupFault)
    let storage: Bool
    if case .storage = failure { storage = true }
    else { storage = fields == nil || fields?["fault"] as? String == "storage" }
    return Self.flutterError(code: storage ? "vault_storage" :
      (completion ? "vault_context_changed" : "vault_cancelled"), message: "Wallet context changed.")
  }
  var walletLockFailureRequiresGuidance: Bool {
    precondition(Thread.isMainThread)
    return sessionLockPending && sessionLockFailed
  }
  static let accountDisplayClosed = Notification.Name("com.keplr.vizor.vault.accountDisplayClosed")
  static let accountDisplayRevoked = Notification.Name("com.keplr.vizor.vault.accountDisplayRevoked")
  private var custodyUnavailable: Bool {
    sessionLifecycleFenceQueued || sessionLockPending || multiWalletCleanupFault || scanPreviewPresentation.hasWork || vault.isBusy || vault.hasCleanupFault || storageGate.removalPending || cameraPermission.isPending ||
      recoveryAdmission.unavailable || phraseAdmission.unavailable || passphraseAdmission.unavailable || hasAccountReveal ||
      signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault
  }
  private enum VaultObservationAvailability {
    case fault
    case busy
    case inactive
    case ready(IOSLifecycleGate.Ticket)
  }
  private var vaultObservationAvailability: VaultObservationAvailability {
    if multiWalletCleanupFault || vault.hasCleanupFault || recoveryAdmission.hasFault || phraseAdmission.hasFault ||
       passphraseAdmission.hasFault || signingRounds.hasCleanupFault ||
       addressScans.hasCleanupFault || unifiedScans.hasCleanupFault {
      return .fault
    }
    if custodyUnavailable { return .busy }
    guard let ticket = lifecycleGate.ticketIfActive() else { return .inactive }
    return .ready(ticket)
  }
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  private var fixtureNetworkChannel: FlutterMethodChannel?
  func activateFixtureNetwork(_ target: Int, complete: @escaping (Bool) -> Void) {
    guard let fixtureNetworkChannel else { complete(false); return }
    fixtureNetworkChannel.invokeMethod("activate", arguments: target) { reply in
      complete(reply as? Int == target)
    }
  }
  #endif
  private var channel: FlutterMethodChannel?
  private lazy var securityLogObserver = IOSWalletSecurityLogObserver(bridge: self)
  private var securityLogForegroundObserver: NSObjectProtocol?
  private lazy var connectionPath = IOSConnectionPathMonitor { [unowned self] snapshot in
    self.channel?.invokeMethod("connectionPathChanged", arguments: snapshot)
  }
  private var recoveryPresentationSource: () -> UIViewController? = { nil }

  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  /// Direct, read-only diagnostics for excluded Simulator evidence. This is
  /// deliberately absent from Flutter transport and every production build.
  func appE2ERuntimeSnapshot() -> IOSAppE2ERuntimeSnapshot {
    precondition(Thread.isMainThread)
    return IOSAppE2ERuntimeSnapshot(
      canonicalSigningOwner: signingRounds.hasOwner,
      unifiedOwner: unifiedScans.hasOwner,
      addressOwner: addressScans.hasOwner,
      unifiedPassive: unifiedScans.ownsSelected(.request) || unifiedScans.ownsSelected(.address),
      sharedOwner: false,
      sharedPhase: nil,
      responseLeaseRetained: false,
      framesRetained: false,
      cleanupFault: false,
      cameraOwner: cameraAdmissions.hasOwner,
      vaultBusy: vault.isBusy,
      storageOwner: storageGate.hasForeignOwner(nil),
      storageCleanupFault: storageGate.hasCleanupFault,
      canonicalCleanupFault: signingRounds.hasCleanupFault,
      unifiedCleanupFault: unifiedScans.hasCleanupFault)
  }

  func appE2ERetainsSigningRoundResponse(nativeOperationId: String) -> Bool {
    precondition(Thread.isMainThread)
    return signingRounds.e2eRetainsResponse(
      nativeOperationId: nativeOperationId)
  }

  #endif

  private init() {
    let admission = IOSRustAdmission()
    rustAdmission = admission
    vault = IOSVaultCoordinator(admission: admission)
    multiWallet = IOSMultiWalletStore()
    installAutoLockProtection()
  }

  deinit {
    if let sessionLockTask { _ = sessionTransitions.call(.abandon, ticket: sessionLockTask) }
    if let protectedDataObserver { NotificationCenter.default.removeObserver(protectedDataObserver) }
    if let protectedDataAvailableObserver { NotificationCenter.default.removeObserver(protectedDataAvailableObserver) }
    if let wordCoverObserver { NotificationCenter.default.removeObserver(wordCoverObserver) }
  }

  private func installAutoLockProtection() {
    _ = autoLock; _ = lifecycleGate
    wordCoverObserver = NotificationCenter.default.addObserver(
      forName: IOSScanPreviewHost.privacyCoverInstalled, object: nil, queue: .main) { [weak self] note in
        guard let self, let window = note.object as? UIWindow,
              self.recoveryPresentationSource()?.viewIfLoaded?.window === window,
              self.wordDisplayBorrow?.isOpen == true || self.setupFlow?.quizDisplayActive == true else { return }
        self.privacyCover.observeInstalledCover()
        let retained = self.setupFlow?.displaySuspended == true && self.setupFlow?.isTerminal == false &&
          self.protectedDataAvailable && self.accountDisplayIsSafe
        self.interruptWordDisplay(self.wordCoverReason ?? (retained ? "suspended" : "interrupted"))
      }
    protectedDataObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
      object: nil, queue: .main) { [weak self] _ in
        self?.installCredentialCover()
        self?.autoLock.lockImmediately()
      }
    protectedDataAvailableObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.protectedDataDidBecomeAvailableNotification,
      object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        // Foreground can arrive before protected data. Report the now-safe OS
        // fact again so Rust can reopen admission without another scene cycle.
        if self.lifecycleGate.foregroundActive {
          self.autoLock.didBecomeActive()
          self.privateWorkEffects.applyRetirements()
        }
        self.resumeCustodyIfReady()
      }
  }

  #if DEBUG
  func testRegisterSigningRoundHiddenResult(_ value: [String: Any]) {
    registerSigningRoundHiddenResult(value)
  }

  func testInstallWalletAttempt(
    _ flow: IOSWalletPINAttemptFlow,
    kind: IOSWalletAttemptKind,
    requestId: String
  ) {
    precondition(Thread.isMainThread)
    precondition(walletAttempt == nil && walletPasscodeChange == nil)
    walletAttempt = flow
    walletAttemptKind = kind
    walletAttemptRequestId = requestId
  }

  func testInstallWalletPasscodeChange(
    _ flow: IOSWalletPasscodeChangeFlow,
    requestId: String
  ) {
    precondition(Thread.isMainThread)
    precondition(walletAttempt == nil && walletPasscodeChange == nil)
    walletPasscodeChange = flow
    walletPasscodeChangeRequestId = requestId
  }

  func testLockMultiWalletForRecoveryEntry() throws {
    try lockMultiWalletForRecoveryEntry()
  }

  func testUpdateSelectedWalletPresentation(
    name: String?,
    avatar: UInt8?,
    completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
  ) {
    do {
      updateSelectedWalletPresentation(
        name: name, avatar: avatar,
        expectedSession: try multiWallet.selectionSession(), completion: completion)
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage))
    }
  }

  var testRecoveryAdmissionHasFault: Bool { recoveryAdmission.hasFault }
  var testRecoveryAdmissionIsBusy: Bool { recoveryAdmission.isBusy }
  var testRecoveryOwner: IOSRecoveryOwner? { recoveryPresenter }

  func testBeginRestoredMultiWalletRecovery(
    token: @escaping () -> VaultNativeToken,
    presentPIN: @escaping IOSMultiWalletRecoveryCommitter.PINPresenter,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Bool {
    precondition(Thread.isMainThread)
    precondition(testRecoveryCommitter == nil)
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return false }
    if let failure = recoveryAdmission.reserve() {
      root.close(); completion(.failure(failure)); return false
    }
    let committer = IOSMultiWalletRecoveryCommitter(
      store: multiWallet, storageOwner: root, worker: rustQueue,
      presentPIN: presentPIN)
    testRecoveryCommitter = committer
    let finish: (Result<Void, IOSVaultFailure>) -> Void = { [weak self] result in
      guard let self else {
        root.abandon(); completion(.failure(.storage)); return
      }
      self.testRecoveryCommitter = nil
      self.recoveryAdmission.finish(result)
      if case .failure(.storage) = result { root.block() }
      completion(result)
      root.close()
    }
    committer.beginSetup { result in
      if case .failure = result { finish(result); return }
      _ = committer.completeRestoredDraft(
        token: token(), deadline: IOSMonotonicClock.now() + 30,
        completion: finish)
    }
    return true
  }

  var testMultiWalletBackgroundLockIsPending: Bool {
    precondition(Thread.isMainThread)
    return sessionLockPending
  }

  var testMultiWalletBackgroundLockHasCleanupFault: Bool {
    precondition(Thread.isMainThread)
    return multiWalletCleanupFault
  }

  private var testPresentationSafe: (() -> Bool)?
  private var testCameraAuthorized: (() -> Bool)?
  private var testInventory: (() -> IOSVaultInventory)?
  private var testInventoryObservation: (() -> IOSVaultInventoryObservation)?
  private var testCapacityReached: (() throws -> Bool)?
  private var testSelectedWalletReady: (() -> Bool)?
  private var testCapabilities: (() -> [String: Any])?
  private var testBeforeGenericDispatch: (() -> Void)?
  private var testGenericResult: ((Data?) -> Data?)?
  private var testGenericReset: (() -> Bool)?
  private var testSigningRoundCancelIntake: ((VaultNativeToken) -> UInt32)?
  var testMultiWalletBackgroundLock: (() throws -> Void)?
  var testMultiWalletBackgroundLockDidFinish: (() -> Void)?
  var testExplicitLockDeadlineCreated: ((DispatchWorkItem) -> Void)?
  var testBeforeLifecycleLockFence: (() -> Void)?
  var testSessionLockDidClaim: ((UInt64) -> Void)?
  var testSessionLockDidStep: ((VaultSessionTransitionResult) -> Void)?
  var testDeferSessionLockStep: ((@escaping () -> Void) -> Void)?
  var testLifecycleLockDidFence: (() -> Void)?
  func testRequestLifecycleLock() { lockMultiWalletAfterBackground() }
  var testPreparedSigningRoundHandoff: IOSSigningRoundCoordinator.PreparedHandoff { preparedRoundHandoff }
  func testReleaseTerminalSetupFlow() -> Bool {
    precondition(Thread.isMainThread)
    guard setupFlow?.isTerminal != false else { return false }
    setupFlow = nil
    return true
  }
  var testEntrySelectionSession: (() throws -> IOSWalletSelectionSession)?

  var testPrepareSetupBiometricEnrollment: ((
    @escaping () -> Bool,
    @escaping (Result<IOSVaultBiometrics.PendingEnrollment, IOSVaultFailure>) -> Void
  ) -> Void)?
  var testSetupBiometricPresentation: IOSVaultBiometrics.Presentation?
  var testBeforeWalletAdditionTransfer: (() -> Void)?
  var testAfterWalletAdditionTransfer: (() -> Void)?
  var testUnifiedSelectedCleanupObserver: ((IOSUnifiedScanCommand.Selection, String, Bool) -> Void)?
  var testProtectedDataAvailable: (() -> Bool)?
  var testAllScenesBackground: (() -> Bool)?
  var testPasscodeChangeNow: (() -> TimeInterval)?
  var testPasscodeChangeSchedule: IOSWalletPasscodeChangeFlow.Schedule?
  var testBeginBackgroundTask: ((@escaping () -> Void) -> UIBackgroundTaskIdentifier)?
  var testEndBackgroundTask: ((UIBackgroundTaskIdentifier) -> Void)?
  var testAutoLockStore: IOSVaultPresentationStore?
  init(testPrivateWorkEffects: IOSPrivateWorkEffects? = nil, testVault: IOSVaultCoordinator, admission: IOSRustAdmission,
       testPresentationSafe: (() -> Bool)? = nil, testCameraAuthorized: (() -> Bool)? = nil,
       testInventory: (() -> IOSVaultInventory)? = nil, testCapabilities: (() -> [String: Any])? = nil,
       testInventoryObservation: (() -> IOSVaultInventoryObservation)? = nil,
       testCapacityReached: (() throws -> Bool)? = nil,
       testSelectedWalletReady: (() -> Bool)? = nil,
       testBeforeGenericDispatch: (() -> Void)? = nil, testGenericResult: ((Data?) -> Data?)? = nil,
       testGenericReset: (() -> Bool)? = nil,
       testSigningRoundCancelIntake: ((VaultNativeToken) -> UInt32)? = nil,
       testSigningRounds: IOSSigningRoundCoordinator? = nil, testAddressWork: IOSPrivateWork? = nil,
       testSessionSnapshot: IOSSessionSnapshot? = nil,
       testMultiWallet: IOSMultiWalletStore = IOSMultiWalletStore()) {
    vault = testVault
    if let testPrivateWorkEffects { privateWorkEffects = testPrivateWorkEffects }
    multiWallet = testMultiWallet
    rustAdmission = admission
    self.testPresentationSafe = testPresentationSafe
    self.testCameraAuthorized = testCameraAuthorized
    self.testInventory = testInventory
    self.testInventoryObservation = testInventoryObservation
    self.testCapacityReached = testCapacityReached
    self.testSelectedWalletReady = testSelectedWalletReady
    self.testCapabilities = testCapabilities
    self.testBeforeGenericDispatch = testBeforeGenericDispatch
    self.testGenericResult = testGenericResult
    self.testGenericReset = testGenericReset
    self.testSigningRoundCancelIntake = testSigningRoundCancelIntake
    if let testSigningRounds { signingRounds = testSigningRounds }
    if let testAddressWork { addressWork = testAddressWork }
    if let testSessionSnapshot { sessionSnapshot = testSessionSnapshot }
    installAutoLockProtection()
  }
  #endif

  private func completeUnifiedSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String,
    completion: @escaping (Bool) -> Void
  ) {
    let hasUnifiedCleanup = unifiedScans.hasSelectedCleanup(selection, id: id)
    unifiedScans.beginSelectedCleanup(selection, id: id)
    scanPreviewPresentation.clearAndDrain(id: id) {
      guard hasUnifiedCleanup else { completion(true); return }
      self.unifiedScans.finishSelectedCaptureCleanup(selection, id: id) { closed in
        #if DEBUG
        self.testUnifiedSelectedCleanupObserver?(selection, id, closed)
        #endif
        completion(closed)
      }
    }
  }

  private func clearSigningRoundCamera(_ alias: String) {
    let selected = unifiedScans.ownsSelectedCapture(handle: alias)
    let close = rustAdmission.transition {
      IOSUnifiedSelectedCameraAdmission.clear(
        alias, ownsSelectedCapture: selected, registry: cameraAdmissions)
    }
    close?()
  }

  private func inspectVaultInventory() -> IOSVaultInventory {
    inspectVaultObservation().state
  }

  private func inspectVaultObservation() -> IOSVaultInventoryObservation {
    #if DEBUG
    if let testInventoryObservation { return testInventoryObservation() }
    if let testInventory { return IOSVaultInventoryObservation(testInventory()) }
    #endif
    return multiWallet.observation()
  }

  private enum SelectedWalletReadiness {
    case absent, selectedWithoutViewing, ready
  }

  private func selectedWalletReadiness() -> SelectedWalletReadiness {
    let hasSelection: Bool
    #if DEBUG
    if let testSelectedWalletReady {
      hasSelection = testSelectedWalletReady()
    } else {
      do {
        let binding = try multiWallet.selectedBinding()
        _ = try multiWallet.selectedPresentation()
        hasSelection = binding.withBytes { $0.count == 32 && $0.contains(where: { $0 != 0 }) }
      } catch {
        hasSelection = false
      }
    }
    #else
    do {
      let binding = try multiWallet.selectedBinding()
      _ = try multiWallet.selectedPresentation()
      hasSelection = binding.withBytes { $0.count == 32 && $0.contains(where: { $0 != 0 }) }
    } catch {
      hasSelection = false
    }
    #endif
    guard hasSelection else { return .absent }
    return vault.passphraseContextKind() == .unavailable
      ? .selectedWithoutViewing : .ready
  }

  private func lockMultiWalletForRecoveryEntry() throws {
    try multiWallet.lock()
  }

  private enum RecoveryEntryAuthorization {
    case emptyStore
    case claimedAddition(Data)
    var additionAttempt: Data? {
      if case .claimedAddition(let attempt) = self { return attempt }
      return nil
    }
  }

  private func authorizeRecoveryEntry(
    inventory: IOSVaultInventory
  ) throws -> RecoveryEntryAuthorization {
    switch inventory {
    case .empty:
      try lockMultiWalletForRecoveryEntry()
      return .emptyStore
    case .locked:
      return .claimedAddition(try multiWallet.claimAdditionRecovery())
    default:
      throw IOSVaultFailure.unavailable
    }
  }

  private var cameraAuthorizationStatus: AVAuthorizationStatus {
    #if DEBUG
    if let testCameraAuthorized { return testCameraAuthorized() ? .authorized : .denied }
    #endif
    return AVCaptureDevice.authorizationStatus(for: .video)
  }
  private var cameraAuthorized: Bool { cameraAuthorizationStatus == .authorized }

  private func prepareRecovery(mode: IOSRecoverySession.Mode, from presenter: UIViewController,
                       storageOwner suppliedOwner: IOSVaultStorageGate.Owner? = nil,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
    -> (IOSRecoveryOwner, IOSMultiWalletRecoveryCommitter)? {
    precondition(Thread.isMainThread)
    let root: IOSVaultStorageGate.Owner
    do {
      if let suppliedOwner {
        guard suppliedOwner.belongs(to: storageGate), suppliedOwner.isCurrent else { throw IOSVaultFailure.cancelled }
        root = suppliedOwner
      } else { root = try storageGate.reserveOwner() }
    } catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return nil }
    var presentedOwner = false
    defer { if !presentedOwner { root.close() } }
    guard lifecycleGate.ticketIfActive() != nil else { completion(.failure(.inactive)); return nil }
    guard !vault.hasCleanupFault else { completion(.failure(.storage)); return nil }
    guard !custodyUnavailable, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil, !presenter.isBeingDismissed, !presenter.isBeingPresented
    else { completion(.failure(.busy)); return nil }
    if let failure = recoveryAdmission.reserve() { completion(.failure(failure)); return nil }
    let entryAuthorization: RecoveryEntryAuthorization
    do {
      entryAuthorization = try authorizeRecoveryEntry(inventory: inspectVaultInventory())
    } catch {
      recoveryAdmission.finish(.failure((error as? IOSVaultFailure) ?? .storage))
      completion(.failure((error as? IOSVaultFailure) ?? .storage))
      return nil
    }
    cameraAdmissions.invalidate()?()
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return root.isCurrent && IOSNativeOwner.reset()
    }
    guard cleared else {
      root.block()
      recoveryAdmission.finish(.failure(.storage)); completion(.failure(.storage)); return nil
    }
    let ownerTicket = rustAdmission.ticket()
    let directNative = IOSDirectRecoveryNative { [rustAdmission] in
      rustAdmission.dispatch(ownerTicket) { root.isCurrent && IOSNativeOwner.reset() } ?? false
    }
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let native: IOSRecoveryNative = IOSAppE2E.recoveryNative(directNative)
    #else
    let native: IOSRecoveryNative = directNative
    #endif
    weak var presented: IOSRecoveryOwner?
    let concreteCommitter = IOSMultiWalletRecoveryCommitter(
      store: multiWallet, storageOwner: root, worker: rustQueue,
      preserveLockedAddition: entryAuthorization.additionAttempt != nil,
      presentPIN: { purpose, feedback, method, completion in
        guard let recovery = presented, recovery.isCurrent, root.isCurrent,
              presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
              !presenter.isBeingDismissed, !presenter.isBeingPresented else {
          throw IOSVaultFailure.inactive
        }
        let controller = IOSCredentialPrompt(
          purpose: purpose, feedback: feedback,
          credentialMethod: method, completion: completion)
        try self.requestCredential(controller, from: presenter, current: { root.isCurrent && recovery.isCurrent })
        return controller
      })
    #if DEBUG
    concreteCommitter.testPrepareBiometricEnrollment = testPrepareSetupBiometricEnrollment
    #endif
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let committer: IOSRecoveryCommitter = IOSAppE2E.recoveryCommitter(concreteCommitter)
    #else
    let committer: IOSRecoveryCommitter = concreteCommitter
    #endif
    let controller = IOSRecoveryOwner(workEffects: privateWorkEffects, mode: mode, native: native,
      committer: committer,
      screenshotShielded: { [weak self] in self?.screenshotShieldConfirmed() == true },
      safe: { [weak self, weak presenter] in
        guard let self, let presenter else { return false }
        return root.isCurrent && self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe &&
          presenter.viewIfLoaded?.window != nil && presenter.presentedViewController == nil &&
          !presenter.isBeingPresented && !presenter.isBeingDismissed
      },
      cleanupFailure: { [recoveryAdmission] in root.block(); recoveryAdmission.latchFault() }) { [weak self] result in
        guard let self else { root.abandon(); completion(.failure(.storage)); return }
        let finish: (Result<Void, IOSVaultFailure>) -> Void = { settled in
          if self.recoveryPresenter === presented { self.recoveryPresenter = nil }
          self.recoveryAdmission.finish(settled)
          if case .failure(.storage) = settled { root.block() }
          root.close()
          completion(settled)
        }
        guard case .claimedAddition(let attempt) = entryAuthorization,
              case .failure = result else {
          finish(result); return
        }
        // Settle the exact claimed permission before releasing its storage
        // owner. A stale cleanup cannot reach a successor owner.
        let mayRetry = self.setupFlow?.cancellationAllowsAdditionRetry == true
        self.rustQueue.async {
          let revoked: Result<Void, IOSVaultFailure>
          do {
            if case .failure(.cancelled) = result,
               root.isCurrent, self.lifecycleGate.ticketIfActive() != nil,
               mayRetry {
              try self.multiWallet.renewAdditionRecovery(attempt)
            } else { try self.multiWallet.lockUntilSettled() }
            revoked = result
          } catch {
            try? self.multiWallet.lockUntilSettled()
            revoked = .failure(.storage)
          }
          DispatchQueue.main.async { finish(revoked) }
        }
      }
    presented = controller
    recoveryPresenter = controller
    presentedOwner = true
    return (controller, concreteCommitter)
  }

  private func handleRecoveryInput(_ method: String,
      fields: [String: IOSCredentialWirePacket.Value], packet: IOSCredentialWirePacket,
      engine: FlutterBinaryMessenger, reply: @escaping (Any?) -> Void) {
    let keys: Set<String> = ["version", "id", "generation", "revision", "operation"]
    let submit = method == "recoveryInput.submit"
    guard ["recoveryInput.begin", "recoveryInput.submit", "recoveryInput.cancel"].contains(method),
          Set(fields.keys) == (submit ? keys.union(["token", "indices"]) : keys),
          case .integer(1)? = fields["version"],
          let id = packet.string(fields["id"], maximum: 64), IOSCredentialOperationOwner.validID(id),
          let operation = packet.string(fields["operation"], maximum: 64), IOSCredentialOperationOwner.validID(operation),
          case .integer(let generation)? = fields["generation"], generation > 0,
          case .integer(let revision)? = fields["revision"], revision > 0 else {
      reply(nil); return
    }
    func response(_ status: String, _ extra: [String: Any] = [:]) -> [String: Any] {
      ["version": 1, "id": id, "generation": generation, "revision": revision,
       "operation": operation, "status": status].merging(extra) { _, new in new }
    }
    func failure(_ error: IOSVaultFailure) {
      let code = [IOSVaultFailure.busy, .inactive, .cancelled, .expired, .denied, .unavailable].contains(error)
        ? error.channelCode : "vault_storage"
      reply(response("failed", ["code": code]))
    }
    guard let parent = setupFlow, let owner = recoveryPresenter,
          parent.id == id, parent.generation == generation else {
      if method == "recoveryInput.cancel" { reply(response("absent")) }
      else { failure(.cancelled) }
      return
    }
    guard credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == ObjectIdentifier(engine as AnyObject),
          !parent.isTerminal, parent.snapshot["phase"] as? String == "restoreInput",
          parent.revision == revision else { failure(.cancelled); return }
    if method == "recoveryInput.cancel" {
      do { reply(response(try owner.cancelInput(operation) ? "closed" : "absent")) }
      catch { failure((error as? IOSVaultFailure) ?? .storage) }
      return
    }
    guard !recoveryAdmission.hasFault, !vault.hasCleanupFault else { failure(.storage); return }
    guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe,
          !privacyCover.requiresCover else { failure(.inactive); return }
    do {
      if method == "recoveryInput.begin" {
        let token = try owner.beginInput(operation)
        defer { token.erase() }
        reply(response("input", ["token": FlutterStandardTypedData(bytes: token.transportCopy())]))
      } else {
        let outcome: Result<Bool, IOSVaultFailure>? = packet.withInput(fields["token"]) { token in
          packet.withInput(fields["indices"]) { indices in
            guard token.count == 32, indices.count == 48,
                  stride(from: 0, to: indices.count, by: 2).allSatisfy({ indices[$0] < 8 }) else { return nil }
            do { return .success(try owner.submitInput(operation, token: token, indices: indices)) }
            catch { return .failure((error as? IOSVaultFailure) ?? .storage) }
          }
        }
        guard let outcome else { failure(.storage); return }
        reply(response(try outcome.get() ? "accepted" : "invalidWords"))
      }
    } catch { failure((error as? IOSVaultFailure) ?? .storage) }
  }

  private func setupCapability() -> IOSVaultBiometrics.SetupCapability {
    #if DEBUG
    if let presentation = testSetupBiometricPresentation {
      return .init(presentation: presentation, availability: .available)
    }
    #endif
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if ProcessInfo.processInfo.arguments.contains("--vault-setup-biometrics-available-e2e") {
      return .init(presentation: .init(displayName: "Face ID", systemImageName: "faceid"),
        availability: .available)
    }
    #endif
    return IOSVaultBiometrics.setupCapability()
  }

  private func beginSetupFlow(_ request: IOSSetupFlowRequest, result: @escaping FlutterResult) {
    precondition(Thread.isMainThread)
    guard setupFlow?.isTerminal != false, setupFlow?.id != request.id,
          Self.setupFlowGeneration < Int64.max else {
      result(Self.flutterError(code: "vault_busy", message: "Setup already has an owner.")); return
    }
    guard let ticket = lifecycleGate.ticketIfActive(), accountDisplayIsSafe else {
      result(Self.flutterError(code: "vault_inactive", message: "Setup is unavailable now.")); return
    }
    guard !vault.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault,
          !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
      result(Self.flutterError(code: "vault_storage", message: "Setup cleanup was not confirmed.")); return
    }
    guard !custodyUnavailable else {
      result(Self.flutterError(code: "vault_busy", message: "Setup is unavailable now.")); return
    }
    let root: IOSVaultStorageGate.Owner
    let preflight: IOSVaultStorageGate.Use
    do {
      root = try storageGate.reserveOwner()
      do { preflight = try root.acquireUse() } catch { root.close(); throw error }
    } catch {
      result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "Setup is unavailable now.")); return
    }
    let ownerTicket = rustAdmission.ticket()
    rustQueue.async {
      let inventory = preflight.isCurrent ? self.inspectVaultInventory() : .unavailable
      DispatchQueue.main.async {
        var transferred = false
        defer { preflight.close(); if !transferred { root.close() } }
        guard preflight.isCurrent, self.lifecycleGate.isCurrent(ticket),
              self.rustAdmission.isCurrent(ownerTicket), self.accountDisplayIsSafe else {
          result(Self.flutterError(code: "vault_inactive", message: "Setup was interrupted.")); return
        }
        guard !self.vault.hasCleanupFault, !self.addressScans.hasCleanupFault,
              !self.recoveryAdmission.hasFault, !self.phraseAdmission.hasFault,
              !self.passphraseAdmission.hasFault else {
          result(Self.flutterError(code: "vault_storage", message: "Setup cleanup was not confirmed.")); return
        }
        guard !self.custodyUnavailable else {
          result(Self.flutterError(code: "vault_busy", message: "Setup is unavailable now.")); return
        }
        guard inventory == .empty || inventory == .locked else {
          result(Self.flutterError(code: "vault_unavailable", message: "Setup requires usable storage.")); return
        }
        guard let mode = request.mode, let presenter = self.recoveryPresentationSource(),
              let window = presenter.viewIfLoaded?.window, let scene = window.windowScene else {
          result(Self.flutterError(code: "vault_inactive", message: "Setup presentation is unavailable.")); return
        }
        weak var accepted: IOSSetupFlowOwner?
        var preparationFailure: IOSVaultFailure?
        guard let (controller, committer) = self.prepareRecovery(
          mode: mode, from: presenter, storageOwner: root, completion: { [weak self] outcome in
            guard let owner = accepted else {
              if case .failure(let value) = outcome { preparationFailure = value }
              else { preparationFailure = .native }
              return
            }
            guard !owner.isTerminal else { return }
            if owner.quizScopeActive {
              if case .failure(let failure) = outcome { owner.noteQuizFailure(failure) }
              let confirmed: Bool
              if case .failure(.storage) = outcome { confirmed = false } else { confirmed = true }
              self?.quizCleanupResult = confirmed
              if self?.wordDisplayBorrow?.request.id == owner.id { self?.wordDisplayBorrow?.end("interrupted") }
              let cleanup = self?.quizReadCleanup; self?.quizReadCleanup = nil
              cleanup?(confirmed)
              owner.finishQuizCleanup(confirmed: confirmed)
              if !confirmed { self?.wordDisplayCleanupFault = true }
              self?.quizCleanupResult = nil
              self?.privacyCover.observeOperationSettlement()
            }
            if case .success = outcome { self?.securityLogObserver.recordCompletedSetup(mode: mode) }
            owner.settle(outcome)
          }) else {
            // prepareRecovery has relinquished its root; release the preflight
            // use before replying.
            preflight.close(); root.close()
            let failure = preparationFailure ?? .native
            result(Self.flutterError(code: Self.multiWalletChannelCode(failure == .cancelled ? .unavailable : failure),
              message: "Setup did not begin."))
            return
          }
        // Bootstrap retires the old context. Only now admit the new setup work;
        // the physical root and preflight use have remained exclusive throughout.
        weak var registeredSetup: IOSSetupFlowOwner?
        guard let setupWork = self.privateWorkEffects.bind(VAULT_WORK_SETUP, root: root,
          protect: { [weak self] in self?.recoveryAdmission.latchFault(); self?.privacyCover.require() },
          retire: { [weak controller] reason in
            if let owner = registeredSetup { owner.interrupt(reason == .unknown ? .storage : .recoveryInterrupted) }
            else { controller?.interrupt() }
          }) else {
          controller.interrupt()
          result(Self.flutterError(code: "vault_busy", message: "Setup did not begin.")); return
        }
        let generation = Self.setupFlowGeneration + 1
        guard setupWork.phase(.retained) else {
          controller.close()
          result(Self.flutterError(code: "vault_inactive", message: "Setup was interrupted.")); return
        }
        let owner = IOSSetupFlowOwner(work: setupWork, id: request.id, generation: generation, mode: mode,
          capability: self.setupCapability(),
          start: { [weak self, weak presenter, weak window, weak scene] method, useBiometrics, returned in
            guard let self, let presenter, let window, let scene, self.setupFlow?.generation == generation,
                  self.setupFlow?.id == request.id, root.isCurrent,
                  presenter.viewIfLoaded?.window === window,
                  window.windowScene === scene,
                  presenter.presentedViewController == nil,
                  !presenter.isBeingPresented, !presenter.isBeingDismissed,
                  self.lifecycleGate.ticketIfActive() != nil, self.accountDisplayIsSafe else {
              throw IOSVaultFailure.inactive
            }
            try committer.chooseSetupCredential(method, useBiometrics: useBiometrics) {
              controller.returnToSetupChoice(completion: returned)
            }
            try controller.start()
          },
          resumeCredential: { [weak self, weak presenter, weak window, weak scene] method, useBiometrics, returned in
            guard let self, let presenter, let window, let scene, root.isCurrent,
                  self.setupFlow?.id == request.id, self.setupFlow?.generation == generation,
                  presenter.viewIfLoaded?.window === window, window.windowScene === scene,
                  presenter.presentedViewController == nil, controller.isCurrent,
                  !presenter.isBeingDismissed, !presenter.isBeingPresented,
                  self.lifecycleGate.ticketIfActive() != nil, self.accountDisplayIsSafe else {
              throw IOSVaultFailure.inactive
            }
            try committer.chooseSetupCredential(method, useBiometrics: useBiometrics) {
              controller.returnToSetupChoice(completion: returned)
            }
            try controller.resumeCredentialAdvance()
          },
          continueBackup: { [weak self, weak presenter, weak window, weak scene] action in
            guard let self, let presenter, let window, let scene, root.isCurrent,
                  self.setupFlow?.id == request.id, self.setupFlow?.generation == generation,
                  presenter.viewIfLoaded?.window === window, window.windowScene === scene,
                  presenter.presentedViewController == nil,
                  !presenter.isBeingPresented, !presenter.isBeingDismissed,
                  self.lifecycleGate.ticketIfActive() != nil, self.accountDisplayIsSafe else {
              throw IOSVaultFailure.inactive
            }
            try controller.continuePublicBackup(action)
            if action == .beginQuiz { try self.setupFlow?.publishQuiz(controller.quizState()) }
          },
          cancel: { controller.close() })
        accepted = owner
        registeredSetup = owner
        controller.configurePublicBackup(
          accepted: { [weak owner] in owner?.acceptCreateSave() },
          quizExposed: { [weak self, weak owner] in owner?.quizScopeActive == true && self?.privacyCover.requiresCover == false },
          transition: { [weak self, weak owner, weak presenter, weak window, weak scene] phase in
            guard let self, let owner else { return }
            guard let presenter, let window, let scene, self.setupFlow === owner, root.isCurrent,
                  presenter.viewIfLoaded?.window === window, window.windowScene === scene,
                  presenter.presentedViewController == nil,
                  !presenter.isBeingPresented, !presenter.isBeingDismissed else {
              // Losing only saving's presentation cannot cancel accepted work.
              if phase != .saving { owner.interrupt(.inactive) }
              return
            }
            guard self.lifecycleGate.ticketIfActive() != nil, self.accountDisplayIsSafe else {
              // Capture/lifecycle can change while UIKit detaches the child.
              // Recheck the original source before publishing a public frame.
              owner.interrupt(.inactive)
              return
            }
            owner.presentBackup(phase)
          })
        Self.setupFlowGeneration = generation
        self.setupFlow = owner
        transferred = true
        result(owner.snapshot)
      }
    }
  }

  private func beginWalletAttempt(
    kind: IOSWalletAttemptKind,
    purpose: IOSWalletPINPurpose,
    requestId: String? = nil,
    from presenter: UIViewController,
    credentialAttemptStarted: (() -> Void)? = nil,
    retainOwnershipWhen: ((IOSWalletAttemptResult) -> Bool)? = nil,
    completion: @escaping (
      Result<IOSWalletAttemptResult, IOSVaultFailure>,
      IOSVaultStorageGate.Owner?, IOSVaultStorageGate.Use?
    ) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard walletAttempt == nil, !credentialOperations.hasPrivateWork,
          lifecycleGate.ticketIfActive() != nil,
          presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
          !presenter.isBeingDismissed, !presenter.isBeingPresented else {
      completion(.failure(.busy), nil, nil); return
    }
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage), nil, nil); return
    }
    credentialOperations.didAdmitSecurityOwner()
    let store = multiWallet
    guard bindWalletWork(owner) else {
      use.close(); owner.close(); completion(.failure(.busy), nil, nil); return
    }
    let selectedMethod: IOSWalletCredentialMethod
    do {
      selectedMethod = kind == .unlock ? .pin : try store.selectedCredentialIdentity().method
    } catch {
      use.close(); owner.close()
      completion(.failure((error as? IOSVaultFailure) ?? .storage), nil, nil); return
    }
    let revokedSuccessCleanup: ((Data) throws -> Void)?
    switch kind {
    case .unlock: revokedSuccessCleanup = { _ in try store.lock() }
    case .oldPasscode: revokedSuccessCleanup = { try store.releasePending($0) }
    case .add, .newPasscode, .delete: revokedSuccessCleanup = nil
    }
    let flow = IOSWalletPINAttemptFlow(
      purpose: purpose,
      credentialMethod: selectedMethod,
      allowsMethodSelection: kind == .unlock,
      worker: rustQueue,
      presenter: { controller in
        guard presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil,
              !presenter.isBeingDismissed else { throw IOSVaultFailure.inactive }
        try self.requestCredential(controller, from: presenter, current: { use.isCurrent })
      },
      attempt: { pin, current in
        guard use.isCurrent, current() else { throw IOSVaultFailure.cancelled }
        credentialAttemptStarted?()
        return try store.perform(
          kind: kind, pin: pin,
          willPromptBiometrics: { presentation in
            try self.beginCredentialBiometrics(presentation, current: { use.isCurrent && current() })
          },
          current: { use.isCurrent && current() })
      },
      revokedSuccessCleanup: revokedSuccessCleanup)
    walletAttempt = flow
    walletAttemptKind = kind
    walletAttemptRequestId = requestId
    let clearFlowState: () -> Bool = { [weak self, weak flow] in
      guard let self else { use.block(); return false }
      if self.walletAttempt === flow {
        self.walletAttempt = nil
        self.walletAttemptKind = nil
        self.walletAttemptRequestId = nil
      }
      return true
    }
    flow.start { result in
      let canTransfer = clearFlowState()
      let retained = Self.settleWalletAttemptOwnership(
        result, owner: owner, use: use,
        retainOwnershipWhen: canTransfer ? retainOwnershipWhen : nil)
      completion(result, retained?.0, retained?.1)
    }
  }

  private func readEntrySelectionFence() -> EntrySelectionFence {
    do {
      #if DEBUG
      if let testEntrySelectionSession { return .selected(try testEntrySelectionSession()) }
      #endif
      return .selected(try multiWallet.selectionSession())
    } catch IOSVaultFailure.cancelled { return .absent }
    catch { return .unavailable }
  }

  private func installCredentialCover() {
    precondition(Thread.isMainThread)
    privacyCover.require(republish: true)
  }

  private func credentialPresentationFailed() {
    multiWalletCleanupFault = true
    privacyCover.require(selectionChanged: true)
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
  }

  func selectedAuthorizationRequestCredential(_ prompt: IOSCredentialPrompt,
    from presenter: UIViewController, current: @escaping () -> Bool) throws {
    try requestCredential(prompt, from: presenter, current: current)
  }

  func requestCredential(_ prompt: IOSCredentialPrompt, from presenter: UIViewController,
                         current: @escaping () -> Bool) throws {
    precondition(Thread.isMainThread)
    guard credentialPrompt == nil, let root = recoveryPresentationSource(),
          let window = root.viewIfLoaded?.window, current(),
          lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe else { throw IOSVaultFailure.inactive }
    let sameRoot = { [weak self, weak root, weak window] in
      guard let self, let root, let window else { return false }
      return self.recoveryPresentationSource() === root && root.viewIfLoaded?.window === window
    }
    let parent: IOSCredentialNativeSurface?
    if presenter !== root {
      let local = try IOSCredentialNativeSurface(root: root, parent: presenter, rootIsCurrent: sameRoot)
      try local.suspend(); parent = local
    } else { parent = nil }
    credentialPrompt = prompt
    do {
      try credentialOperations.bind(prompt, current: { sameRoot() && current() }) { [weak self, weak prompt] in
        if self?.credentialPrompt === prompt { self?.credentialPrompt = nil }
        parent?.completeRelease()
      }
    } catch {
      credentialPrompt = nil
      parent?.completeRelease()
      throw error
    }
  }

  func beginCredentialBiometrics(current: @escaping () -> Bool) throws {
    try beginCredentialBiometrics(nil, current: current)
  }

  func beginCredentialBiometrics(_ presentation: IOSVaultBiometrics.Presentation?,
                                current: @escaping () -> Bool) throws {
    precondition(!Thread.isMainThread)
    guard current() else { throw IOSVaultFailure.cancelled }
    try DispatchQueue.main.sync {
      guard let prompt = credentialPrompt else { throw IOSVaultFailure.cancelled }
      try prompt.beginBiometrics(presentation)
    }
    guard current() else { throw IOSVaultFailure.cancelled }
  }

  private func beginWalletPasscodeChange(
    requestId: String,
    from presenter: UIViewController,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    if let flow = walletPasscodeChange {
      guard walletPasscodeChangeRequestId == requestId, flow.awaitsSetAdvance else {
        completion(.failure(.busy)); return
      }
      guard lifecycleGate.ticketIfActive() != nil, presenter.viewIfLoaded?.window != nil,
            presenter.presentedViewController == nil else { completion(.failure(.inactive)); return }
      walletPasscodeChangeReply = completion
      credentialOperations.didAdmitSecurityOwner()
      do { try flow.resumeSetAdvance() }
      catch { flow.failSetAdvance((error as? IOSVaultFailure) ?? .storage) }
      return
    }
    if let completed = completedPasscodeChangeParents.first(where: { $0.id == requestId }) {
      completion(.failure(completed.expired ? .expired : .cancelled)); return
    }
    guard walletAttempt == nil, walletPasscodeChange == nil,
          !credentialOperations.hasPrivateWork,
          lifecycleGate.ticketIfActive() != nil,
          presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
      completion(.failure(.busy)); return
    }
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    credentialOperations.didAdmitSecurityOwner()
    let oldMethod: IOSWalletCredentialMethod
    guard bindWalletWork(owner) else { use.close(); owner.close(); completion(.failure(.busy)); return }
    do { oldMethod = try multiWallet.selectedCredentialIdentity().method }
    catch {
      use.close(); owner.close()
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    #if DEBUG
    let changeNow = testPasscodeChangeNow ?? IOSMonotonicClock.now
    let changeSchedule = testPasscodeChangeSchedule ?? IOSWalletPasscodeChangeFlow.mainSchedule
    #else
    let changeNow: () -> TimeInterval = IOSMonotonicClock.now
    let changeSchedule = IOSWalletPasscodeChangeFlow.mainSchedule
    #endif
    let flow = IOSWalletPasscodeChangeFlow(
      store: multiWallet, oldMethod: oldMethod, worker: rustQueue,
      monotonicNow: changeNow, schedule: changeSchedule,
      willPromptBiometrics: { current in
        try self.beginCredentialBiometrics(current: { use.isCurrent && current() })
      },
      presenter: { controller in
        guard use.isCurrent, presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
          throw IOSVaultFailure.inactive
        }
        try self.requestCredential(controller, from: presenter, current: { use.isCurrent })
      })
    flow.deadlineReached = { [weak self, weak flow] in
      guard let self, let flow, self.walletPasscodeChange === flow else { return }
      // Flutter learns of the expiry from the same revocation event as other
      // native interruptions; the cancel hook below expires the flow.
      if self.credentialOperations.operationID != nil {
        self.credentialOperations.revoke(reason: "expired")
      }
      flow.expireAtDeadline()
    }
    walletPasscodeChange = flow
    walletPasscodeChangeRequestId = requestId
    walletPasscodeChangeReply = completion
    flow.start { [weak self, weak flow] outcome in
      guard let self else { use.block(); use.close(); owner.close(); return }
      if self.walletPasscodeChange === flow {
        self.walletPasscodeChange = nil
        self.walletPasscodeChangeRequestId = nil
      }
      let reply = self.walletPasscodeChangeReply
      self.walletPasscodeChangeReply = nil
      var expired = false
      if case .failure(.expired) = outcome { expired = true }
      self.completedPasscodeChangeParents.append((requestId, expired))
      if self.completedPasscodeChangeParents.count > 8 { self.completedPasscodeChangeParents.removeFirst() }
      use.close(); owner.close(); reply?(outcome)
    }
  }

  private func publishMultiWalletRetirement(publicFramePainted: Bool = false) {
    precondition(Thread.isMainThread)
    multiWalletMutationLock.lock()
    multiWalletMutationEpoch &+= 1
    multiWalletMutationLock.unlock()
    if !publicFramePainted || !lifecycleGate.foregroundActive || privacyCover.requiresCover {
      privacyCover.require(selectionChanged: true)
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    }
    _ = publishSessionState()
  }

  private func lockMultiWalletAfterBackground() {
    precondition(Thread.isMainThread)
    guard !sessionLifecycleFenceQueued else { return }
    #if DEBUG
    testBeforeLifecycleLockFence?()
    let didFence = testLifecycleLockDidFence
    #endif
    sessionLifecycleFenceQueued = true
    let requestGeneration = sessionLockRequestGeneration
    let transitions = sessionTransitions
    rustQueue.async {
      // Every Lock step uses this same serial worker. Its completion cannot
      // split the pending observation from installing the lifecycle fence.
      let wasPending = transitions.state().flags & IOSSessionTransitions.Flag.lockPending != 0
      let fenced = transitions.call(.fence)
      #if DEBUG
      didFence?()
      #endif
      DispatchQueue.main.async {
        self.sessionLifecycleFenceQueued = false
        if !wasPending, self.sessionLockRequestGeneration == requestGeneration {
          self.sessionLockNeedsExplicitRetry = false
        }
        guard fenced.status == 0 else {
          self.privacyCover.require(republish: true)
          return
        }
        self.privateWorkEffects.applyRetirements()
        if !wasPending { self.publishMultiWalletRetirement() }
        self.startMultiWalletBackgroundLockAttemptIfIdle()
      }
    }
  }

  private func retireWalletCredentialWork() {
    walletAttempt?.cancel()
    walletPasscodeChange?.cancel()
    biometricSettings?.revoke()
  }

  private func bindWalletWork(_ root: IOSVaultStorageGate.Owner) -> Bool {
    privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
      protect: { [weak self] in self?.recoveryAdmission.latchFault(); self?.privacyCover.require() },
      retire: { [weak self, weak root] _ in
        guard let self, let root, root.belongs(to: self.storageGate), !self.storageGate.hasForeignOwner(root) else { return }
        self.retireWalletCredentialWork()
      }) != nil
  }

  private func lockVaultWallet(publicFramePainted: Bool = false, result: @escaping FlutterResult) {
    // Lock is terminal cleanup, not protected-work admission. A prior Lock may
    // still block admission precisely until this fresh exact receipt settles.
    guard lifecycleGate.foregroundActive else {
      result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
    }
    let root = storageGate.currentOwner
    let registeredRoot = root.map(privateWorkEffects.ownsRoot) ?? false
    // The existing Rust Lock fence is joinable/retryable; unrelated native
    // resources still need their own registered root before Lock can join them.
    let needsRoot = vault.isBusy || scanPreviewPresentation.hasWork ||
      recoveryAdmission.isBusy || phraseAdmission.isBusy || passphraseAdmission.isBusy ||
      hasAccountReveal || signingRounds.hasOwner || addressScans.hasOwner || unifiedScans.hasOwner ||
      walletAttempt != nil || walletPasscodeChange != nil || responseDisplayId != nil
    guard !storageGate.removalPending, !storageGate.hasObservations, !cameraPermission.isPending,
          root == nil || registeredRoot, !cameraAdmissions.hasOwner || registeredRoot,
          !needsRoot || registeredRoot,
          !credentialOperations.hasPrivateWork || privateWorkEffects.hasWork else {
      let fault = sessionNativeCleanupFault
      if fault { privacyCover.require(republish: true) }
      result(Self.flutterError(code: fault ? "vault_storage" : "vault_busy",
        message: fault ? "Wallet lock did not complete." : "Wallet lock is unavailable now.")); return
    }
    let skipPlate = publicFramePainted && lifecycleGate.foregroundActive && !privacyCover.requiresCover &&
      !privateWorkEffects.hasWork
    let lease: UInt64
    do {
      // A completed Rust receipt can outlive its native cleanup. Newly admitted
      // work needs a new Rust fence rather than joining that earlier receipt.
      let existing = privateWorkEffects.hasLiveWork ? nil : sessionLockTask
      guard let claimed = try (existing ?? sessionTransitions.claim()) else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
      }
      lease = claimed
    } catch {
      privateWorkEffects.applyRetirements()
      privacyCover.require(republish: true)
      result(Self.flutterError(code: "vault_storage", message: "Wallet lock did not complete.")); return
    }
    // Only an admitted explicit request owns retry policy. A refusal must not
    // supersede the generation captured by a queued lifecycle continuation.
    sessionLockRequestGeneration &+= 1
    sessionLockNeedsExplicitRetry = true
    sessionLockForegroundRetryPending = false
    sessionLockTask = lease
    if !skipPlate { privacyCover.require(republish: true) }
    revokeQrKeepAwake()
    var reply: FlutterResult? = result
    var cleanup: Bool?
    var receipt: VaultSessionTransitionResult?
    var deadline: DispatchWorkItem?
    var expireJoin: (() -> Void)?
    func finish() {
      guard let closed = receipt, reply != nil, closed.status != 0 || cleanup != nil else { return }
      if closed.status == 5, cleanup == nil {
        // Either deadline must settle the same exact native cleanup facts.
        // Expiry retains and faults outstanding debts; it is no drain receipt.
        let expire = expireJoin; expireJoin = nil
        expire?()
        guard reply != nil else { return } // Cleanup may synchronously finish.
      }
      let callback = reply; reply = nil
      deadline?.cancel(); deadline = nil; expireJoin = nil
      let replaced = self.sessionLockTask != nil && self.sessionLockTask != lease
      if self.sessionLockTask == lease { self.sessionLockTask = nil }
      guard !replaced,
            closed.status != 15,
            closed.status != 0 || self.sessionTransitions.isCurrent(lease) else {
        callback?(Self.flutterError(code: "vault_inactive", message: "Wallet lock was interrupted.")); return
      }
      if closed.status == 0, cleanup == true, !self.sessionNativeCleanupFault {
        self.autoLock.didLock()
        if skipPlate && self.lifecycleGate.foregroundActive && !self.privacyCover.requiresCover {
          self.privacyCover.observeOperationSettlement()
        } else { self.privacyCover.require(republish: true) }
        self.resumeCustodyIfReady()
        callback?(["version": 1, "status": "locked"])
      } else {
        self.privacyCover.require(republish: true)
        let expiredCleanly = closed.status == 5 && cleanup == true && !self.sessionNativeCleanupFault
        callback?(Self.flutterError(code: expiredCleanly ? "vault_busy" : "vault_storage",
          message: "Wallet lock did not complete."))
      }
    }
    expireJoin = privateWorkEffects.applyRetirementsAndJoin { clean in cleanup = clean; finish() }
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, reply != nil else { return }
      let expire = expireJoin; expireJoin = nil
      expire?()
      guard let callback = reply else { return }
      reply = nil; deadline = nil
      if self.sessionLockTask == lease { self.sessionLockTask = nil }
      _ = self.sessionTransitions.call(.failed, ticket: lease)
      self.privacyCover.require(republish: true)
      callback(Self.flutterError(code: cleanup == true && !self.sessionNativeCleanupFault ? "vault_busy" : "vault_storage",
        message: "Wallet lock did not complete."))
    }
    deadline = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
    #if DEBUG
    testExplicitLockDeadlineCreated?(timeout)
    #endif
    driveSessionLock(lease) { closed in receipt = closed; finish() }
  }

  /// Drives an exact Rust executor. Only scheduling and the existing DEBUG
  /// hold/failure hook are native; neither can attest successful retirement.
  private func driveSessionLock(
    _ lease: UInt64, beforeStep: (() throws -> Void)? = nil,
    completion: @escaping (VaultSessionTransitionResult) -> Void
  ) {
    #if DEBUG
    if let deferStep = testDeferSessionLockStep {
      testDeferSessionLockStep = nil
      deferStep {
        precondition(Thread.isMainThread)
        self.driveSessionLock(lease, beforeStep: beforeStep, completion: completion)
      }
      return
    }
    #endif
    if let (ticket, reply) = sessionLockReply, ticket == lease { completion(reply); return }
    if sessionLockWaiters[lease] != nil { sessionLockWaiters[lease]?.append(completion); return }
    sessionLockWaiters[lease] = [completion]
    let transitions = sessionTransitions
    rustQueue.async {
      let closed: VaultSessionTransitionResult
      do {
        try beforeStep?()
        var next = transitions.call(.step, ticket: lease)
        while next.status == 4 {
          Thread.sleep(forTimeInterval: 0.01)
          next = transitions.call(.step, ticket: lease)
        }
        if ![UInt32(0), 5, 15].contains(next.status) {
          _ = transitions.call(.failed, ticket: lease)
        }
        closed = next
      } catch {
        _ = transitions.call(.failed, ticket: lease)
        var failure = transitions.state()
        failure.status = 9
        failure.ticket = lease
        closed = failure
      }
      #if DEBUG
      self.testSessionLockDidStep?(closed)
      #endif
      DispatchQueue.main.async {
        self.sessionLockReply = (lease, closed)
        let callbacks = self.sessionLockWaiters.removeValue(forKey: lease) ?? []
        callbacks.forEach { $0(closed) }
      }
    }
  }

  /// Rust retains the admission fence after a failed or expired attempt.
  /// Foreground readiness may schedule a fresh exact executor to retry it.
  private func startMultiWalletBackgroundLockAttemptIfIdle() {
    precondition(Thread.isMainThread)
    guard !sessionLifecycleFenceQueued, sessionLockPending, !userLockRetryIsRequired() else { return }
    let lease: UInt64
    do {
      guard let claimed = try sessionTransitions.claim() else { return }
      lease = claimed
      #if DEBUG
      testSessionLockDidClaim?(lease)
      #endif
    } catch {
      privacyCover.require(republish: true)
      return
    }
    sessionLockTask = lease
    sessionLockForegroundRetryPending = false
    #if DEBUG
    let beforeStep = testMultiWalletBackgroundLock
    #else
    let beforeStep: (() throws -> Void)? = nil
    #endif
    driveSessionLock(lease, beforeStep: beforeStep) { closed in
      guard self.sessionLockTask == lease else { return }
      self.sessionLockTask = nil
      let current = closed.status != 0 || self.sessionTransitions.isCurrent(lease)
      if closed.status == 0, current {
        self.autoLock.didLock()
        self.privacyCover.require(republish: true)
        self.resumeCustodyIfReady()
        self.notifyPrivacyCoverMayBeRemovedIfSafe()
      } else if closed.status != 15, current {
        self.privacyCover.require(republish: true)
        if closed.status != 5 {
          NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
        }
      }
      #if DEBUG
      self.testMultiWalletBackgroundLockDidFinish?()
      #endif
      if closed.status == 5, self.sessionLockForegroundRetryPending,
         self.lifecycleGate.foregroundActive {
        self.startMultiWalletBackgroundLockAttemptIfIdle()
      }
    }
  }

  private func notifyPrivacyCoverMayBeRemovedIfSafe() {
    precondition(Thread.isMainThread)
    privacyCover.retryIfSafe()
    if !requiresPrivacyCover {
      NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
    }
  }

  func retryPrivacyCoverIfSafe() { privacyCover.retryIfSafe() }

  func submitScanFrame(
    admission: IOSCameraAdmission,
    fragment: String,
    completion: @escaping (Data) -> Void
  ) {
    precondition(Thread.isMainThread)
    let handle = admission.handle
    guard let root = cameraStorageOwner(handle), let frameUse = try? root.acquireUse() else {
      completion(IOSQrCameraResponse.error("camera_inactive")); return
    }
    if unifiedScans.ownsHandle(handle) {
      defer { frameUse.close() }
      guard cameraAdmissions.isActive(admission), cameraCanStart(handle),
            admission.purpose == .unified else {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let status: String
      switch unifiedScans.receive(handle: handle, fragment: fragment) {
      case .unsupported: status = "unifiedUnsupported"
      case .candidate: status = "unifiedCandidate"
      case .inactive:
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      completion(Self.jsonData(["ok": true, "handle": handle, "status": status])!)
      return
    }
    if admission.purpose == .receiveAddress {
      defer { frameUse.close() }
      guard cameraAdmissions.isActive(admission), cameraCanStart(handle) else {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let accepted = addressScans.acceptCandidate(handle, text: fragment) { cameraAdmissions.complete(admission) }
      if !accepted, !cameraAdmissions.isActive(admission) {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      completion(Self.jsonData(["ok": true, "handle": handle, "status": accepted ? "addressAccepted" : "addressInvalid"])!)
      return
    }
    if signingRounds.ownsHandle(handle) {
      guard IOSQrFrameValidator.isValidFragment(fragment),
            cameraAdmissions.isActive(admission), cameraCanStart(handle),
            let ticket = lifecycleGate.ticketIfActive(),
            let token = signingRounds.token(for: handle) else {
        frameUse.close(); completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let bytes = Array(fragment.utf8)
      let admissionTicket = rustAdmission.ticket()
      let scanHandle = IOSNativeHandle(token)
      rustQueue.async {
        let reply: IOSNativeHandle<VaultRoundScanResult>? = self.rustAdmission.dispatch(admissionTicket) {
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.cameraAdmissions.isActive(admission) else { return nil }
          var scan = bytes.withUnsafeBufferPointer {
            vault_round_scan_frame(scanHandle.value, $0.baseAddress, $0.count)
          }
          defer { withUnsafeMutableBytes(of: &scan) { IOSSharedSpendBytes.erase($0) } }
          return IOSNativeHandle(scan)
        } ?? nil
        scanHandle.close()
        DispatchQueue.main.async {
          defer { reply?.close(); frameUse.close() }
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(admissionTicket), self.cameraAdmissions.isActive(admission),
                let reply, let value = self.signingRounds.acceptFrame(reply.value, handle: handle),
                let response = Self.jsonData(value),
                IOSQrCameraResponse.classify(response) != .invalid else {
            self.releaseCamera(admission)
            completion(IOSQrCameraResponse.error("camera_native")); return
          }
          completion(response)
        }
      }
      return
    }
    frameUse.close()
    completion(IOSQrCameraResponse.error("camera_inactive"))
  }

  var canRequestCameraPermission: Bool {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { return false }
    return cameraAuthorized || (!custodyUnavailable && !cameraAdmissions.hasOwner)
  }

  func requestCameraPermission(reply: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { reply(.failure(.inactive)); return }
    let status = cameraAuthorizationStatus
    if status == .authorized { reply(.success(true)); return }
    guard !custodyUnavailable, !cameraAdmissions.hasOwner else { reply(.failure(.busy)); return }
    do {
      try cameraPermission.request({ completed in
        switch status {
        case .authorized: completed(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video, completionHandler: completed)
        case .denied, .restricted: completed(false)
        @unknown default: completed(false)
        }
      }, waitForForegroundReturn: status == .notDetermined) { granted in
        guard self.lifecycleGate.ticketIfActive() != nil else { reply(.failure(.inactive)); return }
        if granted { reply(.success(true)); return }
        switch self.cameraAuthorizationStatus {
        case .denied, .restricted: reply(.success(false))
        default: reply(.failure(.unavailable))
        }
      }
    } catch { reply(.failure((error as? IOSVaultFailure) ?? .unavailable)) }
  }

  private func cameraCanStart(_ handle: String) -> Bool {
    guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized, !vault.isBusy,
          !vault.hasCleanupFault, !recoveryAdmission.unavailable, !phraseAdmission.unavailable, !passphraseAdmission.unavailable, !hasAccountReveal else { return false }
    guard !addressScans.hasCleanupFault else { return false }
    if addressScans.hasOwner { return addressScans.allowsCamera(handle) }
    if unifiedScans.ownsHandle(handle) { return unifiedScans.allowsCamera(handle) }
    if signingRounds.ownsHandle(handle) { return signingRounds.allowsCamera(handle) }
    return true
  }

  func reserveCamera(viewId: Int64, handle: String) -> IOSCameraAdmission? {
    precondition(Thread.isMainThread)
    guard cameraCanStart(handle) else { return nil }
    return cameraAdmissions.reserve(viewId: viewId, handle: handle)
  }

  private func cameraStorageOwner(_ handle: String) -> IOSVaultStorageGate.Owner? {
    unifiedScans.storageOwner(for: handle) ?? signingRounds.storageOwner(for: handle) ?? addressScans.storageOwner(for: handle)
  }

  func acquireCameraUse(_ admission: IOSCameraAdmission) -> IOSVaultStorageGate.Use? {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission), cameraCanStart(admission.handle),
          let root = cameraStorageOwner(admission.handle) else { return nil }
    return try? root.acquireUse()
  }

  func attachCamera(
    _ admission: IOSCameraAdmission,
    close: @escaping () -> Void,
    prepareTransfer: ((IOSCameraAdmission) -> (() -> Bool)?)? = nil,
    transferPreflight: ((IOSCameraAdmission) -> Bool)? = nil,
    transferred: ((IOSCameraAdmission) -> Void)? = nil,
    terminalClose: ((@escaping (Bool) -> Void) -> Void)? = nil,
    releaseCaptureRoot: ((IOSStableCaptureIdentity) -> Bool)? = nil
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraCanStart(admission.handle) else { return false }
    return cameraAdmissions.attach(
      admission, close: close, prepareTransfer: prepareTransfer,
      transferPreflight: transferPreflight,
      transferred: transferred,
      terminalClose: terminalClose,
      releaseCaptureRoot: releaseCaptureRoot)
  }

  func unifiedCaptureSource(_ admission: IOSCameraAdmission) -> IOSCaptureConsumer? {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return nil }
    return unifiedScans.captureSource(for: admission)
  }

  func installUnifiedCapture(
    _ record: IOSCaptureCleanupRecord,
    admission: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.installCapture(record, admission: admission)
  }

  @discardableResult
  func failUnifiedCaptureInstallation(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.quarantine(admission) else { return false }
    return unifiedScans.captureInstallationFailed(admission)
  }

  @discardableResult
  func quarantineUnifiedCapture(_ admission: IOSCameraAdmission) -> Bool {
    return cameraAdmissions.quarantine(admission)
  }

  @discardableResult
  func reportUnifiedCaptureCleanupFailure(
    _ record: IOSCaptureCleanupRecord
  ) -> Bool {
    precondition(Thread.isMainThread)
    return unifiedScans.captureCleanupFailed(record)
  }

  func prepareUnifiedAddressCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.prepareTerminalAddressCapture(admission)
  }

  func closeUnifiedCamera(
    _ admission: IOSCameraAdmission,
    completion: @escaping (IOSUnifiedCaptureStop?) -> Void
  ) -> Bool {
    precondition(Thread.isMainThread)
    return cameraAdmissions.closeUnified(admission) { stopped in
      guard stopped else {
        completion(nil)
        return
      }
      completion(IOSUnifiedCaptureStop(handle: admission.handle, admission: admission))
    }
  }

  func canStartCamera(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return cameraAdmissions.isActive(admission) && cameraCanStart(admission.handle)
  }

  /// Read-only presentation metadata. This never grants camera ingress/work,
  /// authentication, ownership, acceptance, hidden receipts or cleanup authority.
  func isCameraPresentationCurrent(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return lifecycleGate.ticketIfActive() != nil && accountDisplayIsSafe &&
      cameraAdmissions.isActive(admission) && cameraStorageOwner(admission.handle)?.isCurrent == true
  }

  func canAcceptTransferredCamera(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return source.purpose == .unified && selected.purpose == .requestReview &&
      source.token == selected.token && source.viewId == selected.viewId &&
      source.generation == selected.generation && source.handle != selected.handle &&
      cameraAdmissions.isActive(source) && cameraCanStart(selected.handle)
  }

  /// A frame refused by transient inactivity keeps a retained unified or
  /// multi-frame signing capture paused instead of ending it.
  func shouldRetainPausedCamera(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    switch admission.purpose {
    case .unified: return unifiedScans.canPauseCamera(admission.handle)
    case .requestReview: return signingRounds.canPauseCamera(admission.handle)
    case .receiveAddress: return false
    }
  }

  func confirmAddressCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return admission.purpose == .receiveAddress && addressScans.cameraStopped(admission.handle)
  }

  func confirmSharedSpendCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    if admission.purpose == .requestReview, signingRounds.ownsHandle(admission.handle),
       let token = signingRounds.token(for: admission.handle) {
      var native = rustAdmission.transition { vault_round_camera_stopped(token) }
      defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
      return signingRounds.cameraStopped(handle: admission.handle, result: native) {
        if self.unifiedScans.selectedCaptureClosed(handle: admission.handle) {
          return true
        }
        return self.cameraAdmissions.complete(admission)
      }
    }
    return false
  }

  func registerScanPreviewCameraWork(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    let id = admission.purpose == .unified ? unifiedScans.currentId : signingRounds.id(for: admission.handle)
    // This handoff belongs to unified intake and its selected signing route.
    guard let id else { return true }
    return scanPreviewPresentation.registerCameraWork(id: id, admission: admission)
  }

  func scanPreviewCameraClosing(_ admission: IOSCameraAdmission) {
    scanPreviewPresentation.cameraClosing(admission)
  }

  func retainScanPreviewCameraForSelection(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.retainCameraWorkForSelection(admission)
  }

  func unifiedCandidateRequiresTerminalClose(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.candidateRequiresTerminalClose(admission)
  }

  func confirmUnifiedCameraFenced(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.cameraFenced(admission)
  }

  func scanPreviewCameraTransferred(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.transferCameraWork(source, to: selected)
  }

  func canTransferScanPreviewCamera(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.canTransferCameraWork(source, to: selected)
  }

  func scanPreviewCameraDrained(_ admission: IOSCameraAdmission) {
    scanPreviewPresentation.cameraDrained(admission)
    notifyPrivacyCoverMayBeRemovedIfSafe()
  }

  func confirmUnifiedCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return unifiedScans.cameraStopped(admission)
  }

  @discardableResult
  func rejectSharedSpendCameraResource(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    if admission.purpose == .requestReview, cameraAdmissions.isActive(admission),
       lifecycleGate.ticketIfActive() != nil, signingRounds.ownsHandle(admission.handle),
       let id = signingRounds.id(for: admission.handle) {
      signingRounds.cancelHandle(id: id, handle: admission.handle)
      return true
    }
    return false
  }

  func releaseCamera(_ admission: IOSCameraAdmission) {
    precondition(Thread.isMainThread)
    let selected = unifiedScans.ownsSelectedCapture(handle: admission.handle)
    guard IOSUnifiedSelectedCameraAdmission.release(
      admission, ownsSelectedCapture: selected, registry: cameraAdmissions
    ) else { return }
    if unifiedScans.ownsHandle(admission.handle) {
      unifiedScans.cancelHandle(admission.handle)
    } else if signingRounds.ownsHandle(admission.handle) {
      if let id = signingRounds.id(for: admission.handle) {
        signingRounds.cancelHandle(id: id, handle: admission.handle)
      }
    } else if addressScans.ownsHandle(admission.handle) { addressScans.cancelHandle(admission.handle) }
  }

  @discardableResult
  func cancelUnifiedCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard admission.purpose == .unified,
          cameraAdmissions.isActive(admission),
          unifiedScans.ownsHandle(admission.handle) else { return false }
    unifiedScans.cancelHandle(admission.handle)
    return true
  }

  @discardableResult
  func cancelUnifiedSelectedCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard admission.purpose == .requestReview,
          cameraAdmissions.isActive(admission),
          unifiedScans.ownsSelectedCapture(handle: admission.handle),
          let id = signingRounds.id(for: admission.handle) else { return false }
    signingRounds.cancelHandle(id: id, handle: admission.handle)
    return true
  }

  func selectedAuthorizationCanStart() -> Bool {
    walletAttempt == nil && walletPasscodeChange == nil &&
      credentialPrompt == nil && !credentialOperations.hasPrivateWork && !multiWalletCleanupFault &&
      lifecycleGate.ticketIfActive() != nil
  }

  func selectedAuthorizationMutationTicket() -> UInt64 {
    multiWalletMutationLock.lock()
    defer { multiWalletMutationLock.unlock() }
    return multiWalletMutationEpoch
  }

  func selectedAuthorizationIsCurrent(
    _ ticket: UInt64,
    selectedSession: IOSWalletSelectionSession
  ) -> Bool {
    multiWalletMutationLock.lock()
    defer { multiWalletMutationLock.unlock() }
    return multiWalletMutationEpoch == ticket &&
      (try? multiWallet.selectionSession()) == selectedSession
  }

  func selectedAuthorizationPresentationSource() -> UIViewController? {
    recoveryPresentationSource()
  }

  func configure(messenger: FlutterBinaryMessenger, presenter: @escaping () -> UIViewController?) {
    precondition(Thread.isMainThread)
    let successor = presenter()
    if let current = credentialMessenger,
       (current as AnyObject) === (messenger as AnyObject),
       recoveryPresentationSource() === successor { return }
    if let window = successor?.viewIfLoaded?.window { IOSScanPreviewHost.installPrivacyCover(in: window) }
    if let display = accountDisplayId {
      handlePurpose(FlutterMethodCall(methodName: "cancelAccountReveal", arguments: ["version": 1, "id": display])) { _ in }
    }
    credentialOperations.revoke(reason: "detached")
    retireWalletCredentialWork()
    if setupFlow?.isTerminal == false { setupFlow?.interrupt(.recoveryInterrupted) }
    wordDisplayBorrow?.end("interrupted")
    wordDisplayEngine = nil
    phraseAuthorizationReady = nil
    phrasePresenter?.interrupt()
    privacyCover.detach()
    if let previous = recoveryPresentationSource(), previous !== successor, let view = previous.viewIfLoaded {
      view.endEditing(true); view.isHidden = true
      view.isUserInteractionEnabled = false; view.accessibilityElementsHidden = true
    }
    credentialChannel?.detach()
    channel?.setMethodCallHandler(nil)
    credentialMessenger = messenger
    privacyWindow = nil
    bootstrapExperimentalSettings()
    recoveryPresentationSource = presenter
    credentialChannel = IOSCredentialChannel(messenger: messenger,
      publishSessionState: { [weak self] in self?.publishSessionState() ?? false },
      handler: { [weak self] method, fields, packet, reply in
        guard let self, !self.sessionDeliveryFailed else {
          reply(IOSCredentialOperationOwner.failure(String(repeating: "0", count: 64), "unavailable")); return
        }
        if method.hasPrefix("extraWord.") {
          self.handleExtraWord(method, fields: fields, packet: packet, reply: reply)
        } else if method == "privacyAttach" {
          guard Set(fields.keys) == ["version"], case .integer(1)? = fields["version"] else {
            reply(IOSCredentialOperationOwner.failure(String(repeating: "0", count: 64), "invalidRequest")); return
          }
          self.bindPrivacyWindow()
          let engine = self.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
          reply(["version": 1, "attached": true])
          DispatchQueue.main.async { [weak self] in
            guard let self, self.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == engine else { return }
            self.bindPrivacyWindow()
            self.privacyCover.attach()
          }
        } else if method == "wordDisplay.setup.advance" || method == "quizDisplay.setup.choose" {
          self.handleSetupDisplay(method, fields: fields, packet: packet, reply: reply)
        } else if method.hasPrefix("wordDisplay.") {
          self.handleWordDisplay(method, fields: fields, packet: packet, reply: reply)
        } else if method.hasPrefix("recoveryInput.") {
          self.handleRecoveryInput(method, fields: fields, packet: packet, engine: messenger, reply: reply)
        } else if method == "privacyReady" {
          if self.wordDisplayBorrow?.isOpen == true || self.setupFlow?.quizDisplayActive == true { reply(["version": 1, "status": "unsafe"]) }
          else {
            self.privacyCover.ready(fields: fields, packet: packet) { [weak self] value in
              reply(value)
              if value["status"] as? String == "released" {
                DispatchQueue.main.async { [weak self] in self?.phraseAuthorizationReady?() }
              }
            }
          }
        } else {
          self.credentialOperations.handle(method, fields: fields, packet: packet, reply: reply)
        }
      }, didDetach: { [weak self] in
        self?.extraWordInput?.close()
        self?.interruptWordDisplay("interrupted")
        self?.privacyCover.detach()
        self?.credentialOperations.revoke(reason: "detached")
      })
    vault.installSelectedReauthorization { [weak self] request, completion in
      guard let self else { completion(.failure(.cancelled)); return }
      self.selectedAuthorizationPresenter.authorize(request, completion: completion)
    }
    vault.installSelectedVerification { [weak self] request, completion in
      guard let self else { completion(.failure(.cancelled)); return }
      self.selectedAuthorizationPresenter.authorizeVerification(request, completion: completion)
    }
    let window: () -> UIWindow? = { [weak self] in
      self?.recoveryPresentationSource().flatMap { $0.viewIfLoaded?.window }
    }
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let effects = IOSSceneQrPresentationEffects(window: window, idle: idlePreferences) { observation in
      switch observation {
      case .began(let boostBrightness):
        IOSAppE2E.recordPresentationSnapshot(
          action: "effectsBegin", boostBrightnessRequested: boostBrightness)
      case .ended:
        IOSAppE2E.recordPresentationSnapshot(action: "effectsEnd")
      }
    }
    #else
    let effects = IOSSceneQrPresentationEffects(window: window, idle: idlePreferences)
    #endif
    qrPresentation = IOSQrPresentationController(effects: effects)
    IOSClearedFailureReports.install { [weak self] in
      DispatchQueue.main.async { self?.securityLogObserver.flushClearedFailures() }
    }
    if let previous = securityLogForegroundObserver { NotificationCenter.default.removeObserver(previous) }
    securityLogForegroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.securityLogObserver.flushClearedFailures() }
    let channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self, weak channel] call, result in
      guard let self, let channel, self.channel === channel else {
        result(Self.flutterError(code: "vault_storage", message: "Session state is unavailable.")); return
      }
      self.handle(call) { [weak self, weak channel] value in
        guard let self, let channel, self.channel === channel else {
          result(Self.flutterError(code: "vault_inactive", message: "The host engine changed.")); return
        }
        guard self.publishSessionState() else {
          result(Self.flutterError(code: "vault_storage", message: "Session state is unavailable.")); return
        }
        result(value)
      }
    }
    self.channel = channel
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    fixtureNetworkChannel = FlutterMethodChannel(
      name: "com.keplr.vizor.vault/fixture-network", binaryMessenger: messenger)
    #endif
    connectionPath.rebind(active: lifecycleGate.ticketIfActive() != nil)
  }

  /// Called before the scene's opaque cover is installed, without interrupting
  /// the borrow early. The cover-install callback performs the actual retirement.
  func wordDisplayWillCover(reason: String) { wordCoverReason = reason }
  func wordDisplayDidCover() { wordCoverReason = nil }
  var hasDeliveredWordDisplay: Bool {
    (setupFlow?.quizScopeActive == true && !privacyCover.requiresCover) ||
      (wordDisplayBorrow?.delivered == true && wordDisplayBorrow?.isOpen == true)
  }

  private static func wordDisplayFailure(_ reason: String) -> IOSVaultFailure {
    switch reason {
    case "exposure": .recoveryScreenshotExposure
    case "capture": .screenCaptureActive
    case "expired": .expired
    case "cancelled": .cancelled
    default: .recoveryInterrupted
    }
  }
  private func interruptWordDisplay(_ reason: String) {
    if reason == "suspended", protectedDataAvailable, accountDisplayIsSafe,
       let flow = setupFlow, !flow.isTerminal {
      flow.suspendDisplay()
      if flow.displaySuspended { recoveryPresenter?.suspendDisplay() }
      if wordDisplayBorrow?.request.setup == true { wordDisplayBorrow?.end("suspended") }
      else { wordDisplayBorrow?.end("interrupted") }
      return
    }
    if setupFlow?.quizScopeActive == true { setupFlow?.interrupt(Self.wordDisplayFailure(reason)) }
    wordDisplayBorrow?.end(reason == "suspended" ? "interrupted" : reason)
  }

  private func handleSetupDisplay(_ method: String, fields: [String: IOSCredentialWirePacket.Value],
                                  packet: IOSCredentialWirePacket, reply: @escaping (Any?) -> Void) {
    let absent = IOSWordDisplayRequest(id: String(repeating: "0", count: 64), generation: nil, revision: nil)
    guard let request = IOSWordDisplayRequest.parseSetupDisplay(method, fields: fields, packet: packet) else {
      let keys: Set<String> = method == "quizDisplay.setup.choose"
        ? ["version", "id", "generation", "revision", "round", "slot"]
        : ["version", "id", "generation", "revision", "round"]
      let identity = IOSWordDisplayRequest.parseSetupDisplay(method,
        fields: fields.filter { keys.contains($0.key) }, packet: packet)
      reply((identity ?? absent).failed("invalidRequest")); return
    }
    guard let flow = setupFlow, flow.id == request.id, flow.generation == request.generation else {
      reply(request.failed("staleRead")); return
    }
    if flow.displaySuspended {
      reply(request.failed(flow.matchesSuspendedDisplay(request) ? "inactive" : "staleRead")); return
    }
    guard (flow.isQuizReady && request.round != nil) || (flow.matchesWords(request) && request.round == nil),
          method != "quizDisplay.setup.choose" || request.round != nil else {
      reply(request.failed(flow.isQuizReady == (request.round != nil) ? "staleRead" : "invalidRequest")); return
    }
    guard !quizAdvancePending else { reply(request.failed("busy")); return }
    if method == "quizDisplay.setup.choose" {
      guard case .integer(let slot)? = fields["slot"], (1...5).contains(slot) else {
        reply(request.failed("invalidRequest")); return
      }
      guard flow.matchesQuiz(request), !flow.quizReadAnswered,
            let borrow = wordDisplayBorrow, borrow.request == request, borrow.delivered,
            borrow.isOpen, !borrow.closing,
            credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == wordDisplayEngine else {
        reply(request.failed("staleRead")); return
      }
      if let failure = borrow.currentFailure() {
        reply(request.failed(IOSWordDisplayBorrow.code(failure))); interruptWordDisplay(IOSWordDisplayBorrow.reason(failure)); return
      }
      do {
        try flow.reserveQuizAnswer(request)
        guard let controller = recoveryPresenter else { throw IOSVaultFailure.cancelled }
        let answer = try controller.chooseQuiz(slot: Int(slot))
        var value = request.fields; value["status"] = "answered"
        value["feedback"] = answer.correct ? "correct" : "wrong"; value["triesLeft"] = answer.triesLeft
        reply(value)
      } catch {
        let failure = (error as? IOSVaultFailure) ?? .native
        reply(request.failed(IOSWordDisplayBorrow.code(failure))); flow.interrupt(failure)
      }
      return
    }
    if request.round == nil {
      guard let borrow = wordDisplayBorrow, borrow.request == request, borrow.delivered,
            borrow.isOpen, !borrow.closing,
            credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == wordDisplayEngine else {
        reply(request.failed("staleRead")); return
      }
      if let failure = borrow.currentFailure() {
        reply(request.failed(IOSWordDisplayBorrow.code(failure))); interruptWordDisplay(IOSWordDisplayBorrow.reason(failure)); return
      }
      do { try flow.beginQuizScope(request) }
      catch { reply(request.failed("staleRead")); return }
      quizAdvancePending = true
      borrow.end("continued") { [weak self] confirmed in
        self?.quizAdvancePending = false
        if confirmed { flow.continuedWords(request) }
        var value = request.fields; value["status"] = "retired"; value["cleanup"] = confirmed ? "settled" : "uncertain"
        reply(value)
      }
      return
    }
    guard flow.matchesQuiz(request) else { reply(request.failed("staleRead")); return }
    guard let borrow = wordDisplayBorrow, borrow.request == request else {
      guard !flow.quizReadAnswered else { reply(request.failed("staleRead")); return }
      handleWordDisplay(method, fields: fields, packet: packet, request: request, reply: reply)
      return
    }
    guard borrow.isOpen, !borrow.closing, borrow.delivered, flow.quizReadAnswered else {
      reply(request.failed("staleRead")); return
    }
    if let failure = borrow.currentFailure() {
      reply(request.failed(IOSWordDisplayBorrow.code(failure))); interruptWordDisplay(IOSWordDisplayBorrow.reason(failure)); return
    }
    quizAdvancePending = true
    borrow.end("continued") { [weak self] confirmed in
      guard let self else { reply(request.failed("unavailable")); return }
      self.quizAdvancePending = false
      guard confirmed else { reply(request.failed("cleanupUncertain")); flow.interrupt(.storage); return }
      do {
        guard let controller = self.recoveryPresenter else { throw IOSVaultFailure.cancelled }
        try flow.publishQuiz(controller.quizState(), advancing: true)
        if flow.isQuizReady {
          var next = IOSWordDisplayRequest(id: flow.id, generation: flow.generation, revision: flow.revision)
          next.round = Int64((flow.snapshot["round"] as? Int) ?? 0)
          self.handleWordDisplay(method, fields: fields, packet: packet, request: next) { value in
            if let failure = value as? [String: Any], failure["status"] as? String == "failed",
               let code = failure["code"] as? String { reply(request.failed(code)) }
            else { reply(value) }
          }
        } else {
          var value = flow.snapshot; value["status"] = "advanced"; value["cleanup"] = "settled"
          self.privacyCover.observeOperationSettlement()
          reply(value)
        }
      } catch {
        let failure = (error as? IOSVaultFailure) ?? .native
        reply(request.failed(IOSWordDisplayBorrow.code(failure))); flow.interrupt(failure)
      }
    }
  }

  private func handleWordDisplay(_ method: String, fields: [String: IOSCredentialWirePacket.Value],
                                 packet: IOSCredentialWirePacket, request supplied: IOSWordDisplayRequest? = nil,
                                 reply: @escaping (Any?) -> Void) {
    let absent = IOSWordDisplayRequest(id: String(repeating: "0", count: 64), generation: nil, revision: nil)
    guard let request = supplied ?? IOSWordDisplayRequest.parse(method, fields: fields, packet: packet) else {
      reply(absent.failed("invalidRequest")); return
    }
    if wordDisplayBorrow?.request == request,
       credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) != wordDisplayEngine {
      reply(request.failed("staleRead")); return
    }
    if wordDisplayBorrow?.request != request {
      guard wordDisplayBorrow?.isOpen != true, !wordDisplayCleanupFault else {
        reply(request.failed(wordDisplayCleanupFault ? "cleanupUncertain" : "busy")); return
      }
      let source = recoveryPresentationSource()
      let window = source?.viewIfLoaded?.window
      let scene = window?.windowScene
      let engine = credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
      let safe: () -> IOSVaultFailure? = { [weak self, weak source, weak window, weak scene] in
        guard let self, let source, let window, let scene, let messenger = self.credentialMessenger,
              ObjectIdentifier(messenger as AnyObject) == engine,
              self.recoveryPresentationSource() === source, source.viewIfLoaded?.window === window,
              window.windowScene === scene else { return .cancelled }
        guard !self.wordDisplayCleanupFault, !self.vault.hasCleanupFault,
              !self.recoveryAdmission.hasFault, !self.phraseAdmission.hasFault else { return .storage }
        guard self.lifecycleGate.ticketIfActive() != nil, self.protectedDataAvailable else { return .inactive }
        guard self.accountDisplayIsSafe else { return .screenCaptureActive }
        // A pre-existing global cover needs a public frame before Ready. Do
        // not open W there and make that same Ready permanently unsafe.
        guard !self.privacyCover.requiresCover else { return .inactive }
        if request.setup {
          guard request.round == nil ? self.setupFlow?.matchesWords(request) == true && self.setupFlow?.quizScopeActive != true :
            self.setupFlow?.matchesQuiz(request) == true else { return .cancelled }
        } else {
          guard self.phrasePresenter?.id == request.id, self.phrasePresenter?.readAuthorized == true,
                self.vault.phrasePresentationIsCurrent(id: request.id) else { return .cancelled }
        }
        return nil
      }
      if let failure = safe() { reply(request.failed(IOSWordDisplayBorrow.code(failure))); return }
      wordDisplayEngine = engine
      wordDisplayBorrow = IOSWordDisplayBorrow(workEffects: privateWorkEffects, request: request, safe: safe,
        read: { [weak self] completion in
          guard let self else { completion(.failure(.cancelled)); return }
          if request.setup {
            do {
              guard let controller = self.recoveryPresenter else { throw IOSVaultFailure.cancelled }
              self.setupFlow?.displayReadStarted(request)
              let packet = try request.round == nil ? controller.wordDisplayPacket(request) : controller.quizDisplayPacket(request)
              if request.round == nil { self.setupFlow?.deliveredWords(request) }
              completion(.success(packet))
            } catch {
              let failure = (error as? IOSVaultFailure) ?? .native
              if request.round != nil { self.setupFlow?.noteQuizFailure(failure) }
              completion(.failure(failure))
            }
          } else if let owner = self.phrasePresenter, owner.id == request.id { owner.consume(completion) }
          else { completion(.failure(.cancelled)) }
        }, cleanup: { [weak self] reason, complete in
          guard let self else { complete(false); return }
          if request.setup {
            guard let flow = self.setupFlow, flow.id == request.id, flow.generation == request.generation else {
              complete(false); return
            }
            self.recoveryPresenter?.retireWordDisplay()
            if reason == "continued" { complete(true); return }
            if reason == "suspended" {
              flow.suspendDisplay()
              self.recoveryPresenter?.suspendDisplay()
              complete(true)
              return
            }
            let failure = Self.wordDisplayFailure(reason)
            if flow.quizScopeActive {
              flow.noteQuizFailure(failure)
              if let confirmed = self.quizCleanupResult { complete(confirmed) }
              else { self.quizReadCleanup = complete; flow.interrupt(failure) }
              return
            }
            flow.interrupt(failure)
            flow.cancel { value in complete(value["code"] as? String != "vault_storage") }
          } else if let owner = self.phrasePresenter, owner.id == request.id {
            owner.close { outcome in if case .success = outcome { complete(true) } else { complete(false) } }
          } else { complete(!self.phraseAdmission.hasFault && !self.vault.hasCleanupFault) }
        }, settled: { [weak self] confirmed in
          guard let self else { return }
          if !confirmed { self.wordDisplayCleanupFault = true }
          self.privacyCover.observeWordSettlement()
        })
      guard wordDisplayBorrow != nil else { reply(request.failed("busy")); return }
      if request.round != nil { wordDisplayBorrow?.observe { _ in } }
    }
    guard let borrow = wordDisplayBorrow else { reply(request.failed("staleRead")); return }
    if method.hasSuffix(".awaitTerminal") { borrow.observe(reply) }
    else { borrow.consume(reply) }
  }

  private func readAutoLockDelay() throws -> Int {
    #if DEBUG
    if let testAutoLockStore { return try testAutoLockStore.readAutoLockDelay() }
    #endif
    return try presentationStore.readAutoLockDelay()
  }

  private func writeAutoLockDelay(_ seconds: Int) throws {
    #if DEBUG
    if let testAutoLockStore { try testAutoLockStore.writeAutoLockDelay(seconds); return }
    #endif
    try presentationStore.writeAutoLockDelay(seconds)
  }

  func didEnterBackground() {
    precondition(Thread.isMainThread)
    let allScenesBackground: Bool
    #if DEBUG
    if let testAllScenesBackground { allScenesBackground = testAllScenesBackground() }
    else { allScenesBackground = Self.allScenesBackground }
    #else
    allScenesBackground = Self.allScenesBackground
    #endif
    guard allScenesBackground else { return }
    // Failure is strict immediate lock, never a silently restored grace default.
    let delay = Result { try readAutoLockDelay() }
    autoLock.didEnterBackground(delaySeconds: try? delay.get()) { self.retireSensitiveState() }
    if case .failure = delay { autoLock.lockImmediately() }
    // Retirement has enqueued its cleanup; the drain check queues behind it.
    holdBackgroundRetirement()
  }

  /// Background retirement hands Rust cleanup and Lock to async workers. Ask
  /// iOS to defer suspension until they settle; a grace-period Lock is not held.
  private func holdBackgroundRetirement() {
    precondition(Thread.isMainThread)
    guard backgroundRetirementTask == .invalid else { return }
    let expire: () -> Void = { [weak self] in self?.endBackgroundRetirement() }
    #if DEBUG
    let task = testBeginBackgroundTask?(expire) ?? UIApplication.shared.beginBackgroundTask(
      withName: "VaultBackgroundRetirement", expirationHandler: expire)
    #else
    let task = UIApplication.shared.beginBackgroundTask(
      withName: "VaultBackgroundRetirement", expirationHandler: expire)
    #endif
    guard task != .invalid else { return }
    backgroundRetirementTask = task
    observeBackgroundRetirementDrain()
  }

  /// Every owner retired above stays pending until its exact cleanup receipt.
  private var backgroundRetirementPending: Bool {
    sessionLifecycleFenceQueued || sessionLockTask != nil || sessionLockInFlight || walletAttempt != nil ||
      walletPasscodeChange != nil || biometricSettings != nil || vault.isBusy ||
      recoveryAdmission.isBusy || setupFlow?.isTerminal == false ||
      phraseAdmission.isBusy || passphraseAdmission.isBusy ||
      signingRounds.hasOwner || addressScans.hasOwner || unifiedScans.hasOwner
  }

  /// Each check first drains work already queued on the Rust worker.
  private func observeBackgroundRetirementDrain() {
    rustQueue.async {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.backgroundRetirementTask != .invalid else { return }
        if self.backgroundRetirementPending {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.observeBackgroundRetirementDrain()
          }
        } else {
          self.endBackgroundRetirement()
        }
      }
    }
  }

  private func endBackgroundRetirement() {
    precondition(Thread.isMainThread)
    let task = backgroundRetirementTask
    guard task != .invalid else { return }
    backgroundRetirementTask = .invalid
    #if DEBUG
    if let testEndBackgroundTask { testEndBackgroundTask(task); return }
    #endif
    UIApplication.shared.endBackgroundTask(task)
  }

  private static var allScenesBackground: Bool {
    let scenes = UIApplication.shared.connectedScenes
    return !scenes.contains { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive } &&
      (!scenes.isEmpty || UIApplication.shared.applicationState == .background)
  }

  func resetSensitiveState() {
    installCredentialCover()
    autoLock.lockImmediately()
    retireSensitiveState()
  }

  private func retireSensitiveState() {
    installCredentialCover()
    privateWorkEffects.applyRetirements()
    addressScans.applyRetirements()
    multiWalletMutationLock.lock()
    credentialBackgroundEpoch &+= 1
    multiWalletMutationLock.unlock()
    revokeQrKeepAwake()
    connectionPath.didBecomeInactive()
    scanPreviewPresentation.clearAll()
    // Close the admission gate before waiting on the Rust queue. Native work
    // already queued for the old generation will be rejected before dispatch.
    lifecycleGate.didBecomeInactive()
    interruptNativeReset()
    multiWalletForegroundResumePending = false
    sessionLockForegroundRetryPending = false
    let qrRevoked = qrPresentation?.revokeAll() == true
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if qrRevoked { IOSAppE2E.recordPresentationSnapshot(action: "background") }
    else { IOSAppE2E.recordPresentationBackgroundIfPending() }
    #endif
    cameraPermission.interrupt()
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = privateWorkEffects.hasWork || phraseAdmission.unavailable || passphraseAdmission.unavailable || signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault || cameraAdmissions.hasOwner
    // Invalidate protected retrieval before waiting on Rust. Authentication runs
    // on its own worker, so this queue never waits on a Keychain prompt.
    vault.didEnterBackground(allowIdleReset: !externalOwner)
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let recordSigningRoundBackgroundDrain = {
      var passphraseContext = vault_passphrase_context_status()
      let passphraseContextStatus = passphraseContext.status
      let passphraseContextKind = passphraseContext.kind
      withUnsafeMutableBytes(of: &passphraseContext) {
        _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
      }
      IOSAppE2E.recordSigningRoundBackgroundDrain(
        ownerPresent: self.signingRounds.hasOwner,
        cleanupFault: self.signingRounds.hasCleanupFault,
        passphraseContextStatus: passphraseContextStatus,
        passphraseContextKind: passphraseContextKind)
    }
    if IOSAppE2E.waitsForSigningRoundBackgroundDrain {
      vault.cancel { _ in
        recordSigningRoundBackgroundDrain()
        IOSAppE2E.postSigningRoundBackgroundDrainComplete()
      }
    } else {
      recordSigningRoundBackgroundDrain()
    }
    #endif
  }

  func willResignActive() {
    let priorCoverReason = wordCoverReason
    if wordCoverReason == nil { wordCoverReason = "suspended" }
    defer { wordCoverReason = priorCoverReason }
    interruptWordDisplay(wordCoverReason!)
    recoveryPresenter?.suspendRestoreWakeHold()
    privacyCover.require(republish: lifecycleGate.foregroundActive)
    autoLock.didResignActive()
    privateWorkEffects.applyRetirements()
    addressScans.applyRetirements()
    revokeQrKeepAwake()
    connectionPath.didBecomeInactive()
    scanPreviewPresentation.clearAll()
    cameraPermission.willResignActive()
    lifecycleGate.didBecomeInactive()
    multiWalletForegroundResumePending = false
    sessionLockForegroundRetryPending = false
    let qrRevoked = qrPresentation?.revokeAll() == true
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if qrRevoked { IOSAppE2E.recordPresentationSnapshot(action: "inactive") }
    #endif
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = phraseAdmission.unavailable || passphraseAdmission.unavailable || signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault || cameraAdmissions.hasOwner
    // Temporary inactivity (for example Control Center) keeps native setup
    // behind the privacy cover. Actual background retires it in resetSensitiveState().
    vault.willResignActive(allowIdleReset: !externalOwner, preserveAdmittedOperation: privateWorkEffects.hasLiveWork)
    unifiedScans.didBecomeInactive()
  }

  func didBecomeActive() {
    bindPrivacyWindow()
    autoLock.didBecomeActive()
    connectionPath.didBecomeActive()
    lifecycleGate.didBecomeActive()
    credentialOperations.resume()
    recoveryPresenter?.resume()
    multiWalletForegroundResumePending = true
    sessionLockForegroundRetryPending = sessionLockPending && !userLockRetryIsRequired()
    startMultiWalletBackgroundLockAttemptIfIdle()
    resumeCustodyIfReady()
  }

  private func resumeCustodyIfReady() {
    precondition(Thread.isMainThread)
    // Foreground can precede protected-data readiness or the Rust Lock drain.
    // Retain this foreground's wake-up until both are ready. Inactivity clears
    // it, so a late OS notification cannot reopen a retired foreground.
    guard multiWalletForegroundResumePending,
          !sessionLifecycleFenceQueued, !sessionLockPending, !autoLock.requiresCover,
          lifecycleGate.ticketIfActive() != nil else { return }
    multiWalletForegroundResumePending = false
    resumeCustodyAfterBackgroundLock()
  }

  private func resumeCustodyAfterBackgroundLock() {
    precondition(Thread.isMainThread)
    vault.didBecomeActive()
    privacyCover.require(republish: true)
    biometricSettings?.resume()
    cameraPermission.didBecomeActive()
    if lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe {
      unifiedScans.didBecomeActive()
      unifiedScans.restoreSelectedRequestKeepAwake {
        signingRounds.restoreKeepAwake(begin: requestKeepAwake.begin(id:))
      }
    }
    NotificationCenter.default.post(name: Self.custodyResumed, object: nil)
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    IOSAppE2E.verifySigningRoundBackgroundDrainOnForeground()
    #endif
  }

  func revokeAccountDisplay(cancelPending: Bool) {
    precondition(Thread.isMainThread)
    let revokedId = accountDisplayId ?? (cancelPending ? accountRevealId : nil)
    if let revokedId {
      accountRevealObservation = nil
      _ = qrPresentation?.end(id: revokedId)
    }
    if cancelPending, let id = accountRevealId { beginAccountCleanup(id) }
    if let revokedId {
      channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "account", "id": revokedId])
    }
  }

  enum PrivacyRevocationCause { case capture, screenshot }

  /// Screenshot termination names its own cause so Flutter never describes a
  /// screenshot as recording or mirroring.
  func revokePrivatePresentation(cause: PrivacyRevocationCause = .capture) {
    // Delivered words take the scene's exposure path first; an undelivered
    // word owner retired here was not recorded or mirrored.
    wordCoverReason = cause == .screenshot ? "interrupted" : "capture"
    defer { wordCoverReason = nil }
    privacyCover.require(republish: true)
    extraWordInput?.close()
    credentialOperations.revoke(reason: cause == .screenshot ? "screenshot" : "capture")
    walletPasscodeChange?.cancel()
    if setupFlow?.isPublicChoice == true {
      setupFlow?.interrupt(cause == .screenshot ? .screenshotTaken : .screenCaptureActive)
    }
    revokePrivatePresentation(closePhrase: true)
    biometricSettings?.revoke()
  }

  /// A capture-trait transition may arrive during the exact phrase OS handoff.
  /// Every other private owner retains its existing strict interruption policy.
  func captureProtectionChanged() {
    wordCoverReason = "capture"
    defer { wordCoverReason = nil }
    if !accountDisplayIsSafe {
      privacyCover.require(republish: true)
      extraWordInput?.close()
      credentialOperations.revoke(reason: "capture")
      walletPasscodeChange?.cancel()
    }
    // Secret editors retain their own OS-prompt inactivity handling. Public
    // Lock still owns admission, and active capture revokes that exact owner.
    if setupFlow?.isPublicChoice == true,
       UIApplication.shared.applicationState == .active, !accountDisplayIsSafe {
      setupFlow?.interrupt(.screenCaptureActive)
    }
    revokePrivatePresentation(closePhrase: false)
    if !accountDisplayIsSafe { wordDisplayBorrow?.end("capture") }
    biometricSettings?.captureProtectionChanged()
  }

  func resumeCredentialVisualProtectionIfSafe() {
    precondition(Thread.isMainThread)
    guard accountDisplayIsSafe, lifecycleGate.ticketIfActive() != nil else { return }
    privacyCover.require(republish: true)
  }

  private func revokePrivatePresentation(closePhrase: Bool) {
    revokeQrKeepAwake()
    scanPreviewPresentation.clearAll()
    precondition(Thread.isMainThread)
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let unifiedRequest = unifiedScans.ownsSelected(.request)
    let unifiedAddress = unifiedScans.ownsSelected(.address)
    revokeUnifiedScan()
    if !unifiedRequest { signingRounds.interrupt() }
    if !unifiedAddress { addressScans.interrupt() }
    revokeAccountDisplay(cancelPending: true)
    if closePhrase { phrasePresenter?.close() }
    extraWordInput?.close()
  }

  private func revokeUnifiedScan() {
    guard let id = unifiedScans.currentId else { return }
    channel?.invokeMethod(
      "privacyRevoked",
      arguments: ["version": 1, "kind": "unifiedScan", "id": id])
    unifiedScans.interrupt()
  }

  private func retireScanRoot(_ root: IOSVaultStorageGate.Owner) {
    privacyCover.require()
    guard root.belongs(to: storageGate), !storageGate.hasForeignOwner(root) else {
      root.block(); root.privateWork?.fault(); privacyCover.require(); return
    }
    revokeQrKeepAwake()
    revokeUnifiedScan()
    signingRounds.interrupt()
    addressScans.interrupt()
  }

  private func revokeQrKeepAwake() {
    _ = requestKeepAwake.revokeAll()
    idlePreferences.revokePresentations()
  }

  private func beginAccountCleanup(_ id: String) {
    let root = accountStorageOwner
    accountRevealId = nil
    accountCleanup.reserve(id)
    vault.cancel { cleanup in
      if case .failure = cleanup { root?.block(); self.recoveryAdmission.latchFault() }
      self.accountCleanup.finish(id, cleanup)
      self.notifyPrivacyCoverMayBeRemovedIfSafe()
    }
  }

  private var accountDisplayIsSafe: Bool {
    #if DEBUG
    if let testPresentationSafe { return testPresentationSafe() }
    #endif
    guard let view = recoveryPresentationSource()?.viewIfLoaded,
          let scene = view.window?.windowScene, scene.activationState == .foregroundActive else { return false }
    if #available(iOS 17.0, *) { return view.traitCollection.sceneCaptureState == .inactive }
    return !scene.screen.isCaptured
  }

  private func bindPrivacyWindow() {
    let next = recoveryPresentationSource()?.viewIfLoaded?.window
    guard privacyWindow !== next else { return }
    credentialOperations.revoke(reason: "detached")
    retireWalletCredentialWork()
    if setupFlow?.isTerminal == false { setupFlow?.interrupt(.recoveryInterrupted) }
    wordDisplayBorrow?.end("interrupted")
    phrasePresenter?.interrupt()
    privacyWindow = next
    privacyCover.require(republish: true)
  }

  private static let credentialStartMethods: Set<String> = [
    "vaultInspect", "configureVaultBiometrics", "configureVaultSigningSettings",
    "launchVaultPasscodeChange", "launchVaultRetirement", "launchPhraseView",
    "revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount",
    "finishSharedSpend", "continueSetupFlow", "networkSwitch",
  ]
  /// Account QR with or without Quantum storage keys, My address and its
  /// Quantum-Safe view share one private display owner.
  private static let accountRevealMethods: Set<String> = [
    "revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount",
  ]

  private func handle(_ incoming: FlutterMethodCall, result: @escaping FlutterResult) {
    guard !sessionDeliveryFailed else {
      result(Self.flutterError(code: "vault_storage", message: "Session state is unavailable.")); return
    }
    let expectedMessenger = credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
    // Report native cleanup uncertainty before any protected admission. Public
    // methods are still classified independently by the Rust context checker.
    if sessionNativeCleanupFault { _ = sessionSnapshot.fields(nativeFault: true) }
    let decision: IOSSessionSnapshot.Decision
    switch sessionSnapshot.contextCheck(stage: 1, method: incoming.method, arguments: incoming.arguments) {
    case .success(let accepted): decision = accepted
    case .failure(let failure):
      if case .storage = failure { sessionDeliveryDidFail() }
      result(contextError(failure, completion: false)); return
    }
    var fields = incoming.arguments as? [String: Any]
    if decision.required {
      fields?.removeValue(forKey: "contextKind")
      fields?.removeValue(forKey: "contextGeneration")
    }
    let call = decision.required ? FlutterMethodCall(methodName: incoming.method, arguments: fields) : incoming
    func observeContext(_ reply: @escaping FlutterResult) -> FlutterResult {
      return { [weak self] value in
        guard let self else { return }
        guard self.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == expectedMessenger else {
          reply(Self.flutterError(code: "vault_inactive", message: "The host engine changed.")); return
        }
        if value is FlutterError || value as AnyObject === FlutterMethodNotImplemented as AnyObject { reply(value); return }
        if self.sessionNativeCleanupFault { _ = self.sessionSnapshot.fields(nativeFault: true) }
        switch self.sessionSnapshot.contextCheck(stage: 2, method: incoming.method,
          arguments: incoming.arguments, reply: value) {
        case .failure(let failure):
          if case .storage = failure { self.sessionDeliveryDidFail() }
          reply(self.contextError(failure, completion: true))
        case .success(let checked):
          if let context = checked.context, var payload = value as? [String: Any] {
            payload["context"] = context.fields
            reply(payload)
          } else { reply(value) }
        }
      }
    }
    guard Self.credentialStartMethods.contains(call.method) else {
      handlePurpose(call, result: observeContext(result)); return
    }
    guard var fields = call.arguments as? [String: Any],
          let operation = fields.removeValue(forKey: "operation") as? String,
          IOSCredentialOperationOwner.validID(operation) else {
      result(Self.flutterError(code: "invalid_argument", message: "Invalid credential operation.")); return
    }
    let arguments: Any?
    if call.method == "configureVaultBiometrics" {
      guard IOSPresentationRequest.read(fields) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid biometric settings request.")); return
      }
      arguments = nil
    } else { arguments = fields }
    let parentID = fields["id"] as? String
    let method = call.method
    let engine = credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
    let root = recoveryPresentationSource()
    let window = root?.viewIfLoaded?.window
    let current = { [weak self, weak root, weak window] in
      guard let self, let root, let window,
            let messenger = self.credentialMessenger else { return false }
      return ObjectIdentifier(messenger as AnyObject) == engine &&
        self.recoveryPresentationSource() === root && root.viewIfLoaded?.window === window
    }
    guard credentialOperations.operationID == nil else {
      if method == "finishSharedSpend", let parentID {
        result(Self.sharedSpendError(id: parentID, failure: .busy))
      } else { result(Self.flutterError(code: "vault_busy", message: "Credential work is already active.")) }
      return
    }
    guard credentialOperations.begin(id: operation, current: current, cancel: { [weak self] allowRewind, reason in
      guard let self, self.credentialOperations.operationID == operation else { return false }
      return self.cancelCredentialOperation(method: method, parentID: parentID, allowRewind: allowRewind, reason: reason)
    }, reply: result) else { return }
    let purposeResult: FlutterResult = { [weak self] value in
      guard let self else { return }
      if Self.accountRevealMethods.contains(method),
         let payload = value as? [String: Any], let id = payload["id"] as? String {
        guard current(), !self.credentialOperations.isRevoked, let session = try? self.multiWallet.selectionSession(),
              self.accountDisplayId == id else {
          self.handlePurpose(FlutterMethodCall(methodName: "cancelAccountReveal", arguments: ["version": 1, "id": id])) { closed in
            let failure = closed is FlutterError ? closed : Self.flutterError(
              code: "vault_cancelled", message: "Account reveal was interrupted.")
            self.credentialOperations.complete(id: operation, value: failure)
            self.privacyCover.observeOperationSettlement()
          }
          return
        }
        self.accountRevealObservation = (id, payload, { [weak self] in
          current() && (try? self?.multiWallet.selectionSession()) == session
        })
        self.credentialOperations.complete(id: operation, value: nil)
      } else {
        let payload = value as? [String: Any]
        let rewound = method == "continueSetupFlow" && self.credentialOperations.isRevoked &&
          (payload?["status"] as? String == "rewound" || payload?["phase"] as? String == "lockChoice")
        self.credentialOperations.complete(id: operation, value: value, cancelledChild: rewound)
      }
      self.privacyCover.observeOperationSettlement()
    }
    handlePurpose(FlutterMethodCall(methodName: method, arguments: arguments), result: observeContext(purposeResult))
  }

  private func cancelCredentialOperation(method: String, parentID: String?, allowRewind: Bool, reason: String?) -> Bool {
    if allowRewind, reason == nil {
      if method == "launchVaultPasscodeChange", walletPasscodeChangeRequestId == parentID,
         walletPasscodeChange?.rewindConfirmation() == true,
         let operation = credentialOperations.operationID, let parentID {
        walletPasscodeChangeReply = nil
        credentialOperations.complete(id: operation,
          value: ["version": 1, "id": parentID, "status": "rewound"], cancelledChild: true)
        return true
      }
      if method == "continueSetupFlow", let flow = setupFlow, flow.id == parentID,
         flow.canRewindCredentialChild, let recovery = recoveryPresenter {
        if credentialPrompt?.purpose == .confirm, recovery.rewindCredentialConfirmation() {
          flow.completeCredentialRewind()
          return true
        }
        if credentialPrompt?.purpose == .set, recovery.returnCredentialChildToChoice() { return true }
      }
    }
    switch method {
    case "vaultInspect": walletAttempt?.cancel()
    case "launchVaultPasscodeChange":
      if walletPasscodeChangeRequestId == parentID {
        if reason == "expired", walletPasscodeChange?.grantExpired == true {
          walletPasscodeChange?.expireAtDeadline()
        }
        else { walletPasscodeChange?.cancel() }
      }
    case "launchVaultRetirement":
      if walletAttemptRequestId == parentID { walletAttempt?.cancel() }
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      walletAttempt?.cancel(); biometricSettings?.revoke()
    case "networkSwitch":
      selectedAuthorizationPresenter.cancel()
    case "continueSetupFlow":
      let failure: IOSVaultFailure
      switch reason {
      case "capture": failure = .screenCaptureActive
      case "screenshot": failure = .screenshotTaken
      case "expired": failure = .expired
      case nil: failure = .cancelled
      default: failure = .recoveryInterrupted
      }
      setupFlow?.interrupt(failure)
    case "launchPhraseView":
      if let parentID {
        if let phrase = phrasePresenter, phrase.id == parentID {
          if reason == nil { phrase.close() }
          else {
            phrase.interrupt(reason == "capture" ? .screenCaptureActive : reason == "screenshot" ? .screenshotTaken :
              reason == "expired" ? .expired : .phraseInterrupted)
          }
        }
        else { vault.closePhrase(id: parentID) { _ in } }
      }
    case "finishSharedSpend":
      // The credential result rolls back its exact signing lease before the
      // review resumes. Terminal exits keep the parent until that callback drains.
      if !allowRewind || reason != nil { signingRounds.interrupt() }
    case "revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount":
      guard let parentID else { return false }
      handlePurpose(FlutterMethodCall(
        methodName: "cancelAccountReveal",
        arguments: ["version": 1, "id": parentID])) { _ in }
    default: break
    }
    return false
  }

  private func handlePurpose(_ call: FlutterMethodCall, result originalResult: @escaping FlutterResult) {
    let result = securityLogObserver.wrap(call, original: originalResult)
    if securityLogObserver.handle(call, result: result) { return }

    if call.method == "autoLockRead" || call.method == "autoLockSet" {
      let requested = call.method == "autoLockSet" ? IOSPresentationRequest.autoLockSet(call.arguments) : nil
      guard call.method == "autoLockRead" ? IOSPresentationRequest.read(call.arguments) : requested != nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid auto-lock request.")); return
      }
      do {
        if let requested { try writeAutoLockDelay(requested) }
        result(["version": 1, "delaySeconds": try readAutoLockDelay()])
      } catch {
        autoLock.lockImmediately()
        result(Self.flutterError(code: "auto_lock_unavailable", message: "Auto-lock setting is unavailable."))
      }
      return
    }

    if call.method == "startConnectionPath" || call.method == "stopConnectionPath" {
      guard let request = IOSConnectionPathRequest.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid connection path request.")); return
      }
      if call.method == "startConnectionPath" {
        connectionPath.start(request) { result($0) }
      } else {
        connectionPath.stop(request)
        result(nil)
      }
      return
    }
    bootstrapExperimentalSettings()
    if IOSApplicationSettingsLauncher.route(call, open: { url, completion in
      UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }, result: result) { return }
    if handleSelectedWalletAvatar(call, result: result) { return }
    switch call.method {
    case "readScreenLockAdvice":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid connection settings request.")); return
      }
      result(IOSScreenLockAdvice.read())
    case "startUnifiedScan":
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSFirstScanProbe.record("unifiedStartRequested", ["phase": "starting"])
      #endif
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments), let purpose = request.purpose else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified scan.")); return
      }
      guard !vault.hasCleanupFault,
            !signingRounds.hasCleanupFault,
            !addressScans.hasCleanupFault, !unifiedScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault,
            !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Unified scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        let code = lifecycleGate.ticketIfActive() == nil || !accountDisplayIsSafe
          ? "vault_inactive" : "vault_camera_permission"
        result(Self.flutterError(code: code, message: "Private camera is unavailable now.")); return
      }
      switch unifiedScans.start(id: request.id, purpose: purpose) {
      case .success(let value):
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSFirstScanProbe.record("unifiedStartReturned", ["phase": "scanning"])
        #endif
        result(value)
      case .failure(let failure):
        result(Self.flutterError(failure: failure, message: "Unified scan did not start."))
      }
    case "adoptUnifiedScan":
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSFirstScanProbe.record("unifiedAdoptRequested", ["phase": "adopting"])
      #endif
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified scan acknowledgement.")); return
      }
      unifiedScans.acknowledgeHidden(request) { outcome in
        switch outcome {
        case .success(let value):
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordUnifiedHiddenForE2E(value)
          #endif
          result(value)
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "Unified scan handoff did not complete."))
        }
      }
    case "readSelectedScanState", "consumeSelectedScanState":
      guard let request = IOSSelectedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid selected scan observation.")); return
      }
      if request.method == .read {
        let value = unifiedScans.readSelected(request)
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSFirstScanProbe.recordSelectedReply("selectedScanRead", value)
        #endif
        result(value)
      } else if let value = unifiedScans.consumeSelected(request) {
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSFirstScanProbe.recordSelectedReply("selectedScanConsumed", value)
        #endif
        result(value)
      } else {
        result(Self.flutterError(code: "vault_cancelled", message: "Selected scan is no longer current."))
      }
    case "acknowledgeUnifiedScanSelection":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified selection acknowledgement.")); return
      }
      switch unifiedScans.acknowledgeSelection(request) {
      case .success(let value):
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSAppE2E.recordUnifiedSelectionForE2E()
        #endif
        result(value)
      case .failure(let failure):
        result(Self.flutterError(failure: failure, message: "Unified selection was not current."))
      }
    case "acknowledgeScanPresentation":
      guard let command = IOSScanPresentationCommand.parse(call.arguments),
            lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid scan presentation.")); return
      }
      let ready = command.selection == "request"
        ? signingRounds.isPresentationReady(id: command.id, handle: command.handle)
        : addressScans.isPresentationReady(id: command.id, handle: command.handle)
      guard (ready || unifiedScans.hasRetainedPresentationCleanup(command)),
            unifiedScans.acknowledgePresentation(command) else {
        result(Self.flutterError(code: "vault_cancelled", message: "Scan presentation is no longer current.")); return
      }
      let value: [String: Any] = ["version": 1, "id": command.id, "handle": command.handle,
                                  "selection": command.selection, "status": "hidden"]
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSAppE2E.recordSourcePartRootAcknowledgement(value)
      #endif
      result(value)
    case "cancelUnifiedScan":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified scan cancellation.")); return
      }
      result(unifiedScans.cancel(request))
    case "acknowledgeUnifiedScanCancelledHidden":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified cleanup acknowledgement.")); return
      }
      unifiedScans.acknowledgeCancelledHidden(request) { outcome in
        switch outcome {
        case .success(let value):
          self.notifyPrivacyCoverMayBeRemovedIfSafe()
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordSourcePartRootAcknowledgement(value)
          #endif
          result(value)
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "Unified cleanup was not confirmed."))
        }
      }
    case "oneTimeAddressVerificationRead":
      guard let setting = experimentalSetting(call.method), IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid experimental setting read.")); return
      }
      result(Self.experimentalResponse(rustAdmission.withPolicyBarrier { setting.read() }, setting.preference))
    case "oneTimeAddressVerificationSet":
      guard let setting = experimentalSetting(call.method),
            let enabled = IOSPresentationRequest.experimentalSet(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid experimental setting write.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Return to the app before changing this setting.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Finish the current task before changing this setting.")); return
      }
      // Main-thread owners cannot enter while this synchronous transaction holds
      // the same Rust admission barrier used by disclosure and signing work.
      let observation = rustAdmission.withPolicyBarrier { setting.set(enabled) }
      result(Self.experimentalResponse(observation, setting.preference))
    case "appVersion":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "App version takes no arguments.")); return
      }
      result(IOSAppVersionMetadata.payload(
        name: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
        supportedNetworkUpgrade: IOSAppVersionMetadata.supportedUpgrade()))
    case "readVaultUnlockSettings":
      guard call.arguments == nil, lifecycleGate.ticketIfActive() != nil,
            !custodyUnavailable else {
        result(Self.flutterError(code: "vault_busy", message: "Unlock settings are unavailable now.")); return
      }
      do {
        let identity = try multiWallet.selectedCredentialIdentity()
        let biometricEnabled = try IOSVaultBiometrics.shared.isEnabled(identity)
        guard try multiWallet.selectedCredentialIdentity() == identity else {
          throw IOSVaultFailure.cancelled
        }
        result([
          "version": 1,
          "method": identity.method == .pin ? "pin" : "password",
          "biometricName": IOSVaultBiometrics.displayName(),
          "biometricEnabled": biometricEnabled,
          "biometricAvailable": IOSVaultBiometrics.isAvailable()
        ])
      } catch {
        result(Self.flutterError(code: "vault_unavailable", message: "The selected vault is unavailable."))
      }
    case "readVaultSigningSettings":
      guard call.arguments == nil, lifecycleGate.ticketIfActive() != nil,
            !custodyUnavailable else {
        result(Self.flutterError(code: "vault_busy", message: "Signing settings are unavailable now.")); return
      }
      do {
        let selectedSession = try multiWallet.selectionSession()
        let identity = try multiWallet.selectedCredentialIdentity()
        let settings = try IOSVaultBiometrics.shared.signingSettings(identity)
        guard try multiWallet.selectionSession() == selectedSession,
              try multiWallet.selectedCredentialIdentity() == identity else {
          throw IOSVaultFailure.cancelled
        }
        result([
          "version": 1,
          "method": identity.method == .pin ? "pin" : "password",
          "biometricName": IOSVaultBiometrics.displayName(),
          "biometricEnabled": settings.biometricEnabled,
          "biometricAvailable": IOSVaultBiometrics.isAvailable(),
          "policy": settings.policy.wireValue
        ])
      } catch {
        result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
          message: "Signing settings could not be read."))
      }
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      let requestedPolicy: IOSSigningAuthorizationPolicy?
      if call.method == "configureVaultSigningSettings" {
        guard let parsed = IOSSigningAuthorizationPolicy.request(call.arguments) else {
          result(Self.flutterError(code: "invalid_argument", message: "Invalid signing setting.")); return
        }
        requestedPolicy = parsed
      } else {
        guard call.arguments == nil else {
          result(Self.flutterError(code: "invalid_argument", message: "Biometric settings take no arguments.")); return
        }
        requestedPolicy = nil
      }
      guard lifecycleGate.ticketIfActive() != nil,
            biometricSettings == nil,
            !custodyUnavailable, walletAttempt == nil, walletPasscodeChange == nil,
            let presenter = recoveryPresentationSource(),
            presenter.viewIfLoaded?.window != nil,
            presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Biometric settings are unavailable now.")); return
      }
      var directOwner: IOSVaultStorageGate.Owner?
      var directUse: IOSVaultStorageGate.Use?
      let authorizationLifetime = WalletAuthorizationDeadline()
      if requestedPolicy == nil {
        do {
          let owner = try storageGate.reserveOwner()
          directOwner = owner
          directUse = try owner.acquireUse()
          guard bindWalletWork(owner) else { directUse?.close(); owner.close(); throw IOSVaultFailure.busy }
          authorizationLifetime.beginBiometricSettings()
          credentialOperations.didAdmitSecurityOwner()
        } catch {
          directOwner?.close()
          result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
            message: "Biometric settings are unavailable now.")); return
        }
      }
      let identity: IOSWalletCredentialIdentity
      let selectedSession: IOSWalletSelectionSession
      do {
        identity = try multiWallet.selectedCredentialIdentity()
        selectedSession = try multiWallet.selectionSession()
      } catch {
        directUse?.close(); directOwner?.close()
        result(Self.flutterError(code: "vault_storage", message: "The selected vault is unavailable.")); return
      }
      let mutation = selectedAuthorizationMutationTicket()
      let backgroundEpoch = credentialBackgroundEpoch
      let provider = biometricSettingsProvider
      let startSettings: (IOSVaultStorageGate.Owner, IOSVaultStorageGate.Use, Data?, TimeInterval) -> Void = {
        settingsOwner, settingsUse, authorization, deadline in
        let policyUpdate: ((@escaping () -> Bool) throws -> Void)?
        if let requestedPolicy {
          policyUpdate = { current in
            try IOSVaultBiometrics.shared.setSigningPolicy(
              requestedPolicy, identity: identity, current: current)
          }
        } else { policyUpdate = nil }
        let operation = IOSBiometricSettingsOperation(
          owner: settingsOwner, use: settingsUse, identity: identity,
          lifetime: authorizationLifetime, deadline: deadline,
          presenter: presenter, worker: self.rustQueue, provider: provider,
          selectionIsCurrent: { [weak self] in
            guard let self else { return false }
            self.multiWalletMutationLock.lock()
            let sameEpoch = self.credentialBackgroundEpoch == backgroundEpoch
            self.multiWalletMutationLock.unlock()
            return sameEpoch && self.selectedAuthorizationIsCurrent(mutation, selectedSession: selectedSession) &&
              (try? self.multiWallet.selectedCredentialIdentity()) == identity
          },
          foregroundAdmission: { [weak self] in self?.lifecycleGate.ticketIfActive() != nil },
          signingPolicyUpdate: policyUpdate,
          authorization: authorization,
          releaseAuthorization: { [multiWallet = self.multiWallet] in try multiWallet.releasePending($0) },
          presentCredential: { [weak self, weak presenter] prompt, current in
            guard let self, let presenter else { throw IOSVaultFailure.cancelled }
            try self.requestCredential(prompt, from: presenter, current: current)
          },
          fallbackAttempt: requestedPolicy == nil ? { [multiWallet = self.multiWallet] pin, current in
            try multiWallet.authorizeBiometricRemoval(pin: pin, identity: identity,
              selectedSession: selectedSession, current: { settingsUse.isCurrent && current() })
          } : nil)
        self.biometricSettings = operation
        operation.start { [weak self, weak operation] configured in
          guard let self else {
            result(Self.biometricSettingsResponse(.failure(.storage))); return
          }
          if self.biometricSettings === operation { self.biometricSettings = nil }
          result(Self.biometricSettingsResponse(configured))
          if self.requiresPrivacyCover {
            NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
          }
          self.notifyPrivacyCoverMayBeRemovedIfSafe()
        }
      }
      if requestedPolicy == nil {
        guard let directOwner, let directUse,
              let deadline = authorizationLifetime.successfulAttemptDeadline else {
          directUse?.block(); directUse?.close(); directOwner?.close()
          result(Self.biometricSettingsResponse(.failure(.storage))); return
        }
        startSettings(directOwner, directUse, nil, deadline)
      } else {
        // Signing-policy changes retain fresh credential + enrolled factor.
        beginWalletAttempt(
          kind: .oldPasscode, purpose: .authorize, from: presenter,
          credentialAttemptStarted: authorizationLifetime.beginCredentialAttempt,
          retainOwnershipWhen: { $0.outcome == .ok && $0.continuation.count == 32 }
        ) { outcome, settingsOwner, settingsUse in
          guard case .success(let attempt) = outcome, attempt.outcome == .ok,
                attempt.continuation.count == 32,
                let settingsOwner, let settingsUse else {
            authorizationLifetime.close()
            switch outcome {
            case .failure(let failure): result(Self.biometricSettingsResponse(.failure(failure)))
            default: result(["version": 1, "status": "cancelled"])
            }
            return
          }
          guard let deadline = authorizationLifetime.successfulAttemptDeadline else {
            authorizationLifetime.close(); settingsUse.close(); settingsOwner.close()
            result(["version": 1, "status": "cancelled"]); return
          }
          // Even a revoked token must drain through the settings owner.
          // Closing the lifetime prevents preparation from publishing policy.
          if self.credentialOperations.isRevoked || self.credentialBackgroundEpoch != backgroundEpoch {
            authorizationLifetime.close()
          }
          startSettings(settingsOwner, settingsUse, attempt.continuation, deadline)
        }
      }
    case "launchVaultRetirement", "cancelVaultRetirement":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet removal request.")); return
      }
      if call.method == "cancelVaultRetirement" {
        guard let flow = walletAttempt, case .delete? = walletAttemptKind,
              walletAttemptRequestId == id else {
          result(["version": 1, "id": id, "status": "absent"])
          return
        }
        flow.cancelReporting { outcome in
          switch outcome {
          case .success(let attempt) where attempt.outcome == .ok:
            self.qrPresentation?.revokeAll()
            self.responseDisplayId = nil
            self.accountDisplayId = nil
          self.accountRevealObservation = nil
            result(["version": 1, "id": id, "status": "removed"])
          case .success(let attempt):
            let failure = IOSMultiWalletStore.failure(for: attempt.outcome)
            result(Self.flutterError(failure: failure,
              message: "The selected wallet was not removed."))
          case .failure(.cancelled):
            result(["version": 1, "id": id, "status": "cancelled"])
          case .failure(let failure):
            result(Self.flutterError(failure: failure,
              message: "The selected wallet was not removed."))
          }
        }
        return
      }
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault,
            !custodyUnavailable, !cameraAdmissions.hasOwner,
            let presenter = recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet removal is unavailable now.")); return
      }
      beginWalletAttempt(
        kind: .delete, purpose: .delete, requestId: id,
        from: presenter
      ) { outcome, _, _ in
        switch outcome {
        case .success(let attempt) where attempt.outcome == .ok:
          self.qrPresentation?.revokeAll()
          self.responseDisplayId = nil
          self.accountDisplayId = nil
          self.accountRevealObservation = nil
          result(["version": 1, "id": id, "status": "removed"])
        case .success(let attempt):
          let failure = IOSMultiWalletStore.failure(for: attempt.outcome)
          result(Self.flutterError(failure: failure,
            message: "The selected wallet was not removed."))
        case .failure(.cancelled):
          result(["version": 1, "id": id, "status": "cancelled"])
        case .failure(let failure):
          result(Self.flutterError(failure: failure,
            message: "The selected wallet was not removed."))
        }
      }
    case "launchVaultPasscodeChange", "cancelVaultPasscodeChange":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passcode change request.")); return
      }
      if call.method == "cancelVaultPasscodeChange" {
        guard let flow = walletPasscodeChange,
              walletPasscodeChangeRequestId == id else {
          result(["version": 1, "id": id, "status": "cancelled"]); return
        }
        flow.cancelReporting { outcome in
          switch outcome {
          case .success:
            result(["version": 1, "id": id, "status": "changed"])
          case .failure(.cancelled):
            result(["version": 1, "id": id, "status": "cancelled"])
          case .failure(let failure):
            result(Self.flutterError(failure: failure,
              message: "Passcode change did not complete."))
          }
        }
        return
      }
      guard !vault.hasCleanupFault,
            !addressScans.hasCleanupFault, !recoveryAdmission.hasFault,
            !phraseAdmission.hasFault, !passphraseAdmission.hasFault,
            !custodyUnavailable, !cameraAdmissions.hasOwner,
            let presenter = recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_busy", message: "Passcode change is unavailable now.")); return
      }
      beginWalletPasscodeChange(requestId: id, from: presenter) { outcome in
        switch outcome {
        case .success:
          result(["version": 1, "id": id, "status": "changed"])
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "Passcode change did not complete."))
        }
      }
    case "lockVaultWallet":
      guard let painted = IOSPresentationRequest.lockWallet(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet lock request.")); return
      }
      lockVaultWallet(publicFramePainted: painted, result: result)
    case "startVaultAddressScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address scan.")); return
      }
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Address scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private camera is unavailable now.")); return
      }
      addressScans.start(id: id) { completion in
        switch completion {
        case .success(let accepted):
          result(["version": 1, "id": id, "handle": accepted.handle])
        case .failure(let failure): result(Self.flutterError(failure: failure, message: "Address scan did not complete."))
        }
      }
    case "verifyVaultAddress":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address verification.")); return
      }
      addressScans.verify(id: id) { completion in
        switch completion {
        case .success(let verification): result(["version": 2, "id": id, "verification": verification])
        case .failure(let failure): result(Self.flutterError(failure: failure, message: "Address verification did not complete."))
        }
      }
    case "cancelVaultAddressScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address cancellation.")); return
      }
      let status = addressScans.cancel(id: id, userCancelled: true) ? "revoked" : "absent"
      completeUnifiedSelectedCleanup(.address, id: id) { closed in
        if closed {
          result(["version": 1, "status": status])
        } else {
          result(Self.flutterError(
            code: IOSVaultFailure.storage.channelCode,
            message: "Private address closure was not confirmed."))
        }
      }
    case "acknowledgeVaultAddressScanHidden":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid hidden acknowledgement.")); return
      }
      guard !unifiedScans.hasSelectedCleanup(.address, id: id) else {
        result(Self.flutterError(
          code: IOSVaultFailure.storage.channelCode,
          message: "Private address closure was not confirmed.")); return
      }
      addressScans.acknowledgeHidden(id: id) { completion in
        switch completion {
        case .success(let closed):
          self.notifyPrivacyCoverMayBeRemovedIfSafe()
          result(["version": 1, "status": closed ? "closed" : "absent"])
        case .failure(let failure): result(Self.flutterError(failure: failure, message: "Private address closure was not confirmed."))
        }
      }
    case "startSigningScan":
      guard let id = IOSSigningRoundRequest.id(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing scan.")); return
      }
      guard !vault.hasCleanupFault, !signingRounds.hasCleanupFault,
            !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.sharedSpendError(id: id, code: "storage")); return
      }
      let resuming = signingRounds.canStart(id: id)
      let otherCustodyUnavailable = vault.isBusy || storageGate.removalPending ||
        cameraPermission.isPending || recoveryAdmission.unavailable || phraseAdmission.unavailable ||
        passphraseAdmission.unavailable || hasAccountReveal ||
        addressScans.hasOwner || addressScans.hasCleanupFault
      guard !otherCustodyUnavailable, !cameraAdmissions.hasOwner,
            (!signingRounds.hasOwner || resuming) else {
        result(Self.sharedSpendError(id: id, code: "busy")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        let code = lifecycleGate.ticketIfActive() == nil || !accountDisplayIsSafe
          ? "inactive" : "camera_permission"
        result(Self.sharedSpendError(id: id, code: code)); return
      }
      let root: IOSVaultStorageGate.Owner
      if let existing = signingRounds.reusableStorageOwner(id: id) { root = existing }
      else {
        do { root = try storageGate.reserveOwner() }
        catch { result(Self.sharedSpendError(id: id, code: "storage")); return }
      }
      var begin = rustAdmission.transition { vault_custody_round_scan_begin() }
      defer { withUnsafeMutableBytes(of: &begin.scan) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.scan) { $0.contains { $0 != 0 } }
      guard begin.status == 0, nonzero else {
        if !resuming { root.close() }
        let code = begin.status == 4 ? "busy" : begin.status == 7 ? "unavailable" : "native"
        result(Self.sharedSpendError(id: id, code: code)); return
      }
      switch signingRounds.adopt(id: id, begin: begin, storageOwner: root) {
      case .failure(let failure):
        result(Self.sharedSpendError(id: id, failure: failure))
      case .success(let accepted):
        guard rustAdmission.transition({ cameraAdmissions.beginScan(accepted.handle, purpose: .requestReview) }) else {
          signingRounds.cancelHandle(id: id, handle: accepted.handle)
          result(Self.sharedSpendError(id: id, code: "busy")); return
        }
        guard signingRounds.activateKeepAwake(
          id: id, begin: { self.requestKeepAwake.begin(id: $0) }
        ) else {
          signingRounds.cancelHandle(id: id, handle: accepted.handle)
          result(Self.sharedSpendError(id: id, code: "busy")); return
        }
        result([
          "version": 1, "id": id, "handle": accepted.handle,
          "phase": "scanning",
          "replacementCandidate": accepted.replacementCandidate,
          "signingRound": true,
        ])
      }
    case "acknowledgeSigningScanHidden":
      guard let request = IOSSigningRoundRequest.acknowledgeHidden(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing scan acknowledgement.")); return
      }
      signingRounds.acknowledgeHidden(id: request.id, handle: request.handle) { completion in
        switch completion {
        case .success(let value):
          self.registerSigningRoundHiddenResult(value)
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordSourcePartSigningRoundReview(value)
          #endif
          result(value)
        case .failure(let failure):
          result(Self.sharedSpendError(id: request.id, failure: failure))
        }
      }
    case "finishSharedSpend":
      guard let request = IOSSigningRoundRequest.finish(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid shared spend approval.")); return
      }
      guard scanPreviewPresentation.isAbsent(id: request.id) else {
        result(Self.sharedSpendError(id: request.id, failure: .busy)); return
      }
      var protectedAdmitted = false
      var approvalRefused = false
      signingRounds.finish(id: request.id, reviewId: request.reviewId, binding: request.binding,
        admitted: {
          protectedAdmitted = true
          self.credentialOperations.didAdmitSecurityOwner()
        }, refused: {
          approvalRefused = true
          self.credentialOperations.requireTerminalStartReply()
        }) { completion in
        switch completion {
        case .failure(let failure):
          if failure == .expired, !protectedAdmitted, !approvalRefused {
            result(Self.flutterError(code: "vault_expired", message: "Review expired. Scan a new request."))
          } else {
            result(Self.sharedSpendError(id: request.id, failure: failure,
              diagnostic: self.signingRounds.diagnostic(id: request.id)))
          }
        case .success(let response):
          self.responseDisplayId = response["displayId"] as? String
          result(response)
        }
      }
    case "sharedSpendResponseFrame":
      let routed = IOSSharedSpendResponseFrameRouter.route(
        call.arguments,
        signingRoundFrame: { id, displayId, index, completion in
          self.signingRounds.frame(
            id: id, displayId: displayId, index: index, completion: completion
          )
        }
      ) { id, completion in
        switch completion {
        case .success(let frame): result(frame)
        case .failure(let failure): result(Self.sharedSpendError(
          id: id, failure: failure, diagnostic: self.signingRounds.diagnostic(id: id)))
        }
      }
      guard routed else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response frame request.")); return
      }
    case "cancelSigningScan":
      guard let request = IOSSigningRoundRequest.cancelScan(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing cancellation.")); return
      }
      let currentScan = signingRounds.ownsScanCancellation(id: request.id, handle: request.handle)
      let ownsPresentation = scanPreviewPresentation.ownsRequestAssociation(
        id: request.id, selectedHandle: request.handle)
      let ownsUnifiedCapture = unifiedScans.ownsSelectedCapture(handle: request.handle) &&
        unifiedScans.hasSelectedCleanup(.request, id: request.id)
      signingRounds.cancelScan(id: request.id, handle: request.handle) { cancelled in
        switch cancelled {
        case .success(let value):
          let deliver = {
            guard !self.storageGate.hasCleanupFault else {
              result(Self.sharedSpendError(id: request.id, failure: .storage)); return
            }
            switch self.signingRounds.reconcileScanCancellation(
              id: request.id, handle: request.handle, value: value) {
            case .success(let settled): result(settled)
            case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
            }
          }
          if ownsUnifiedCapture {
            self.completeUnifiedSelectedCleanup(.request, id: request.id) { closed in
              if closed { deliver() }
              else { result(Self.sharedSpendError(id: request.id, failure: .storage)) }
            }
          } else if currentScan || ownsPresentation {
            self.scanPreviewPresentation.clearAndDrain(id: request.id, handle: request.handle, completion: deliver)
          } else { deliver() }
        case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
        }
      }
    case "cancelSharedSpendReview":
      guard let request = IOSSigningRoundRequest.cancelReview(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid shared spend review cancellation.")); return
      }
      let alias = signingRounds.reviewScanAlias(id: request.id, reviewId: request.reviewId)
      switch signingRounds.cancelReview(id: request.id, reviewId: request.reviewId) {
      case .success(let value):
        if let alias {
          scanPreviewPresentation.clearAndDrain(id: request.id, handle: alias) { result(value) }
        } else { result(value) }
      case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
      }
    case "concealSharedSpendResponse":
      guard let request = IOSSigningRoundRequest.conceal(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response concealment.")); return
      }
      switch signingRounds.concealResponse(id: request.id, displayId: request.displayId) {
      case .success(let value): result(value)
      case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
      }
    case "redisplaySharedSpendResponse":
      guard let id = IOSSigningRoundRequest.id(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response redisplay.")); return
      }
      signingRounds.redisplayResponse(id: id) { completion in
        switch completion {
        case .success(let value):
          self.responseDisplayId = value["displayId"] as? String
          result(value)
        case .failure(let failure): result(Self.sharedSpendError(
          id: id, failure: failure, diagnostic: self.signingRounds.diagnostic(id: id)))
        }
      }
    case "terminateSigningOperation":
      guard let id = IOSSigningRoundRequest.id(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing termination.")); return
      }
      signingRounds.terminate(id: id) { completion in
        switch completion {
        case .success(let value):
          self.completeUnifiedSelectedCleanup(.request, id: id) { closed in
            if closed {
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSourcePartSigningRoundTermination(value)
              #endif
              result(value)
            } else { result(Self.sharedSpendError(id: id, failure: .storage)) }
          }
        case .failure(let failure): result(Self.sharedSpendError(id: id, failure: failure))
        }
      }
    case "readAccountReveal":
      guard let id = IOSAccountReveal.parse(call.arguments),
            let observation = accountRevealObservation, observation.id == id,
            observation.current(), accountDisplayId == id, accountDisplayIsSafe,
            lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_cancelled", message: "Account reveal is no longer current.")); return
      }
      result(observation.value)
    case "revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account reveal.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Account reveal is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable else {
        result(Self.flutterError(code: "vault_busy", message: "Account reveal is unavailable now.")); return
      }
      guard accountDisplayIsSafe else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private display is unavailable now.")); return
      }
      revealAccount(id: id, method: call.method, result: result)
    case "cancelAccountReveal":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account cancellation.")); return
      }
      if accountDisplayId == id {
        _ = qrPresentation?.end(id: id)
        let root = accountStorageOwner
        accountDisplayId = nil
        accountRevealObservation = nil
        NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
        if accountStorageOwner === root { accountStorageOwner = nil }
        root?.close()
        result(["version": 1, "status": "closed"])
        return
      }
      if accountRevealId == id { beginAccountCleanup(id) }
      let root = accountStorageOwner
      if accountCleanup.join(id, completion: { cleanup in
        if !self.hasAccountReveal { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
        if case .failure = cleanup { root?.block() }
        if self.accountStorageOwner === root { self.accountStorageOwner = nil }
        root?.close()
        if case .failure = cleanup { result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")) }
        else { result(["version": 1, "status": "closed"]) }
      }) { return }
      if !hasAccountReveal { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
      result(["version": 1, "status": "absent"])
    case "closePassphraseWallet":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid vault closure.")); return
      }
      guard extraWordInput?.hasWork != true else {
        result(Self.flutterError(code: "vault_busy", message: "Passphrase entry is still open.")); return
      }
      vault.closePassphraseContext { completion in
        switch completion {
        case .success(let closed):
          result(["version": 1, "id": id, "status": closed ? "closed" : "absent"])
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "Vault did not close."))
        }
      }
    case "launchPhraseView":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid phrase viewing request.")); return
      }
      guard !completedPhraseParents.contains(id) else {
        result(Self.flutterError(code: "vault_cancelled", message: "Phrase viewing already ended.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Phrase viewing is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Phrase viewing is unavailable now.")); return
      }
      guard accountDisplayIsSafe, let presenter = recoveryPresentationSource(), presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed, !presenter.isBeingPresented, presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private display is unavailable now.")); return
      }
      let root: IOSVaultStorageGate.Owner
      do { root = try storageGate.reserveOwner() }
      catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "Phrase viewing is unavailable now.")); return }
      if let failure = phraseAdmission.reserve() {
        root.close()
        result(Self.flutterError(failure: failure, message: "Phrase viewing is unavailable now.")); return
      }
      credentialOperations.didAdmitSecurityOwner()
      guard credentialMessenger != nil, let credentialID = credentialOperations.operationID else {
        root.close(); phraseAdmission.finish(.failure(.cancelled))
        result(Self.flutterError(code: "vault_cancelled", message: "Phrase authorization is no longer current.")); return
      }
      var authenticated = false
      var presented: IOSPhraseDisplayOwner!
      let securityLogTicket = captureSecurityLogTicket()
      let owner = IOSPhraseDisplayOwner(id: id, coordinator: vault, storageOwner: root, published: { [weak self] in
        guard let self, let ticket = securityLogTicket else { return }
        IOSWalletSecurityLog.shared.record(ticket, kind: .phraseViewed) { [weak self] in
          self?.securityLogWorkerCurrent(ticket) == true
        }
      }) { [weak self] completion in
        guard let self else { return }
        if self.phrasePresenter === presented { self.phrasePresenter = nil; self.phraseAuthorizationReady = nil }
        self.phraseAdmission.finish(completion)
        if self.wordDisplayBorrow?.request.id == id {
          let cause: String
          switch completion {
          case .success: cause = "closed"
          case .failure(let failure): cause = IOSWordDisplayBorrow.reason(failure)
          }
          self.wordDisplayBorrow?.end(cause)
        }
        self.privacyCover.observeOperationSettlement()
        self.completedPhraseParents.append(id)
        if self.completedPhraseParents.count > 8 { self.completedPhraseParents.removeFirst() }
        if !authenticated {
          if case .failure(let failure) = completion {
            result(Self.flutterError(failure: failure, message: "Phrase authorization did not complete."))
          } else { result(["version": 1, "id": id, "status": "cancelled"]) }
        }
      }
      presented = owner
      rustAdmission.transition { phrasePresenter = owner }
      guard privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
        protect: { [weak self] in self?.recoveryAdmission.latchFault(); self?.privacyCover.require() },
        retire: { [weak owner] _ in owner?.interrupt() }) != nil else {
        owner.interrupt(.busy); return
      }
      owner.prepare { [weak self, weak owner] in
        guard let self, let owner, !authenticated, self.phrasePresenter === owner,
              self.credentialOperations.operationID == credentialID,
              !self.credentialOperations.isRevoked else { owner?.close(); return }
        // Keep the original bounded grant while the existing global public
        // frame becomes safe. No W borrow or new acknowledgement is introduced.
        self.phraseAuthorizationReady = { [weak self, weak owner] in
          guard let self, let owner, !authenticated, self.phrasePresenter === owner,
                self.credentialOperations.operationID == credentialID,
                !self.credentialOperations.isRevoked,
                self.vault.phrasePresentationIsCurrent(id: id),
                self.lifecycleGate.ticketIfActive() != nil,
                !self.privacyCover.requiresCover else { return }
          self.phraseAuthorizationReady = nil
          guard root.privateWork?.phase(.privateContent) == true else { return }
          authenticated = true
          result(["version": 1, "id": id, "status": "readAuthorized"])
        }
        self.phraseAuthorizationReady?()
      }
    case "cancelPhraseView":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid phrase viewing cancellation.")); return
      }
      guard let presenter = phrasePresenter, presenter.id == id else {
        if phraseAdmission.hasFault || vault.hasCleanupFault {
          result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        } else { result(["version": 1, "id": id, "status": "absent"]) }
        return
      }
      if wordDisplayBorrow?.request.id == id { wordDisplayBorrow?.cancel() }
      presenter.close { cleanup in
        switch cleanup {
        case .success: result(["version": 1, "id": id, "status": "closed"])
        case .failure: result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        }
      }
    case "beginSetupFlow", "continueSetupFlow", "readSetupFlow", "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination":
      guard let request = IOSSetupFlowRequest.parse(call.method, call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid setup request.")); return
      }
      if call.method == "beginSetupFlow" { beginSetupFlow(request, result: result); return }
      guard let flow = setupFlow, flow.matches(request) else {
        if ["readSetupFlow", "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination"].contains(call.method) { result(request.absent) }
        else { result(Self.flutterError(code: "invalid_argument", message: "Setup owner does not match.")) }
        return
      }
      switch call.method {
      case "readSetupFlow":
        if flow.quizScopeActive, wordDisplayBorrow?.isOpen == true {
          result(Self.flutterError(code: "vault_busy", message: "Backup read is pending."))
        } else { result(flow.snapshot) }
      case "cancelSetupFlow":
        if wordDisplayBorrow?.request.id == flow.id { wordDisplayBorrow?.end("cancelled") }
        flow.cancel { result($0) }
      case "awaitSetupTermination":
        do { try flow.awaitTermination(request) { result($0) } }
        catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .native,
          message: "Setup termination wait was not admitted.")) }
      case "awaitSetupCompletion":
        do { try flow.awaitCompletion(request) { result($0) } }
        catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .native,
          message: "Setup completion wait was not admitted.")) }
      default:
        if request.action == .resumeDisplay {
          guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe,
                wordDisplayBorrow?.isOpen != true, !quizAdvancePending,
                !wordDisplayCleanupFault, let controller = recoveryPresenter else {
            result(Self.flutterError(code: "vault_inactive", message: "Setup display is not ready to resume.")); return
          }
          do { try flow.resumeDisplay(request, refresh: controller.resumeDisplay) { result($0) } }
          catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .native,
            message: "Setup display did not resume.")) }
          return
        }
        if (request.action == .save || request.action == .showWordsAgain),
           flow.quizScopeActive || wordDisplayBorrow?.isOpen == true {
          result(Self.flutterError(code: "vault_busy", message: "Backup cleanup is pending.")); return
        }
        guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, !flow.displaySuspended else {
          result(Self.flutterError(code: "vault_inactive", message: "Setup presentation is unavailable.")); return
        }
        if request.action == .revealWords || request.action == .showWordsAgain,
           privacyCover.requiresCover {
          result(Self.flutterError(code: "vault_inactive", message: "Setup is awaiting its safe public frame.")); return
        }
        if request.action == .beginQuiz {
          guard flow.quizScopeActive, wordDisplayBorrow?.isOpen != true,
                credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == wordDisplayEngine else {
            result(Self.flutterError(code: "vault_busy", message: "Backup cleanup is pending.")); return
          }
        }
        do { try flow.proceed(request, admitted: { self.credentialOperations.didAdmitSecurityOwner() }) { result($0) } }
        catch { result(Self.flutterError(code: "invalid_argument", message: "Setup step was not admitted.")) }
      }
    case "beginWalletAddition":
      guard let painted = IOSPresentationRequest.lockWallet(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet lock request.")); return
      }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet lock is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !hasPrivatePresentation, !cameraAdmissions.hasOwner,
            walletAttempt == nil, walletPasscodeChange == nil,
            responseDisplayId == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
      }
      let root: IOSVaultStorageGate.Owner
      let use: IOSVaultStorageGate.Use
      do {
        root = try storageGate.reserveOwner()
        do { use = try root.acquireUse() } catch { root.close(); throw error }
      } catch {
        result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
          message: "Wallet lock is unavailable now.")); return
      }
      guard bindWalletWork(root) else {
        use.close(); root.close()
        result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
      }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let capacity = Result {
          #if DEBUG
          if let testCapacityReached = self.testCapacityReached {
            return try testCapacityReached()
          }
          #endif
          return try self.multiWallet.capacityReached()
        }
        DispatchQueue.main.async {
          guard use.isCurrent, root.privateWork?.live == true, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(ownerTicket) else {
            use.close(); root.close()
            result(Self.flutterError(code: "vault_inactive", message: "Recovery was interrupted.")); return
          }
          switch capacity {
          case .success(true):
            use.close(); root.close()
            result(["version": 1, "status": "full"])
          case .failure(let error):
            use.close(); root.close()
            let failure = (error as? IOSVaultFailure) ?? .storage
            result(Self.flutterError(failure: failure,
              message: "Wallet lock is unavailable now."))
          case .success(false):
            // Fresh entry may already retain cleared public paint. A required
            // OS/fault cover still wins; this hint grants no setup authority.
            self.publishMultiWalletRetirement(publicFramePainted: painted)
            self.rustQueue.async {
              #if DEBUG
              self.testBeforeWalletAdditionTransfer?()
              #endif
              let isCurrent = {
                use.isCurrent && root.privateWork?.live == true && self.lifecycleGate.isCurrent(ticket) &&
                  self.rustAdmission.isCurrent(ownerTicket)
              }
              var transfer = Result {
                try self.multiWallet.beginAdditionTransfer(current: {
                  isCurrent()
                })
              }
              #if DEBUG
              self.testAfterWalletAdditionTransfer?()
              #endif
              if case .failure = transfer {
                do { try self.multiWallet.lockUntilSettled() }
                catch { transfer = .failure(IOSVaultFailure.storage) }
              }
              DispatchQueue.main.async {
                let deliveredCurrent = use.isCurrent && root.privateWork?.live == true && self.lifecycleGate.isCurrent(ticket) &&
                  self.rustAdmission.isCurrent(ownerTicket)
                if case .failure(let error) = transfer,
                   (error as? IOSVaultFailure) == .storage {
                  root.block()
                }
                if case .success = transfer, !deliveredCurrent {
                  self.rustQueue.async {
                    let revokeFailure: IOSVaultFailure?
                    do {
                      try self.multiWallet.lockUntilSettled()
                      revokeFailure = nil
                    } catch {
                      revokeFailure = .storage
                    }
                    DispatchQueue.main.async {
                      if revokeFailure == .storage { root.block() }
                      use.close(); root.close()
                      if let revokeFailure {
                        result(Self.flutterError(failure: revokeFailure,
                          message: "Wallet lock did not complete."))
                      } else {
                        result(Self.flutterError(code: "vault_inactive",
                          message: "Recovery was interrupted."))
                      }
                    }
                  }
                  return
                }
                use.close(); root.close()
                switch transfer {
                case .success where deliveredCurrent:
                  self.privacyCover.observeOperationSettlement()
                  result(["version": 1, "status": "locked"])
                case .success:
                  result(Self.flutterError(code: "vault_inactive",
                    message: "Recovery was interrupted."))
                case .failure(let error):
                  self.privacyCover.require(republish: true)
                  let failure = (error as? IOSVaultFailure) ?? .storage
                  result(Self.flutterError(failure: failure,
                    message: "Wallet lock did not complete."))
                }
              }
            }
          }
        }
      }
    case "vaultPresentationRead":
      guard IOSPresentationRequest.selectedRead(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid presentation read.")); return
      }
      do {
        let (context, presentation) = try selectedWalletPresentationForRead()
        let name = IOSAccountNameChannelValue.encode(presentation?.name)
        let session: Any = presentation.map { $0.session.wire as Any } ?? NSNull()
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSAppE2E.recordPresentationName(operation: "read", name: presentation?.name)
        #endif
        result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                "accountName": name,
                "session": session])
      }
      catch IOSVaultFailure.unavailable {
        result(Self.flutterError(code: "vault_unavailable", message: "Account name is unavailable now."))
      }
      catch { result(Self.flutterError(code: "vault_storage", message: "Account name could not be read.")) }
    case "vaultPresentationWrite":
      guard let request = IOSPresentationRequest.selectedWrite(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account name.")); return
      }
      updateSelectedWalletPresentation(
        name: request.0, avatar: request.2.flatMap { UInt8($0.rawValue) }, expectedSession: request.1
      ) { outcome in
        switch outcome {
        case .success(let saved):
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordPresentationName(operation: "write", name: saved.name)
          #endif
          var reply: [String: Any] = ["version": 2, "network": IOSVaultNetwork.selected == .mainnet ? 0 : 1,
                  "accountName": IOSAccountNameChannelValue.encode(saved.name),
                  "session": saved.session.wire]
          if request.2 != nil { reply["avatar"] = String(format: "%02d", saved.avatar) }
          result(reply)
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "Account name could not be saved."))
        }
      }
    case "selectedWalletDisplayIdentity":
      guard lifecycleGate.ticketIfActive() != nil,
            let request = IOSPresentationRequest.selectedDisplayIdentity(call.arguments) else {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now.")); return
      }
      do {
        let display = try multiWallet.selectedDisplayIdentity(session: request.0, generation: request.1)
        result(["version": 2, "shortId": display.shortId, "avatar": display.avatar, "name": display.name])
      } catch {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now."))
      }
    case "selectedWalletSummary":
      guard lifecycleGate.ticketIfActive() != nil,
            let session = IOSPresentationRequest.selectedSummary(call.arguments) else {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now.")); return
      }
      do {
        let facts = try multiWallet.selectedWalletSummary(session: session)
        result(["version": 2, "number": facts.number, "count": facts.count])
      } catch {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now."))
      }
    case "walletSelectionSession":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet selection session request.")); return
      }
      do {
        result(["version": 1, "session": try multiWallet.selectionSession().wire])
      } catch {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet selection is unavailable now."))
      }
    case "beginQrPresentation":
      guard let request = IOSPresentationRequest.beginQR(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR presentation request.")); return
      }
      do {
        guard let qrPresentation, try qrPresentation.begin(id: request.0, boostBrightness: request.1 && request.0 == self.responseDisplayId && request.0 != self.accountDisplayId,
          authorized: { $0 == self.accountDisplayId || $0 == self.responseDisplayId }) else {
          result(Self.flutterError(code: "vault_unavailable", message: "QR presentation has no current native owner.")); return
        }
        result(["version": 1, "id": request.0, "status": "active"])
      } catch { result(Self.flutterError(code: "vault_inactive", message: "QR presentation is unavailable now.")) }
    case "endQrPresentation":
      guard let id = IOSPresentationRequest.endQR(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR presentation closure.")); return
      }
      let ended = qrPresentation?.end(id: id) == true
      result(["version": 1, "id": id, "status": ended ? "ended" : "absent"])
    case "networkState":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Network inspection takes no arguments.")); return
      }
      result(networkStateResponse())
    case "networkSwitch":
      guard let args = call.arguments as? [String: Any], args.count == 3,
            args["version"] as? Int == 2, let value = args["target"] as? UInt32,
            let expectedSession = (args["session"] as? String)
              .flatMap(IOSWalletSelectionSession.init(wire:)),
            let target = IOSVaultNetwork(rawValue: value), target != .selected else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid network selection.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Return to this app to switch networks.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner,
            self.responseDisplayId == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Finish the current step before switching networks.")); return
      }
      let backgroundEpoch = credentialBackgroundEpoch
      let mutation: UInt64
      multiWalletMutationLock.lock(); mutation = multiWalletMutationEpoch
      multiWalletMutationLock.unlock()
      let current = { [weak self] in
        // An admitted Face ID / Touch ID check may make the scene inactive.
        // Actual background, Lock and capture still revoke the credential owner.
        guard let self, !self.credentialOperations.isRevoked else { return false }
        self.multiWalletMutationLock.lock(); defer { self.multiWalletMutationLock.unlock() }
        return self.multiWalletMutationEpoch == mutation && self.credentialBackgroundEpoch == backgroundEpoch
      }
      do {
        guard current(), try multiWallet.selectionSession() == expectedSession else {
          throw IOSVaultFailure.cancelled
        }
      } catch {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet selection changed.")); return
      }
      let diagnostics = IOSPhraseDiagnosticTrace()
      vault.switchNetwork(
        target, expectedSelectionSession: expectedSession, current: current,
        diagnostics: diagnostics
      ) { outcome in
        switch outcome {
        case .success:
          result(self.networkStateResponse())
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "The network could not be changed.", diagnostic: diagnostics.wire))
        }
      }
    case "vaultInspect":
      let diagnostics = IOSPhraseDiagnosticTrace()
      diagnostics.mark("inventory")
      guard let arguments = call.arguments as? [String: Any], arguments.count == 1,
            let version = arguments["version"] as? NSNumber,
            CFGetTypeID(version) != CFBooleanGetTypeID(),
            !CFNumberIsFloatType(version), version.int64Value == 2 else {
        diagnostics.fail(IOSVaultFailure.invalidInput.diagnosticReason)
        result(Self.flutterError(code: "invalid_argument", message: "Invalid vault inspection request.",
          diagnostic: diagnostics.wire)); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        diagnostics.fail(IOSVaultFailure.inactive.diagnosticReason)
        result(Self.flutterError(code: "vault_busy", message: "Vault inspection is unavailable now.",
          diagnostic: diagnostics.wire)); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        diagnostics.fail(IOSVaultFailure.busy.diagnosticReason)
        result(Self.flutterError(code: "vault_busy", message: "Vault inspection is unavailable now.",
          diagnostic: diagnostics.wire)); return
      }
      let storageObservation: IOSVaultStorageGate.Observation
      do { storageObservation = try storageGate.acquireObservation() }
      catch {
        let failure = (error as? IOSVaultFailure) ?? .storage
        result(Self.flutterError(failure: failure,
          message: "Vault inspection is unavailable now.", diagnostic: diagnostics.wire)); return
      }
      let observation = inspectVaultObservation()
      if observation.state != .locked {
        storageObservation.close()
        result(["version": 2, "status": "observed", "inventory": observation.wire])
        return
      }
      let selectedReadiness = selectedWalletReadiness()
      if case .ready = selectedReadiness {
        storageObservation.close()
        result(["version": 2, "status": "opened", "inventory": observation.wire])
        return
      }
      storageObservation.close()
      if case .selectedWithoutViewing = selectedReadiness {
        do { try lockMultiWalletForRecoveryEntry() }
        catch {
          let failure = (error as? IOSVaultFailure) ?? .storage
          diagnostics.fail(failure.diagnosticReason)
          result(Self.flutterError(failure: failure,
            message: "Vault selection cleanup did not complete.", diagnostic: diagnostics.wire))
          return
        }
      }
      guard let presenter = recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_inactive", message: "Vault unlock presentation is unavailable.")); return
      }
      beginWalletAttempt(kind: .unlock, purpose: .unlock, from: presenter) { outcome, _, _ in
        switch outcome {
        case .success(let attempt) where attempt.outcome == .ok:
          let opened = self.inspectVaultObservation()
          guard opened.state == .locked,
                case .ready = self.selectedWalletReadiness() else {
            result(Self.flutterError(code: "vault_storage",
              message: "Vault unlock did not produce a selected wallet.",
              diagnostic: diagnostics.wire)); return
          }
          result(["version": 2, "status": "opened", "inventory": opened.wire])
        case .success(let attempt):
          let failure = IOSMultiWalletStore.failure(for: attempt.outcome)
          diagnostics.fail(failure.diagnosticReason)
          result(Self.flutterError(code: Self.multiWalletChannelCode(failure), message: "Vault unlock did not complete.",
            diagnostic: diagnostics.wire))
        case .failure(.cancelled):
          result(["version": 2, "status": "cancelled"])
        case .failure(let failure):
          if failure == .inactive { diagnostics.fail(failure.diagnosticReason) }
          result(Self.flutterError(failure: failure,
            message: "Vault inspection did not complete.", diagnostic: diagnostics.wire))
        }
      }
    case "vaultInventory":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Vault inventory takes no arguments.")); return
      }
      let ticket: IOSLifecycleGate.Ticket
      switch vaultObservationAvailability {
      case .fault:
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      case .busy, .inactive:
        result(Self.flutterError(code: "vault_busy", message: "Vault inventory is unavailable now.")); return
      case .ready(let current): ticket = current
      }
      let observation: IOSVaultStorageGate.Observation
      do { observation = try storageGate.acquireObservation() }
      catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "Vault inventory is unavailable now.")); return }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let inventory = observation.isCurrent
          ? self.inspectVaultObservation() : IOSVaultInventoryObservation(.unavailable)
        DispatchQueue.main.async {
          defer { observation.close() }
          let availability = self.vaultObservationAvailability
          if case .fault = availability {
            result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
          }
          guard observation.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(ownerTicket),
                case .ready = availability else {
            result(Self.flutterError(code: "vault_inactive", message: "Vault inventory was interrupted.")); return
          }
          result(inventory.wire)
        }
      }
    case "vaultCapacityReached":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Vault capacity takes no arguments.")); return
      }
      let ticket: IOSLifecycleGate.Ticket
      switch vaultObservationAvailability {
      case .fault:
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      case .busy, .inactive:
        result(Self.flutterError(code: "vault_busy", message: "Vault capacity is unavailable now.")); return
      case .ready(let current): ticket = current
      }
      let observation: IOSVaultStorageGate.Observation
      do { observation = try storageGate.acquireObservation() }
      catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "Vault capacity is unavailable now.")); return }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let capacity = Result { try self.multiWallet.capacityReached() }
        DispatchQueue.main.async {
          defer { observation.close() }
          let availability = self.vaultObservationAvailability
          if case .fault = availability {
            result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
          }
          guard observation.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(ownerTicket), case .ready = availability else {
            result(Self.flutterError(code: "vault_inactive", message: "Vault capacity was interrupted.")); return
          }
          switch capacity {
          case .success(let full): result(full)
          case .failure(let error):
            let failure = (error as? IOSVaultFailure) ?? .storage
            result(Self.flutterError(failure: failure, message: "Vault capacity is unavailable now."))
          }
        }
      }
    case "nativeCall":
      guard let payload = call.arguments as? FlutterStandardTypedData,
            payload.data.count <= Self.maximumPayloadBytes,
            let command = try? JSONSerialization.jsonObject(with: payload.data) as? [String: Any],
            Set(command.keys) == ["op"], command["op"] as? String == "reset" else {
        result(FlutterStandardTypedData(bytes: Data(#"{"ok":false,"error":"invalid_json"}"#.utf8)))
        return
      }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.inactiveFlutterError()); return
      }
      guard !storageGate.hasCleanupFault else {
        result(Self.flutterError(code: "native_failure", message: "Native work is unavailable now.")); return
      }
      guard !nativeReset.hasOwner, !hasPrivatePresentation, !cameraAdmissions.hasOwner,
            !cameraPermission.isPending, !storageGate.removalPending else {
        result(Self.flutterError(code: "session_pending", message: "A native custody operation is pending.")); return
      }
      if custodyUnavailable {
        recoveryPresenter?.close()
        vault.cancel { cleanup in
          guard self.lifecycleGate.isCurrent(ticket) else { result(Self.inactiveFlutterError()); return }
          guard case .success = cleanup, !self.recoveryAdmission.hasFault,
                !self.phraseAdmission.hasFault, !self.passphraseAdmission.hasFault else {
            result(Self.flutterError(code: "native_failure", message: "Native custody cleanup could not be confirmed."))
            return
          }
          result(FlutterStandardTypedData(bytes: Data(#"{"ok":true}"#.utf8)))
        }
        return
      }
      dispatchNativeReset(payload.data, ticket: ticket, result: result)

    case "probeCapabilities":
      guard call.arguments == nil || call.arguments is NSNull else {
        result(Self.flutterError(
          code: "invalid_argument",
          message: "probeCapabilities takes no arguments."
        ))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        #if DEBUG
        if let testCapabilities = self.testCapabilities {
          let response = testCapabilities()
          DispatchQueue.main.async { result(response) }
          return
        }
        #endif
        let response = IOSCapabilityProbe.run()
        DispatchQueue.main.async { result(response.asDictionary) }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func registerSigningRoundHiddenResult(_ value: [String: Any]) {
    if value["outcome"] as? String == "replay" {
      responseDisplayId = value["displayId"] as? String
    }
  }

  private func revealAccount(id: String, method: String, result: @escaping FlutterResult) {
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
      message: "Account reveal is unavailable now.")); return }
    credentialOperations.didAdmitSecurityOwner()
    accountStorageOwner = root
    accountRevealId = id
    func failed(_ failure: IOSVaultFailure) {
      if accountRevealId == id { accountRevealId = nil }
      if failure == .storage { root.block() }
      result(Self.flutterError(failure: failure, message: "Account reveal did not complete."))
      if !hasAccountReveal {
        if accountStorageOwner === root { accountStorageOwner = nil }
        root.close()
      }
    }
    guard privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
      protect: { [weak self] in self?.recoveryAdmission.latchFault(); self?.privacyCover.require() },
      retire: { [weak self, weak root] _ in
        guard let self, self.accountStorageOwner === root else { return }
        self.revokeAccountDisplay(cancelPending: true)
      }) != nil else { failed(.busy); return }
    cameraAdmissions.invalidate()?()
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return root.isCurrent
    }
    guard cleared else { recoveryAdmission.latchFault(); failed(.storage); return }
    let reveal: (@escaping IOSVaultCoordinator.AccountExportCompletion) -> Void
    switch method {
    case "revealQuantumSafeAddress":
      reveal = { self.vault.revealQuantumSafeAddress(id: id, completion: $0) }
    case "revealQuantumSafeAccount":
      reveal = { self.vault.revealQuantumSafeAccount(id: id, completion: $0) }
    case "revealAccount": reveal = { self.vault.exportAccount(id: id, kind: .account, completion: $0) }
    default: reveal = { self.vault.exportAccount(id: id, kind: .receiveAddress, completion: $0) }
    }
    vault.withStorageOwner(root) { reveal { completion in
      let buffer: IOSVaultDisplayBuffer?
      switch completion {
      case .failure(let failure): failed(failure); return
      case .success(let value): buffer = value
      }
      guard self.accountRevealId == id, root.privateWork?.phase(.privateContent) == true else { failed(.cancelled); return }
      var conversionFailure: IOSVaultFailure = .native
      let display = buffer?.withBytes { bytes -> Data? in
        guard self.lifecycleGate.ticketIfActive() != nil else { conversionFailure = .cancelled; return nil }
        guard self.accountDisplayIsSafe else { conversionFailure = .unavailable; return nil }
        guard !bytes.isEmpty, bytes.count <= 96 * 1024 else { return nil }
        return Data(buffer: bytes)
      } ?? nil
      guard var display else { self.vault.cancel { cleanup in
        if case .failure = cleanup { failed(.storage) } else { failed(conversionFailure) }
      }; return }
      self.vault.discardResponse { cleanup in
        defer { display.resetBytes(in: display.startIndex..<display.endIndex) }
        if case .failure = cleanup { failed(.storage); return }
        guard self.accountRevealId == id, self.lifecycleGate.ticketIfActive() != nil else { failed(.cancelled); return }
        guard self.accountDisplayIsSafe else { failed(.unavailable); return }
        self.accountRevealId = nil
        self.accountDisplayId = id
        result(["version": 1, "id": id, "display": FlutterStandardTypedData(bytes: display)])
      }
    } }
  }

  private func networkStateResponse() -> [String: Any] {
    let value = vault_network_state()
    return ["version": 1, "network": Int(value.network), "epoch": value.epoch]
  }

  func captureSecurityLogTicket(session expected: String? = nil) -> IOSSecurityLogTicket? {
    guard lifecycleGate.ticketIfActive() != nil, !vault.hasCleanupFault else { return nil }
    let context = vault.passphraseContextKind()
    guard context != .unavailable else { return nil }
    do {
      let session = try multiWallet.selectionSession().wire
      guard expected == nil || expected == session else { return nil }
      // The extra-word vault's log lives only in Rust memory for this session.
      if context == .passphrase {
        return IOSSecurityLogTicket(
          walletID: try IOSWalletSecurityLog.hiddenBinding(session: session), session: session, hidden: true)
      }
      let identity = try multiWallet.selectedCredentialIdentity()
      guard try multiWallet.selectionSession().wire == session,
            vault.passphraseContextKind() == .base, lifecycleGate.ticketIfActive() != nil else { return nil }
      return IOSSecurityLogTicket(walletID: identity.walletID, session: session)
    } catch { return nil }
  }
  func securityLogTicketIsCurrent(_ ticket: IOSSecurityLogTicket) -> Bool {
    guard let current = captureSecurityLogTicket(session: ticket.session) else { return false }
    return current.hidden == ticket.hidden && current.walletID == ticket.walletID
  }
  func securityLogWorkerCurrent(_ ticket: IOSSecurityLogTicket) -> Bool {
    guard lifecycleGate.ticketIfActive() != nil else { return false }
    // Commands 30/31 check the session and the active extra-word context in Rust.
    if ticket.hidden { return true }
    return IOSWalletSecurityLog.isCurrent(session: ticket.session, walletID: ticket.walletID)
  }

  func securityLogExperimentalSetting(_ method: String) -> Bool? {
    guard let setting = experimentalSetting(method), setting.isInitialized else { return nil }
    return try? setting.read().get()
  }

  func securityLogAutoLockDelay() -> Int? { try? readAutoLockDelay() }

  private func avatarContext() -> IOSAvatarContext? {
    guard case .ready(let foreground) = vaultObservationAvailability else { return nil }
    let ticket = rustAdmission.ticket()
    let kind: IOSAvatarContext.Kind
    switch vault.passphraseContextKind() {
    case .base: kind = .base
    case .passphrase: kind = .hidden
    case .unavailable: return nil
    }
    let selected = vault_network_state()
    guard let network = IOSVaultNetwork(rawValue: selected.network), selected.epoch > 0,
          rustAdmission.isCurrent(ticket), lifecycleGate.isCurrent(foreground) else { return nil }
    return IOSAvatarContext(network: network, networkEpoch: selected.epoch, kind: kind,
      foreground: foreground, admission: ticket, session: nil)
  }

  private func selectedWalletPresentationForRead() throws
    -> (IOSAvatarContext, IOSWalletPresentation?) {
    guard let context = avatarContext() else { throw IOSVaultFailure.unavailable }
    let presentation = try IOSSelectedWalletPresentationRead.resolve(context: context) {
      try multiWallet.selectedPresentation()
    }
    return (context, presentation)
  }

  private func handleSelectedWalletAvatar(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) -> Bool {
    guard call.method == "vaultAvatarRead" || call.method == "vaultAvatarWrite" else { return false }
    let requested = call.method == "vaultAvatarWrite"
      ? IOSPresentationRequest.selectedAvatarWrite(call.arguments) : nil
    guard call.method == "vaultAvatarWrite"
      ? requested != nil : IOSPresentationRequest.selectedRead(call.arguments) else {
      result(Self.flutterError(code: "invalid_argument", message: "Profile image is unavailable now."))
      return true
    }
    guard let context = avatarContext() else {
      result(Self.flutterError(code: "vault_unavailable", message: "Profile image is unavailable now."))
      return true
    }
    guard context.kind == .base else {
      if call.method == "vaultAvatarRead" {
        result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                "avatar": NSNull(), "session": NSNull()])
      } else {
        result(Self.flutterError(code: "vault_unavailable", message: "Profile image is unavailable now."))
      }
      return true
    }
    if let requested {
      guard let avatar = UInt8(requested.0.rawValue) else {
        result(Self.flutterError(code: "invalid_argument", message: "Profile image is unavailable now."))
        return true
      }
      updateSelectedWalletPresentation(
        name: nil, avatar: avatar, expectedSession: requested.1
      ) { outcome in
        switch outcome {
        case .success(let presentation):
          let avatarValue: Any = presentation.avatar == 0
            ? NSNull() : String(format: "%02d", presentation.avatar)
          result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                  "avatar": avatarValue, "session": presentation.session.wire])
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "Profile image is unavailable now."))
        }
      }
      return true
    }
    do {
      let presentation = try multiWallet.selectedPresentation()
      let avatarValue: Any = presentation.avatar == 0
        ? NSNull() : String(format: "%02d", presentation.avatar)
      result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
              "avatar": avatarValue, "session": presentation.session.wire])
    } catch {
      result(Self.flutterError(code: "vault_storage", message: "Profile image is unavailable now."))
    }
    return true
  }

  private func updateSelectedWalletPresentation(
    name: String?,
    avatar: UInt8?,
    expectedSession: IOSWalletSelectionSession,
    completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    guard bindWalletWork(owner) else { use.close(); owner.close(); completion(.failure(.busy)); return }
    multiWalletMutationLock.lock()
    let ticket = multiWalletMutationEpoch
    multiWalletMutationLock.unlock()
    let workIsLive = owner.privateWork?.liveReceipt() ?? { false }
    let current = { [weak self] in
      guard let self, use.isCurrent, workIsLive() else { return false }
      self.multiWalletMutationLock.lock(); defer { self.multiWalletMutationLock.unlock() }
      return self.multiWalletMutationEpoch == ticket
    }
    rustQueue.async {
      let outcome: Result<IOSWalletPresentation, IOSVaultFailure>
      do {
        guard current() else { throw IOSVaultFailure.cancelled }
        let existing = try self.multiWallet.selectedPresentation()
        guard existing.session == expectedSession else { throw IOSVaultFailure.cancelled }
        outcome = .success(try self.multiWallet.updateSelectedPresentation(
          name: name ?? existing.name, avatar: avatar ?? existing.avatar,
          expectedSession: expectedSession, current: current))
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async {
        let current = owner.privateWork?.live == true
        if case .failure(.storage) = outcome { use.block() }
        use.close(); owner.close()
        if owner.privateWork?.faulted == true { completion(.failure(.storage)) }
        else { completion(current ? outcome : .failure(.cancelled)) }
      }
    }
  }

  private func resetNativeCommand() -> Bool {
    #if DEBUG
    if let testGenericReset { return testGenericReset() }
    #endif
    return IOSNativeOwner.reset()
  }

  private func interruptNativeReset() {
    guard nativeReset.hasOwner else { return }
    let verified = rustAdmission.transition { resetNativeCommand() }
    nativeReset.interrupt(verified: verified)
    if !verified { recoveryAdmission.latchFault() }
  }

  private func cleanupNativeReset(_ call: IOSNativeResetWork.Call) -> Bool {
    if let verified = call.verifiedInterruption { return verified }
    let verified = rustAdmission.transition { resetNativeCommand() }
    nativeReset.interrupt(verified: verified)
    if !verified { recoveryAdmission.latchFault() }
    return verified
  }

  private func dispatchNativeReset(_ input: Data, ticket: IOSLifecycleGate.Ticket,
                                   result: @escaping FlutterResult) {
    let call: IOSNativeResetWork.Call
    do { call = try nativeReset.reserve() }
    catch {
      result(Self.flutterError(code: storageGate.hasCleanupFault ? "native_failure" : "session_pending",
        message: "A native operation is pending.")); return
    }
    let admissionTicket = rustAdmission.ticket()
    rustQueue.async {
      #if DEBUG
      self.testBeforeGenericDispatch?()
      #endif
      var response: Data? = self.rustAdmission.dispatch(admissionTicket) {
        guard call.use.isCurrent, self.lifecycleGate.isCurrent(ticket) else { return nil }
        let output = input.withUnsafeBytes { bytes in
          vault_mobile_call(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        defer { vault_mobile_free(output) }
        guard output.len > 0, output.len <= Self.maximumPayloadBytes,
              let pointer = output.data else { return nil }
        return Data(bytes: pointer, count: output.len)
      } ?? nil
      #if DEBUG
      if let transform = self.testGenericResult { response = transform(response) }
      #endif
      let delivered = response
      DispatchQueue.main.async {
        guard call.isCurrent, self.lifecycleGate.isCurrent(ticket),
              self.rustAdmission.isCurrent(admissionTicket) else {
          let verified = self.cleanupNativeReset(call)
          self.nativeReset.finish(call, verified: verified) {
            result(verified ? Self.inactiveFlutterError() : Self.flutterError(
              code: "native_failure", message: "Native cleanup was not confirmed."))
          }
          return
        }
        guard let delivered,
              let value = try? JSONSerialization.jsonObject(with: delivered) as? [String: Any],
              Set(value.keys) == ["ok"],
              let ok = value["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(),
              ok.boolValue else {
          let verified = self.cleanupNativeReset(call)
          self.nativeReset.finish(call, verified: verified) {
            result(Self.flutterError(code: "native_failure", message: "Native output was not confirmed."))
          }
          return
        }
        self.nativeReset.finish(call, verified: true) {
          result(FlutterStandardTypedData(bytes: delivered))
        }
      }
    }
  }

  private static func jsonData(_ object: [String: Any]) -> Data? {
    guard JSONSerialization.isValidJSONObject(object) else { return nil }
    return try? JSONSerialization.data(withJSONObject: object)
  }

  private static func flutterError(code: String, message: String,
                                   diagnostic: [String: Any]? = nil) -> FlutterError {
    FlutterError(code: code, message: message, details: diagnostic)
  }

  private static func flutterError(failure: IOSVaultFailure, message: String,
                                   diagnostic: [String: Any]? = nil) -> FlutterError {
    guard let status = failure.nativeStatus else {
      return flutterError(code: failure.channelCode, message: message, diagnostic: diagnostic)
    }
    var details: [String: Any] = ["nativeStatus": status]
    if let diagnostic { details["diagnostic"] = diagnostic }
    return FlutterError(code: "vault_native_status", message: message, details: details)
  }

  private static func sharedSpendError(
    id: String, code: String, diagnostic: [String: Any]? = nil
  ) -> [String: Any] {
    var value: [String: Any] = [
      "version": 1, "kind": "sharedSpend", "id": id,
      "phase": "error", "result": ["code": code],
    ]
    if let diagnostic {
      value["result"] = ["code": code, "diagnostic": diagnostic]
    }
    return value
  }

  private static func sharedSpendError(
    id: String, failure: IOSVaultFailure, diagnostic: [String: Any]? = nil
  ) -> [String: Any] {
    if failure.nativeStatus != nil {
      var result = failure.signingErrorResult
      if let diagnostic { result["diagnostic"] = diagnostic }
      return ["version": 1, "kind": "sharedSpend", "id": id, "phase": "error", "result": result]
    }
    let channelCode = failure.channelCode
    return sharedSpendError(
      id: id,
      code: channelCode.hasPrefix("vault_") ? String(channelCode.dropFirst(6)) : channelCode,
      diagnostic: diagnostic
    )
  }

  private static func inactiveFlutterError() -> FlutterError {
    flutterError(
      code: "app_inactive",
      message: "Native calls are unavailable while the app is inactive."
    )
  }
}

struct IOSCapabilityReport: Equatable {
  enum Status: String {
    case available
    case unsupported
    case unverified
  }

  let status: Status
  let details: [String]
  let profileStatus: Status
  let profileReason: String

  var asDictionary: [String: Any] {
    [
      "platform": "ios",
      "status": status.rawValue,
      "physicalValidation": false,
      "details": details,
      "profiles": [[
        "id": "ios-keychain-device-passcode",
        "status": profileStatus.rawValue,
        "reason": profileReason,
      ]],
    ]
  }
}

enum IOSCapabilityClassifier {
  static func classify(
    isSimulator: Bool,
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> IOSCapabilityReport {
    let probeSucceeded = randomStatus == errSecSuccess
      && preflightCleanupStatus == errSecSuccess
      && addStatus == errSecSuccess
      && cleanupStatus == errSecSuccess

    let probeDetail: String
    if preflightCleanupStatus != errSecSuccess {
      probeDetail = "The runtime could not remove app-private state left by an earlier disposable probe."
    } else if randomStatus != errSecSuccess {
      probeDetail = "The synthetic-random-byte stage failed before a Keychain item was added."
    } else if addStatus == errSecSuccess && cleanupStatus != errSecSuccess {
      probeDetail = "The disposable probe used synthetic random bytes, but removal of its app-private Keychain item was not confirmed."
    } else if addStatus == errSecSuccess {
      probeDetail = "The disposable probe used synthetic random bytes and removed its app-private Keychain item."
    } else {
      probeDetail = "The disposable probe did not successfully add an app-private Keychain item."
    }

    if isSimulator {
      return IOSCapabilityReport(
        status: .unverified,
        details: [probeDetail],
        profileStatus: .unverified,
        profileReason: probeSucceeded
          ? "The simulator exposed the required APIs, but only a physical-device run can validate this profile."
          : "The simulator did not complete the disposable probe and cannot establish physical-device support."
      )
    }

    guard probeSucceeded else {
      let knownUnavailableKeychain = addStatus == errSecAuthFailed
        || addStatus == errSecNotAvailable
      let failureStatus: IOSCapabilityReport.Status = knownUnavailableKeychain
        ? .unsupported
        : .unverified
      return IOSCapabilityReport(
        status: failureStatus,
        details: [
          probeDetail,
          "Capability checks do not read or retain a seed, vault, or signing request.",
        ],
        profileStatus: failureStatus,
        profileReason: failureReason(
          randomStatus: randomStatus,
          preflightCleanupStatus: preflightCleanupStatus,
          addStatus: addStatus,
          cleanupStatus: cleanupStatus
        )
      )
    }

    return IOSCapabilityReport(
      status: .available,
      details: [
        "API availability and item creation do not validate custody, prompt behavior, migration, backup, or update preservation.",
        "Physical G2 validation remains deferred.",
      ],
      profileStatus: .available,
      profileReason: "Required primitives are available at runtime; the custody and authentication profile remains physically unvalidated."
    )
  }

  private static func failureReason(
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> String {
    if randomStatus != errSecSuccess {
      return "The runtime could not generate synthetic probe bytes (OSStatus \(randomStatus))."
    }
    if preflightCleanupStatus != errSecSuccess {
      return "The runtime could not remove an item left by an earlier probe (OSStatus \(preflightCleanupStatus))."
    }
    if addStatus != errSecSuccess {
      return "The runtime rejected the disposable protected Keychain item (OSStatus \(addStatus))."
    }
    return "The runtime could not remove the disposable Keychain item (OSStatus \(cleanupStatus))."
  }
}

enum IOSCapabilityProbe {
  private static let service = "com.keplr.vizor.vault.capability-probe"
  private static let account = "synthetic-v1"
  private static let probeQueue = DispatchQueue(
    label: "com.keplr.vizor.vault.capability-probe"
  )

  static func run() -> IOSCapabilityReport {
    probeQueue.sync { runSerially() }
  }

  private static func runSerially() -> IOSCapabilityReport {
    let identity: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let preflightDeleteStatus = SecItemDelete(identity as CFDictionary)
    let preflightCleanupStatus = preflightDeleteStatus == errSecItemNotFound
      ? errSecSuccess
      : preflightDeleteStatus
    guard preflightCleanupStatus == errSecSuccess else {
      return IOSCapabilityClassifier.classify(
        isSimulator: isSimulator,
        randomStatus: errSecSuccess,
        preflightCleanupStatus: preflightCleanupStatus,
        addStatus: errSecSuccess,
        cleanupStatus: errSecSuccess
      )
    }

    let synthetic = NSMutableData(length: 32)!
    defer {
      synthetic.mutableBytes.initializeMemory(
        as: UInt8.self,
        repeating: 0,
        count: synthetic.length
      )
    }
    let randomStatus = SecRandomCopyBytes(
      kSecRandomDefault,
      synthetic.length,
      synthetic.mutableBytes
    )
    guard randomStatus == errSecSuccess else {
      return IOSCapabilityClassifier.classify(
        isSimulator: isSimulator,
        randomStatus: randomStatus,
        preflightCleanupStatus: errSecSuccess,
        addStatus: errSecSuccess,
        cleanupStatus: errSecSuccess
      )
    }

    var addQuery = identity
    addQuery[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    addQuery[kSecAttrSynchronizable] = false
    addQuery[kSecUseDataProtectionKeychain] = true
    addQuery[kSecValueData] = synthetic
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    let cleanupStatus = addStatus == errSecSuccess
      ? SecItemDelete(identity as CFDictionary)
      : errSecSuccess

    return IOSCapabilityClassifier.classify(
      isSimulator: isSimulator,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: addStatus,
      cleanupStatus: cleanupStatus
    )
  }

  private static var isSimulator: Bool {
    #if targetEnvironment(simulator)
      return true
    #else
      return false
    #endif
  }
}

extension NativeBridge: IOSSecurityLogHost {}
