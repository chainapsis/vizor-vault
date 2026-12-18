import AVFoundation
import Flutter
import Foundation
import UIKit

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
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  static let shared = IOSAppE2E.makeBridge()
  #else
  static let shared = NativeBridge()
  #endif

  static let channelName = "com.keplr.vizor.vault/native"
  // Rust bounds its outputs, a round review among them, by the generated limit.
  static let maximumPayloadBytes = IOSSigningRoundLimits.maximumReviewBytes
  static let custodyAdmission = Notification.Name("com.keplr.vizor.vault.nativeCustodyAdmission")
  static let custodyResumed = Notification.Name("com.keplr.vizor.vault.nativeCustodyResumed")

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

  let rustQueue = DispatchQueue(label: "com.keplr.vizor.vault.native-rust")
  private(set) lazy var lifecycleGate = IOSLifecycleGate(admission: { [weak self] in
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
        self?.installCredentialCover(SessionCall())
        self?.lockMultiWalletAfterBackground(SessionCall())
      }
      if Thread.isMainThread { lock() } else { DispatchQueue.main.async(execute: lock) }
    })
  private var protectedDataAvailable: Bool {
    #if DEBUG
    if let testProtectedDataAvailable { return testProtectedDataAvailable() }
    #endif
    return UIApplication.shared.isProtectedDataAvailable
  }
  let cameraAdmissions = IOSCameraAdmissionRegistry()
  private let captureCleanupRegistry = IOSCaptureCleanupRegistry()
  let rustAdmission: IOSRustAdmission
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
  var storageGate: IOSVaultStorageGate { vault.storageGate }
  private lazy var nativeReset = IOSNativeResetWork(gate: storageGate)
  private(set) lazy var cameraPermission = IOSCameraPermissionOwner(gate: storageGate)
  private let recoveryAdmission = IOSRecoveryAdmission()
  private var recoveryPresenter: IOSRecoveryOwner?
  private var setupFlow: IOSSetupFlowOwner?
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

  // Only the channel dispatcher can enter the setup handlers. Only the
  // setup extension can request this transient view of the same bridge.
  struct SetupCall { fileprivate init() {} }

  struct SetupContext {
    fileprivate let owner: NativeBridge
    func lockMultiWalletForRecoveryEntry() throws { try owner.lockMultiWalletForRecoveryEntry() }
    func interruptWordDisplay(_ reason: String) { owner.interruptWordDisplay(reason) }
    func inspectVaultInventory() -> IOSVaultInventory { owner.inspectVaultInventory() }
    func bindWalletWork(_ root: IOSVaultStorageGate.Owner) -> Bool { owner.bindWalletWork(SessionCall(), root) }
    func publishMultiWalletRetirement(publicFramePainted: Bool) {
      owner.publishMultiWalletRetirement(SessionCall(), publicFramePainted: publicFramePainted)
    }
    #if DEBUG
    var testCapacityReached: (() throws -> Bool)? { owner.testCapacityReached }
    #endif
    var multiWallet: IOSMultiWalletStore { owner.multiWallet }
    var walletAttempt: IOSWalletPINAttemptFlow? { owner.walletAttempt }
    var walletPasscodeChange: IOSWalletPasscodeChangeFlow? { owner.walletPasscodeChange }
    var credentialMessenger: FlutterBinaryMessenger? { owner.credentialMessenger }
    var privateWorkEffects: IOSPrivateWorkEffects { owner.privateWorkEffects }
    var credentialOperations: IOSCredentialOperationOwner { owner.credentialOperations }
    var privacyCover: IOSAppPrivacyCover { owner.privacyCover }
    var recoveryAdmission: IOSRecoveryAdmission { owner.recoveryAdmission }
    var phraseAdmission: IOSRecoveryAdmission { owner.phraseAdmission }
    var phrasePresenter: IOSPhraseDisplayOwner? { owner.phrasePresenter }
    var passphraseAdmission: IOSRecoveryAdmission { owner.passphraseAdmission }
    var responseDisplayId: String? { owner.responseDisplayId }
    var securityLogObserver: IOSWalletSecurityLogObserver { owner.securityLogObserver }
    var recoveryPresentationSource: () -> UIViewController? { owner.recoveryPresentationSource }
    var protectedDataAvailable: Bool { owner.protectedDataAvailable }
    var wordDisplayCleanupFault: Bool {
      get { owner.wordDisplayCleanupFault }
      nonmutating set { owner.wordDisplayCleanupFault = newValue }
    }
    var extraWordInput: IOSExtraWordInputOwner? {
      get { owner.extraWordInput }
      nonmutating set { owner.extraWordInput = newValue }
    }
    var recoveryPresenter: IOSRecoveryOwner? {
      get { owner.recoveryPresenter }
      nonmutating set { owner.recoveryPresenter = newValue }
    }
    var setupFlow: IOSSetupFlowOwner? {
      get { owner.setupFlow }
      nonmutating set { owner.setupFlow = newValue }
    }
    var wordDisplayBorrow: IOSWordDisplayBorrow? {
      get { owner.wordDisplayBorrow }
      nonmutating set { owner.wordDisplayBorrow = newValue }
    }
    var wordDisplayEngine: ObjectIdentifier? {
      get { owner.wordDisplayEngine }
      nonmutating set { owner.wordDisplayEngine = newValue }
    }
    var quizAdvancePending: Bool {
      get { owner.quizAdvancePending }
      nonmutating set { owner.quizAdvancePending = newValue }
    }
    var quizCleanupResult: Bool? {
      get { owner.quizCleanupResult }
      nonmutating set { owner.quizCleanupResult = newValue }
    }
    var quizReadCleanup: ((Bool) -> Void)? {
      get { owner.quizReadCleanup }
      nonmutating set { owner.quizReadCleanup = newValue }
    }
  }

  func setupContext(_: SetupAccess) -> SetupContext { SetupContext(owner: self) }

  // Only this file can initiate a private session command. The session extension
  // reads live bridge state through a transient view; it owns no second session.
  struct SessionCall { fileprivate init() {} }

  struct SessionContext {
    fileprivate let owner: NativeBridge
    var call: SessionCall { SessionCall() }
    func userLockRetryIsRequired() -> Bool { owner.userLockRetryIsRequired() }
    func publishSessionState() -> Bool { owner.publishSessionState() }
    func interruptWordDisplay(_ reason: String) { owner.interruptWordDisplay(reason) }
    func readAutoLockDelay() throws -> Int { try owner.readAutoLockDelay() }
    func interruptNativeReset() { owner.interruptNativeReset() }

    var wordCoverReason: String? {
      get { owner.wordCoverReason }
      nonmutating set { owner.wordCoverReason = newValue }
    }
    var autoLock: IOSAutoLockController { owner.autoLock }
    var multiWallet: IOSMultiWalletStore { owner.multiWallet }
    var biometricSettings: IOSBiometricSettingsOperation? { owner.biometricSettings }
    var walletAttempt: IOSWalletPINAttemptFlow? {
      get { owner.walletAttempt }
      nonmutating set { owner.walletAttempt = newValue }
    }
    var walletAttemptKind: IOSWalletAttemptKind? {
      get { owner.walletAttemptKind }
      nonmutating set { owner.walletAttemptKind = newValue }
    }
    var walletAttemptRequestId: String? {
      get { owner.walletAttemptRequestId }
      nonmutating set { owner.walletAttemptRequestId = newValue }
    }
    var walletPasscodeChange: IOSWalletPasscodeChangeFlow? {
      get { owner.walletPasscodeChange }
      nonmutating set { owner.walletPasscodeChange = newValue }
    }
    var walletPasscodeChangeRequestId: String? {
      get { owner.walletPasscodeChangeRequestId }
      nonmutating set { owner.walletPasscodeChangeRequestId = newValue }
    }
    var walletPasscodeChangeReply: ((Result<Void, IOSVaultFailure>) -> Void)? {
      get { owner.walletPasscodeChangeReply }
      nonmutating set { owner.walletPasscodeChangeReply = newValue }
    }
    var completedPasscodeChangeParents: [(id: String, expired: Bool)] {
      get { owner.completedPasscodeChangeParents }
      nonmutating _modify { yield &owner.completedPasscodeChangeParents }
    }
    var credentialPrompt: IOSCredentialPrompt? {
      get { owner.credentialPrompt }
      nonmutating set { owner.credentialPrompt = newValue }
    }
    var privacyWindow: UIWindow? {
      get { owner.privacyWindow }
      nonmutating set { owner.privacyWindow = newValue }
    }
    var credentialBackgroundEpoch: UInt64 {
      get { owner.credentialBackgroundEpoch }
      nonmutating set { owner.credentialBackgroundEpoch = newValue }
    }
    var privateWorkEffects: IOSPrivateWorkEffects { owner.privateWorkEffects }
    var credentialOperations: IOSCredentialOperationOwner { owner.credentialOperations }
    var privacyCover: IOSAppPrivacyCover { owner.privacyCover }
    var multiWalletMutationLock: NSLock { owner.multiWalletMutationLock }
    var multiWalletMutationEpoch: UInt64 {
      get { owner.multiWalletMutationEpoch }
      nonmutating set { owner.multiWalletMutationEpoch = newValue }
    }
    var sessionLockTask: UInt64? {
      get { owner.sessionLockTask }
      nonmutating set { owner.sessionLockTask = newValue }
    }
    var sessionLockWaiters: [UInt64: [(VaultSessionTransitionResult) -> Void]] {
      get { owner.sessionLockWaiters }
      nonmutating _modify { yield &owner.sessionLockWaiters }
    }
    var sessionLockReply: (UInt64, VaultSessionTransitionResult)? {
      get { owner.sessionLockReply }
      nonmutating set { owner.sessionLockReply = newValue }
    }
    var sessionTransitions: IOSSessionTransitions { owner.sessionTransitions }
    var sessionLockPending: Bool { owner.sessionLockPending }
    var sessionLockInFlight: Bool { owner.sessionLockInFlight }
    var backgroundRetirementTask: UIBackgroundTaskIdentifier {
      get { owner.backgroundRetirementTask }
      nonmutating set { owner.backgroundRetirementTask = newValue }
    }
    var multiWalletForegroundResumePending: Bool {
      get { owner.multiWalletForegroundResumePending }
      nonmutating set { owner.multiWalletForegroundResumePending = newValue }
    }
    var sessionLockForegroundRetryPending: Bool {
      get { owner.sessionLockForegroundRetryPending }
      nonmutating set { owner.sessionLockForegroundRetryPending = newValue }
    }
    var sessionLockNeedsExplicitRetry: Bool {
      get { owner.sessionLockNeedsExplicitRetry }
      nonmutating set { owner.sessionLockNeedsExplicitRetry = newValue }
    }
    var sessionLockRequestGeneration: UInt64 {
      get { owner.sessionLockRequestGeneration }
      nonmutating set { owner.sessionLockRequestGeneration = newValue }
    }
    var sessionLifecycleFenceQueued: Bool {
      get { owner.sessionLifecycleFenceQueued }
      nonmutating set { owner.sessionLifecycleFenceQueued = newValue }
    }
    var multiWalletCleanupFault: Bool {
      get { owner.multiWalletCleanupFault }
      nonmutating set { owner.multiWalletCleanupFault = newValue }
    }
    var recoveryAdmission: IOSRecoveryAdmission { owner.recoveryAdmission }
    var recoveryPresenter: IOSRecoveryOwner? { owner.recoveryPresenter }
    var setupFlow: IOSSetupFlowOwner? { owner.setupFlow }
    var phraseAdmission: IOSRecoveryAdmission { owner.phraseAdmission }
    var phrasePresenter: IOSPhraseDisplayOwner? { owner.phrasePresenter }
    var wordDisplayBorrow: IOSWordDisplayBorrow? { owner.wordDisplayBorrow }
    var passphraseAdmission: IOSRecoveryAdmission { owner.passphraseAdmission }
    var extraWordInput: IOSExtraWordInputOwner? { owner.extraWordInput }
    var accountRevealObservation: (id: String, value: [String: Any], current: () -> Bool)? {
      get { owner.accountRevealObservation }
      nonmutating set { owner.accountRevealObservation = newValue }
    }
    var accountRevealId: String? {
      get { owner.accountRevealId }
      nonmutating set { owner.accountRevealId = newValue }
    }
    var accountDisplayId: String? { owner.accountDisplayId }
    var responseDisplayId: String? { owner.responseDisplayId }
    var qrPresentation: IOSQrPresentationController<IOSSceneQrPresentationEffects>? { owner.qrPresentation }
    var accountStorageOwner: IOSVaultStorageGate.Owner? { owner.accountStorageOwner }
    var accountCleanup: IOSAccountCleanup { owner.accountCleanup }
    var sessionNativeCleanupFault: Bool { owner.sessionNativeCleanupFault }
    var channel: FlutterMethodChannel? { owner.channel }
    var connectionPath: IOSConnectionPathMonitor { owner.connectionPath }
    var recoveryPresentationSource: () -> UIViewController? { owner.recoveryPresentationSource }
    #if DEBUG
    var testPresentationSafe: (() -> Bool)? { owner.testPresentationSafe }
    #endif
  }

  func sessionContext(_: SessionAccess) -> SessionContext { SessionContext(owner: self) }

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

  private var qrPresentation: IOSQrPresentationController<IOSSceneQrPresentationEffects>?
  let idlePreferences = IOSIdlePreferenceController.shared
  private(set) lazy var requestKeepAwake = IOSRequestKeepAwakeController(idle: idlePreferences)
  private var accountStorageOwner: IOSVaultStorageGate.Owner?
  private let accountCleanup = IOSAccountCleanup()
  private(set) lazy var preparedRoundHandoff = makePreparedRoundHandoff()
  private(set) lazy var signingRounds = makeSigningRounds(privateWorkEffects: privateWorkEffects)
  private var addressWork: IOSPrivateWork = IOSRustPrivateWork(kind: VAULT_WORK_ADDRESS_SCAN)
  private(set) lazy var addressScans = makeAddressScans(addressWork: addressWork, privateWorkEffects: privateWorkEffects)
  let scanPreviewPresentation = IOSScanPreviewPresentation()

  private(set) lazy var unifiedScans: IOSUnifiedScanCoordinator = makeUnifiedScans(
    privateWorkEffects: privateWorkEffects, captureCleanupRegistry: captureCleanupRegistry)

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
  var scanAdmissionFault: Bool {
    recoveryAdmission.hasFault || phraseAdmission.hasFault || passphraseAdmission.hasFault
  }

  var scanAdmissionUnavailable: Bool {
    recoveryAdmission.unavailable || phraseAdmission.unavailable || passphraseAdmission.unavailable
  }

  func admitScanApproval() { credentialOperations.didAdmitSecurityOwner() }
  func refuseScanApproval() { credentialOperations.requireTerminalStartReply() }
  func protectScanRetirement() { privacyCover.require() }

  enum ScanEvent: String {
    case privacyRevoked, selectedScanStateChanged, unifiedScanEvent, sharedSpendEvent
  }

  func sendScanEvent(_ event: ScanEvent, arguments: [String: Any]) {
    channel?.invokeMethod(event.rawValue, arguments: arguments)
  }

  func concealScanResponse(_ id: String) {
    _ = qrPresentation?.end(id: id)
    if responseDisplayId == id { responseDisplayId = nil }
  }

  func recordScanResponse(_ value: [String: Any]) {
    responseDisplayId = value["displayId"] as? String
  }

  var custodyUnavailable: Bool {
    sessionLifecycleFenceQueued || sessionLockPending || multiWalletCleanupFault || scanPreviewPresentation.hasWork || vault.isBusy || vault.hasCleanupFault || storageGate.removalPending || cameraPermission.isPending ||
      recoveryAdmission.unavailable || phraseAdmission.unavailable || passphraseAdmission.unavailable || hasAccountReveal ||
      signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault
  }
  enum VaultObservationAvailability {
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
        self?.installCredentialCover(SessionCall())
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
        self.resumeCustodyIfReady(SessionCall())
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
  private(set) var testSigningRoundCancelIntake: ((VaultNativeToken) -> UInt32)?
  var testMultiWalletBackgroundLock: (() throws -> Void)?
  var testMultiWalletBackgroundLockDidFinish: (() -> Void)?
  var testExplicitLockDeadlineCreated: ((DispatchWorkItem) -> Void)?
  var testBeforeLifecycleLockFence: (() -> Void)?
  var testSessionLockDidClaim: ((UInt64) -> Void)?
  var testSessionLockDidStep: ((VaultSessionTransitionResult) -> Void)?
  var testDeferSessionLockStep: ((@escaping () -> Void) -> Void)?
  var testLifecycleLockDidFence: (() -> Void)?
  func testRequestLifecycleLock() { lockMultiWalletAfterBackground(SessionCall()) }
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

  enum SelectedWalletReadiness {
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

  var cameraAuthorizationStatus: AVAuthorizationStatus {
    #if DEBUG
    if let testCameraAuthorized { return testCameraAuthorized() ? .authorized : .denied }
    #endif
    return AVCaptureDevice.authorizationStatus(for: .video)
  }
  var cameraAuthorized: Bool { cameraAuthorizationStatus == .authorized }

  func notifyPrivacyCoverMayBeRemovedIfSafe() {
    precondition(Thread.isMainThread)
    privacyCover.retryIfSafe()
    if !requiresPrivacyCover {
      NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
    }
  }

  func retryPrivacyCoverIfSafe() { privacyCover.retryIfSafe() }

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
      cancelDisplayedAccount(PurposeCall(), id: display)
    }
    credentialOperations.revoke(reason: "detached")
    retireWalletCredentialWork(SessionCall())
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
          self.handleExtraWord(SetupCall(), method, fields: fields, packet: packet, reply: reply)
        } else if method == "privacyAttach" {
          guard Set(fields.keys) == ["version"], case .integer(1)? = fields["version"] else {
            reply(IOSCredentialOperationOwner.failure(String(repeating: "0", count: 64), "invalidRequest")); return
          }
          self.bindPrivacyWindow(SessionCall())
          let engine = self.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
          reply(["version": 1, "attached": true])
          DispatchQueue.main.async { [weak self] in
            guard let self, self.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == engine else { return }
            self.bindPrivacyWindow(SessionCall())
            self.privacyCover.attach()
          }
        } else if method == "wordDisplay.setup.advance" || method == "quizDisplay.setup.choose" {
          self.handleSetupDisplay(SetupCall(), method, fields: fields, packet: packet, reply: reply)
        } else if method.hasPrefix("wordDisplay.") {
          self.handleWordDisplay(SetupCall(), method, fields: fields, packet: packet, reply: reply)
        } else if method.hasPrefix("recoveryInput.") {
          self.handleRecoveryInput(SetupCall(), method, fields: fields, packet: packet, engine: messenger, reply: reply)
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
      self.handle(PurposeCall(), call) { [weak self, weak channel] value in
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

  // Only the bridge admits channel calls. Only the routing extension can
  // obtain this live view of the bridge, including inside delayed callbacks.
  struct PurposeCall { fileprivate init() {} }

  struct PurposeContext {
    fileprivate let owner: NativeBridge
    var sessionCall: SessionCall { SessionCall() }
    var setupCall: SetupCall { SetupCall() }
    var autoLock: IOSAutoLockController { owner.autoLock }
    var multiWallet: IOSMultiWalletStore { owner.multiWallet }
    var biometricSettings: IOSBiometricSettingsOperation? {
      get { owner.biometricSettings }
      nonmutating set { owner.biometricSettings = newValue }
    }
    var biometricSettingsProvider: IOSBiometricSettingsProvider { owner.biometricSettingsProvider }
    var walletAttempt: IOSWalletPINAttemptFlow? { owner.walletAttempt }
    var walletAttemptKind: IOSWalletAttemptKind? { owner.walletAttemptKind }
    var walletAttemptRequestId: String? { owner.walletAttemptRequestId }
    var walletPasscodeChange: IOSWalletPasscodeChangeFlow? { owner.walletPasscodeChange }
    var walletPasscodeChangeRequestId: String? { owner.walletPasscodeChangeRequestId }
    var walletPasscodeChangeReply: ((Result<Void, IOSVaultFailure>) -> Void)? {
      get { owner.walletPasscodeChangeReply }
      nonmutating set { owner.walletPasscodeChangeReply = newValue }
    }
    var credentialPrompt: IOSCredentialPrompt? { owner.credentialPrompt }
    var credentialMessenger: FlutterBinaryMessenger? { owner.credentialMessenger }
    var credentialBackgroundEpoch: UInt64 { owner.credentialBackgroundEpoch }
    var privateWorkEffects: IOSPrivateWorkEffects { owner.privateWorkEffects }
    var credentialOperations: IOSCredentialOperationOwner { owner.credentialOperations }
    var privacyCover: IOSAppPrivacyCover { owner.privacyCover }
    var selectedAuthorizationPresenter: IOSSelectedWalletAuthorizationPresenter { owner.selectedAuthorizationPresenter }
    var multiWalletMutationLock: NSLock { owner.multiWalletMutationLock }
    var multiWalletMutationEpoch: UInt64 { owner.multiWalletMutationEpoch }
    var sessionSnapshot: IOSSessionSnapshot { owner.sessionSnapshot }
    var nativeReset: IOSNativeResetWork { owner.nativeReset }
    var recoveryAdmission: IOSRecoveryAdmission { owner.recoveryAdmission }
    var recoveryPresenter: IOSRecoveryOwner? { owner.recoveryPresenter }
    var setupFlow: IOSSetupFlowOwner? { owner.setupFlow }
    var phraseAdmission: IOSRecoveryAdmission { owner.phraseAdmission }
    var phrasePresenter: IOSPhraseDisplayOwner? {
      get { owner.phrasePresenter }
      nonmutating set { owner.phrasePresenter = newValue }
    }
    var phraseAuthorizationReady: (() -> Void)? {
      get { owner.phraseAuthorizationReady }
      nonmutating set { owner.phraseAuthorizationReady = newValue }
    }
    var wordDisplayBorrow: IOSWordDisplayBorrow? { owner.wordDisplayBorrow }
    var completedPhraseParents: [String] { owner.completedPhraseParents }
    var passphraseAdmission: IOSRecoveryAdmission { owner.passphraseAdmission }
    var extraWordInput: IOSExtraWordInputOwner? { owner.extraWordInput }
    var accountRevealObservation: (id: String, value: [String: Any], current: () -> Bool)? {
      get { owner.accountRevealObservation }
      nonmutating set { owner.accountRevealObservation = newValue }
    }
    var accountRevealId: String? {
      get { owner.accountRevealId }
      nonmutating set { owner.accountRevealId = newValue }
    }
    var accountDisplayId: String? {
      get { owner.accountDisplayId }
      nonmutating set { owner.accountDisplayId = newValue }
    }
    var responseDisplayId: String? {
      get { owner.responseDisplayId }
      nonmutating set { owner.responseDisplayId = newValue }
    }
    var qrPresentation: IOSQrPresentationController<IOSSceneQrPresentationEffects>? { owner.qrPresentation }
    var accountStorageOwner: IOSVaultStorageGate.Owner? {
      get { owner.accountStorageOwner }
      nonmutating set { owner.accountStorageOwner = newValue }
    }
    var accountCleanup: IOSAccountCleanup { owner.accountCleanup }
    var sessionNativeCleanupFault: Bool { owner.sessionNativeCleanupFault }
    var sessionDeliveryFailed: Bool { owner.sessionDeliveryFailed }
    var vaultObservationAvailability: VaultObservationAvailability { owner.vaultObservationAvailability }
    var securityLogObserver: IOSWalletSecurityLogObserver { owner.securityLogObserver }
    var connectionPath: IOSConnectionPathMonitor { owner.connectionPath }
    var recoveryPresentationSource: () -> UIViewController? { owner.recoveryPresentationSource }
    #if DEBUG
    var testCapabilities: (() -> [String: Any])? { owner.testCapabilities }
    #endif

    func appendCompletedPhrase(_ id: String) {
      owner.completedPhraseParents.append(id)
      if owner.completedPhraseParents.count > 8 { owner.completedPhraseParents.removeFirst() }
    }

    func bootstrapExperimentalSettings() { owner.bootstrapExperimentalSettings() }
    func experimentalSetting(_ method: String) -> IOSExperimentalSettings? { owner.experimentalSetting(method) }
    func sessionDeliveryDidFail() { owner.sessionDeliveryDidFail() }
    func contextError(_ failure: IOSSessionSnapshot.Failure, completion: Bool) -> FlutterError {
      owner.contextError(failure, completion: completion)
    }
    func inspectVaultObservation() -> IOSVaultInventoryObservation { owner.inspectVaultObservation() }
    func selectedWalletReadiness() -> SelectedWalletReadiness { owner.selectedWalletReadiness() }
    func lockMultiWalletForRecoveryEntry() throws { try owner.lockMultiWalletForRecoveryEntry() }
    func readAutoLockDelay() throws -> Int { try owner.readAutoLockDelay() }
    func writeAutoLockDelay(_ seconds: Int) throws { try owner.writeAutoLockDelay(seconds) }
    func avatarContext() -> IOSAvatarContext? { owner.avatarContext() }
    func updateSelectedWalletPresentation(
      name: String?, avatar: UInt8?, expectedSession: IOSWalletSelectionSession,
      completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
    ) {
      owner.updateSelectedWalletPresentation(
        name: name, avatar: avatar, expectedSession: expectedSession, completion: completion)
    }
    func dispatchNativeReset(_ input: Data, ticket: IOSLifecycleGate.Ticket, result: @escaping FlutterResult) {
      owner.dispatchNativeReset(input, ticket: ticket, result: result)
    }
  }

  func purposeContext(_: PurposeAccess) -> PurposeContext { PurposeContext(owner: self) }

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
    guard bindWalletWork(SessionCall(), owner) else { use.close(); owner.close(); completion(.failure(.busy)); return }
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

  static func jsonData(_ object: [String: Any]) -> Data? {
    guard JSONSerialization.isValidJSONObject(object) else { return nil }
    return try? JSONSerialization.data(withJSONObject: object)
  }
}

extension NativeBridge: IOSSecurityLogHost {}
