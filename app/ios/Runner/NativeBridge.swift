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
  static let maximumPayloadBytes = 256 * 1024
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
    func bindWalletWork(_ root: IOSVaultStorageGate.Owner) -> Bool { owner.bindWalletWork(root) }
    func publishMultiWalletRetirement(publicFramePainted: Bool) {
      owner.publishMultiWalletRetirement(publicFramePainted: publicFramePainted)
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
  private(set) var testSigningRoundCancelIntake: ((VaultNativeToken) -> UInt32)?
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

  var cameraAuthorizationStatus: AVAuthorizationStatus {
    #if DEBUG
    if let testCameraAuthorized { return testCameraAuthorized() ? .authorized : .denied }
    #endif
    return AVCaptureDevice.authorizationStatus(for: .video)
  }
  var cameraAuthorized: Bool { cameraAuthorizationStatus == .authorized }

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
          self.handleExtraWord(SetupCall(), method, fields: fields, packet: packet, reply: reply)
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

  func revokeQrKeepAwake() {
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

  var accountDisplayIsSafe: Bool {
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

  // Only this file can construct the request after the common channel checks.
  struct ScanCall {
    let call: FlutterMethodCall
    let result: FlutterResult

    fileprivate init(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
      self.call = call
      self.result = result
    }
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
    if let method = IOSWalletPresentationMethod(rawValue: call.method) {
      method.handle(
        call.arguments, store: multiWallet, active: { self.lifecycleGate.ticketIfActive() != nil },
        context: avatarContext, update: updateSelectedWalletPresentation, result: result)
      return
    }
    switch call.method {
    case "readScreenLockAdvice":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid connection settings request.")); return
      }
      result(IOSScreenLockAdvice.read())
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
    case "readVaultUnlockSettings", "readVaultSigningSettings":
      IOSWalletSettingsChannel.read(
        call, selection: multiWallet,
        available: { self.lifecycleGate.ticketIfActive() != nil && !self.custodyUnavailable },
        result: result)
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      guard let change = IOSWalletSettingsChange(call, result: result) else { return }
      let requestedPolicy = change.policy
      guard lifecycleGate.ticketIfActive() != nil,
            biometricSettings == nil,
            !custodyUnavailable, walletAttempt == nil, walletPasscodeChange == nil,
            let presenter = recoveryPresentationSource(),
            presenter.viewIfLoaded?.window != nil,
            presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Biometric settings are unavailable now.")); return
      }
      guard let admission = change.prepare(
        gate: storageGate, selection: multiWallet, bind: bindWalletWork,
        admitted: { self.credentialOperations.didAdmitSecurityOwner() }, result: result
      ) else { return }
      let identity = admission.identity
      let selectedSession = admission.session
      let authorizationLifetime = admission.lifetime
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
        guard let direct = admission.direct,
              let deadline = authorizationLifetime.successfulAttemptDeadline else {
          admission.direct?.use.block(); admission.direct?.use.close(); admission.direct?.owner.close()
          result(Self.biometricSettingsResponse(.failure(.storage))); return
        }
        startSettings(direct.owner, direct.use, nil, deadline)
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
      handleSetupFlow(SetupCall(), call, result: result)
    case "beginWalletAddition":
      handleWalletAddition(SetupCall(), call, result: result)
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
      handleScan(ScanCall(call, result))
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

  static func jsonData(_ object: [String: Any]) -> Data? {
    guard JSONSerialization.isValidJSONObject(object) else { return nil }
    return try? JSONSerialization.data(withJSONObject: object)
  }
}

extension NativeBridge: IOSSecurityLogHost {}
