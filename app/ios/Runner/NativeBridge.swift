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

final class NativeBridge {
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
    self?.lifecycle.admitsProtectedWork() == true
  })
  private var protectedDataObserver: NSObjectProtocol?
  private var protectedDataAvailableObserver: NSObjectProtocol?
  private var wordCoverObserver: NSObjectProtocol?
  private var wordCoverReason: String?
  private var wordDisplayCleanupFault = false
  private var lifecycle: IOSLifecycleDriver { vault.lifecycleDriver }
  private var protectedDataAvailable: Bool {
    #if DEBUG
    if let testProtectedDataAvailable { return testProtectedDataAvailable() }
    #endif
    return UIApplication.shared.isProtectedDataAvailable
  }
  let cameraAdapter = IOSRustCameraAdapter()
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
  private lazy var rustCredentialRelay = IOSRustCredentialRelay(
    worker: rustQueue,
    workEffects: privateWorkEffects,
    storageGate: storageGate,
    effects: .init(
      readRoot: { [multiWallet] body in try multiWallet.readRootRecordForRust(body) },
      prepareSetupStore: { [multiWallet] in try multiWallet.prepareEmptyStoreForRecoveryEntry() },
      readPolicy: { [multiWallet] identity in try multiWallet.readPolicyForRust(identity) },
      evaluateBiometric: { [multiWallet] identity, current in
        multiWallet.evaluateBiometricForRust(identity, current: current)
      },
      retireBiometric: { [multiWallet] identity in try multiWallet.retireBiometricForRust(identity) },
      ensureSecurityLog: { [multiWallet] in multiWallet.ensureSecurityLogForRust() },
      onDeleteCompleted: { [weak self] in
        guard let self else { return }
        self.qrPresentation?.revokeAll()
        self.responseDisplayId = nil
        self.accountDisplayId = nil
        self.accountRevealObservation = nil
      },
      biometryDisplayName: { IOSVaultBiometrics.displayName() },
      lockAfterCancelledUnlock: { [multiWallet] in try multiWallet.lockUntilSettled() },
      unlockCompletedPayload: { [weak self] in
        guard let self else { return nil }
        let opened = self.inspectVaultObservation()
        guard opened.state == .locked,
              case .ready = self.selectedWalletReadiness() else { return nil }
        return ["version": 2, "status": "opened", "inventory": opened.wire]
      },
      selectedSession: { [weak self] in try? self?.multiWallet.selectionSession().wire },
      clock: { try IOSWalletNative.clock() },
      safe: { [weak self] in
        guard let self else { return false }
        return self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe
      },
      sendRevoked: { [weak self] operation, reason in
        self?.credentialChannel?.invoke("operationRevoked",
          fields: ["version": 1, "operation": operation, "reason": reason]) { _ in }
      },
      applyResult: { [weak self] result in self?.lifecycle.apply(result) },
      wake: { [weak self] in _ = self?.lifecycle.send(VAULT_LIFECYCLE_WAKE) }
    ),
    onSettlement: { [weak self] in self?.privacyCover.observeOperationSettlement() })
  private lazy var privacyCover: IOSAppPrivacyCover = IOSAppPrivacyCover(
    safe: { [weak self] in
      guard let self, let window = self.privacyWindow else { return false }
      return self.wordDisplayBorrow?.isOpen != true && self.setupFlow?.quizDisplayActive != true && !self.wordDisplayCleanupFault &&
        self.lifecycleGate.foregroundActive && self.protectedDataAvailable &&
        self.accountDisplayIsSafe && !self.blocksPrivacyCoverRemoval &&
        self.recoveryPresentationSource()?.viewIfLoaded?.window === window
    }, facts: { [weak self] in self?.privacyNativeFacts ?? VAULT_PRIVACY_NATIVE_FAULT },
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
  var testRustCredentialRelay: IOSRustCredentialRelay { rustCredentialRelay }
  var testCredentialInputIsActive: Bool { credentialOperations.testAcceptsSubmission }
  var testPrivacyPeerAttached: Bool { credentialChannel?.peerAttached == true }
  var testScreenshotBlocked: (() -> Void)?
  func testEnqueueRustWork(_ work: @escaping () -> Void) { rustQueue.async(execute: work) }
  var testBackgroundLockIsInFlight: Bool { lifecycle.draining || sessionLockInFlight }
  #endif
  private let multiWalletMutationLock = NSLock()
  // Existing OS worker cancellation fence, never a Dart session revision.
  private var multiWalletMutationEpoch: UInt64 = 1
  private var sessionSnapshot = IOSSessionSnapshot()
  private var sessionTransitions: IOSSessionTransitions { vault.sessionTransitions }
  private var sessionLockPending: Bool {
    sessionTransitions.state().flags & VAULT_SESSION_LOCK_PENDING != 0
  }
  private var sessionLockInFlight: Bool {
    sessionTransitions.state().flags & VAULT_SESSION_LOCK_IN_FLIGHT != 0
  }
  private var sessionLockFailed: Bool {
    sessionTransitions.state().flags & VAULT_SESSION_LOCK_FAILURE != 0
  }
  private var backgroundRetirementTask: UIBackgroundTaskIdentifier = .invalid
  private var multiWalletForegroundResumePending = false
  private var multiWalletCleanupFault = false
  var storageGate: IOSVaultStorageGate { vault.storageGate }
  private(set) lazy var cameraPermission = IOSCameraPermissionBridge(
    sendEvent: { [weak self] event, arg in self?.lifecycle.send(event, arg) })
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
    func admissionFacts(foreground: Bool) -> UInt32 { owner.nativeFacts(foreground: foreground) }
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
    var rustCredentialRelay: IOSRustCredentialRelay { owner.rustCredentialRelay }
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
    func publishSessionState() -> Bool { owner.publishSessionState() }
    func interruptWordDisplay(_ reason: String) { owner.interruptWordDisplay(reason) }

    var wordCoverReason: String? {
      get { owner.wordCoverReason }
      nonmutating set { owner.wordCoverReason = newValue }
    }
    var lifecycle: IOSLifecycleDriver { owner.lifecycle }
    var protectedDataAvailable: Bool { owner.protectedDataAvailable }
    var multiWallet: IOSMultiWalletStore { owner.multiWallet }
    var biometricSettings: IOSBiometricSettingsOperation? { owner.biometricSettings }
    var walletAttempt: IOSWalletPINAttemptFlow? {
      get { owner.walletAttempt }
      nonmutating set { owner.walletAttempt = newValue }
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
    var rustCredentialRelay: IOSRustCredentialRelay { owner.rustCredentialRelay }
    var privacyCover: IOSAppPrivacyCover { owner.privacyCover }
    var securityLogObserver: IOSWalletSecurityLogObserver { owner.securityLogObserver }
    var multiWalletMutationLock: NSLock { owner.multiWalletMutationLock }
    var multiWalletMutationEpoch: UInt64 {
      get { owner.multiWalletMutationEpoch }
      nonmutating set { owner.multiWalletMutationEpoch = newValue }
    }
    var sessionLockPending: Bool { owner.sessionLockPending }
    var backgroundRetirementTask: UIBackgroundTaskIdentifier {
      get { owner.backgroundRetirementTask }
      nonmutating set { owner.backgroundRetirementTask = newValue }
    }
    var multiWalletForegroundResumePending: Bool {
      get { owner.multiWalletForegroundResumePending }
      nonmutating set { owner.multiWalletForegroundResumePending = newValue }
    }
    var multiWalletCleanupFault: Bool {
      get { owner.multiWalletCleanupFault }
      nonmutating set { owner.multiWalletCleanupFault = newValue }
    }
    var recoveryAdmission: IOSRecoveryAdmission { owner.recoveryAdmission }
    var recoveryPresenter: IOSRecoveryOwner? { owner.recoveryPresenter }
    var setupFlow: IOSSetupFlowOwner? { owner.setupFlow }
    var phrasePresenter: IOSPhraseDisplayOwner? { owner.phrasePresenter }
    var wordDisplayBorrow: IOSWordDisplayBorrow? { owner.wordDisplayBorrow }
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
  func policySetting(_ setting: UInt32, _ op: UInt32, _ value: UInt32, facts: UInt32,
                     completion: @escaping (UInt32, UInt32) -> Void) {
    rustQueue.async {
      let answer = IOSPolicySettings.shared.call(setting, op, value, facts: facts)
      DispatchQueue.main.async { completion(answer.0, answer.1) }
    }
  }

  /// Native admission facts for the settings policy. A displayed shared
  /// response QR is reported as OPERATION, matching Android so Rust refuses
  /// one-time SET before publishing OFF.
  func policyFacts() -> UInt32 {
    nativeFacts(foreground: lifecycleGate.ticketIfActive() != nil)
      | (responseDisplayId == nil ? 0 : VAULT_FACT_OPERATION)
  }

  func bootstrapExperimentalSettings() {
    rustQueue.async { _ = IOSPolicySettings.shared.call(
      VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION, VAULT_POLICY_OP_BOOTSTRAP, 0,
      facts: 0) }
  }

  private var qrPresentation: IOSQrPresentationController<IOSSceneQrPresentationEffects>?
  let idlePreferences = IOSIdlePreferenceController.shared
  private(set) lazy var requestKeepAwake = IOSRequestKeepAwakeController(idle: idlePreferences)
  private var accountStorageOwner: IOSVaultStorageGate.Owner?
  private let accountCleanup = IOSAccountCleanup()
  private(set) lazy var signingRounds = makeSigningRounds(privateWorkEffects: privateWorkEffects)
  private(set) lazy var addressScans = makeAddressScans(lifecycle: lifecycle, privateWorkEffects: privateWorkEffects)

  private(set) lazy var unifiedScans: IOSUnifiedScanCoordinator = makeUnifiedScans(
    privateWorkEffects: privateWorkEffects)

  var hasPhrasePresentation: Bool { phrasePresenter != nil }
  var hasPrivateAccountDisplay: Bool { accountDisplayId != nil || accountCleanup.isBusy }
  var hasAccountReveal: Bool { accountRevealId != nil || accountDisplayId != nil || accountCleanup.isBusy }
  var hasPrivatePresentation: Bool { credentialOperations.hasPrivateWork || rustCredentialRelay.hasActiveFlow || walletPasscodeChange != nil || setupFlow?.isTerminal == false || biometricSettings != nil || phraseAdmission.unavailable || passphraseAdmission.unavailable || hasAccountReveal || signingRounds.hasPrivatePresentation || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasPrivatePresentation }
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
      (!guidance && (multiWalletCleanupFault || sessionLockPending ||
        recoveryAdmission.hasFault || phraseAdmission.hasFault || passphraseAdmission.hasFault || vault.hasCleanupFault)) ||
      biometricSettings?.requiresPrivacyCover == true ||
      // An admitted account display is private content, not pending cleanup.
      // hasAccountReveal retains lifecycle/capture revocation for that content.
      cameraAdapter.requiresPrivacyCover || cameraAdapter.hasCleanupFault() || accountCleanup.isBusy || signingRounds.requiresPrivacyCover ||
      addressScans.requiresPrivacyCover || unifiedScans.requiresPrivacyCover
  }
  /// Raw OS observations only. Deferred inventory is not a native decision
  /// about the selected/viewing identity or an outstanding Rust Lock.
  private var privacyNativeFacts: UInt32 {
    var facts: UInt32 = 0
    if lifecycleGate.foregroundActive, protectedDataAvailable,
       privacyWindow != nil, accountDisplayIsSafe { facts |= VAULT_PRIVACY_OS_SAFE }
    if wordDisplayBorrow?.isOpen == true || setupFlow?.quizDisplayActive == true { facts |= VAULT_PRIVACY_WORD_BORROW }
    if wordDisplayCleanupFault || multiWalletCleanupFault || recoveryAdmission.hasFault ||
       phraseAdmission.hasFault || passphraseAdmission.hasFault || vault.hasCleanupFault ||
       cameraAdapter.hasCleanupFault() { facts |= VAULT_PRIVACY_NATIVE_FAULT }
    guard protectedDataAvailable, privacyWindow != nil, !sessionLockPending, !sessionNativeCleanupFault,
          !nativeOperationActive, !cameraAdapter.hasCamera, !signingRounds.hasOwner,
          !addressScans.hasOwner, !unifiedScans.hasOwner, credentialOperations.operationID == nil,
          walletPasscodeChange == nil, setupFlow?.isTerminal != false else { return facts }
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
      unifiedScans.hasCleanupFault || cameraAdapter.hasCleanupFault()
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
  func admitScanApproval() {
    if rustCredentialRelay.ownsPendingParent(method: "finishSharedSpend") {
      rustCredentialRelay.didAdmitParent()
    } else if credentialOperations.operationID != nil {
      credentialOperations.didAdmitSecurityOwner()
    }
  }
  func refuseScanApproval() {
    if rustCredentialRelay.ownsPendingParent(method: "finishSharedSpend") {
      rustCredentialRelay.requireTerminalStartReply()
    } else if credentialOperations.operationID != nil {
      credentialOperations.requireTerminalStartReply()
    }
  }
  func protectScanRetirement() { privacyCover.require() }
  func endSigningApproval(expired: Bool) {
    if expired { rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_EXPIRED) }
    vault.endSigningApproval(expired ? .expired : .cancelled)
  }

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

  /// Native work that Rust's registry cannot describe on its own.
  private var nativeOperationActive: Bool {
    vault.isBusy || storageGate.removalPending || recoveryAdmission.isBusy ||
      phraseAdmission.isBusy || passphraseAdmission.isBusy || hasAccountReveal
  }
  /// Rust's one admission decision; nil admits. Native adds only facts it alone can see.
  func admissionFailure(_ purpose: UInt32, stale: Bool = false) -> IOSVaultFailure? {
    switch vault_admission(purpose, nativeFacts(foreground: lifecycleGate.ticketIfActive() != nil) | (stale ? VAULT_FACT_STALE : 0)) {
    case VAULT_ADMISSION_OK: return nil
    case VAULT_ADMISSION_INACTIVE: return .inactive
    case VAULT_ADMISSION_BUSY: return .busy
    default: return .storage
    }
  }
  private func nativeFacts(foreground: Bool) -> UInt32 {
    Self.facts([
      (VAULT_FACT_FOREGROUND, foreground),
      (VAULT_FACT_CLEANUP_FAULT, sessionNativeCleanupFault),
      (VAULT_FACT_ROOT, storageGate.currentOwner != nil || storageGate.removalPending),
      (VAULT_FACT_OPERATION, nativeOperationActive),
    ])
  }
  static func facts(_ seen: [(UInt32, Bool)]) -> UInt32 { seen.reduce(0) { $1.1 ? $0 | $1.0 : $0 } }
  /// What a user Lock may join. It needs the OS foreground, not an admission.
  private var lifecycleFacts: UInt32 {
    nativeFacts(foreground: lifecycleGate.foregroundActive) | Self.facts([
      (VAULT_FACT_ROOT_REGISTERED, storageGate.currentOwner.map(privateWorkEffects.ownsRoot) ?? false),
      (VAULT_FACT_OPERATION, walletAttempt != nil || walletPasscodeChange != nil || responseDisplayId != nil),
      (VAULT_FACT_EXCLUSIVE, storageGate.removalPending || storageGate.hasObservations),
      (VAULT_FACT_UNREGISTERED, credentialOperations.hasPrivateWork && !privateWorkEffects.hasWork),
      (VAULT_FACT_UNCOVERED, lifecycleGate.foregroundActive && !privacyCover.requiresCover),
    ])
  }
  /// Replies with Rust's refusal and returns true, or leaves the reply to the admitted caller.
  func refuses(_ purpose: UInt32, _ result: FlutterResult, _ message: String, stale: Bool = false) -> Bool {
    guard let failure = admissionFailure(purpose, stale: stale) else { return false }
    // Rust's storage reason keeps its own message; it is never reported as a busy owner.
    result(Self.flutterError(failure: failure, message: failure == .storage ? "Custody cleanup was not confirmed." : message))
    return true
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
  lazy var securityLogObserver = IOSWalletSecurityLogObserver(bridge: self)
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
      cleanupFault: cameraAdapter.hasCleanupFault(),
      cameraOwner: cameraAdapter.hasCamera,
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
    cameraAdapter.attachBridge(self)
    installAutoLockProtection()
    multiWallet.onClearedFailures = { [weak self] in
      DispatchQueue.main.async { self?.securityLogObserver.flushPending() }
    }
  }

  deinit {
    if let protectedDataObserver { NotificationCenter.default.removeObserver(protectedDataObserver) }
    if let protectedDataAvailableObserver { NotificationCenter.default.removeObserver(protectedDataAvailableObserver) }
    if let wordCoverObserver { NotificationCenter.default.removeObserver(wordCoverObserver) }
  }

  private func installAutoLockProtection() {
    _ = lifecycleGate
    lifecycle.worker = rustQueue
    lifecycle.deviceSafe = { [weak self] in self?.protectedDataAvailable == true }
    lifecycle.facts = { [weak self] in self?.lifecycleFacts ?? 0 }
    lifecycle.effect = { [weak self] in self?.applyLifecycleEffect(SessionCall(), $0) }
    IOSWalletSecurityLog.shared.scheduleFlush()
    rustQueue.async { [weak self] in
      let storage = IOSWalletStorage.shared.ensureInstalled()
      let policy = IOSPolicySettings.shared.ensureInstalled()
      let policyAnswer: (UInt32, UInt32) = policy
        ? IOSPolicySettings.shared.call(VAULT_POLICY_SETTING_AUTO_LOCK, VAULT_POLICY_OP_BOOTSTRAP, 0,
                                        facts: 0)
        : (UInt32(VAULT_STATUS_UNAVAILABLE), 0)
      let answer = storage ? policyAnswer : (UInt32(VAULT_STATUS_UNAVAILABLE), 0)
      if storage {
        // Replace any unavailable inventory observed before the worker install.
        // Before privacyAttach binds a cover context, attach performs the first
        // observation itself; do not bind a window-less context here.
        DispatchQueue.main.async { [weak self] in
          guard let self, self.privacyCover.nativeContext != nil else { return }
          self.privacyCover.observeOperationSettlement()
        }
      }
      if answer.0 != VAULT_STATUS_OK { DispatchQueue.main.async { self?.lifecycle.lockImmediately() } }
    }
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
        self?.lifecycle.lockImmediately()
      }
    protectedDataAvailableObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.protectedDataDidBecomeAvailableNotification,
      object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        // Foreground can arrive before protected data. Report the now-safe OS
        // fact again so Rust can reopen admission without another scene cycle.
        if self.lifecycleGate.foregroundActive {
          self.lifecycle.send(VAULT_LIFECYCLE_ACTIVE)
          self.privateWorkEffects.applyRetirements()
        }
        self.resumeCustodyIfReady(SessionCall())
      }
  }

  #if DEBUG
  func testRegisterSigningRoundHiddenResult(_ value: [String: Any]) {
    registerSigningRoundHiddenResult(value)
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
  var testCameraAuthorizationStatus: AVAuthorizationStatus?
  var testRequestCameraAccess: ((@escaping (Bool) -> Void) -> Void)?
  private var testInventory: (() -> IOSVaultInventory)?
  private var testInventoryObservation: (() -> IOSVaultInventoryObservation)?
  private var testCapacityReached: (() throws -> Bool)?
  private var testSelectedWalletReady: (() -> Bool)?
  private var testCapabilities: (() -> [String: Any])?
  var testMultiWalletBackgroundLock: (() -> Void)? {
    get { lifecycle.testBeforeLock }
    set { lifecycle.testBeforeLock = newValue }
  }
  var testMultiWalletBackgroundLockDidFinish: (() -> Void)?
  func testRequestLifecycleLock() { lifecycle.lockImmediately() }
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
  private func testAutoLockPolicy(_ op: UInt32, _ value: UInt32) -> (UInt32, UInt32)? {
    let ready = DispatchSemaphore(value: 0)
    var answer: (UInt32, UInt32)?
    rustQueue.async {
      if IOSPolicySettings.shared.ensureInstalled() {
        answer = IOSPolicySettings.shared.call(
          VAULT_POLICY_SETTING_AUTO_LOCK, op, value,
          facts: op == VAULT_POLICY_OP_SET ? VAULT_FACT_FOREGROUND : 0)
      }
      ready.signal()
    }
    ready.wait()
    return answer
  }
  func testSetAutoLockDelay(_ seconds: Int) {
    guard let answer = testAutoLockPolicy(VAULT_POLICY_OP_SET, UInt32(seconds)) else {
      preconditionFailure("Test auto-lock delay must be stored")
    }
    precondition(answer.0 == VAULT_STATUS_OK, "Test auto-lock delay must be stored")
  }
  func testAutoLockDelay() -> Int {
    guard let answer = testAutoLockPolicy(VAULT_POLICY_OP_READ, 0) else {
      preconditionFailure("Test auto-lock delay must be readable")
    }
    precondition(answer.0 == VAULT_STATUS_OK, "Test auto-lock delay must be readable")
    return Int(answer.1)
  }
  init(testPrivateWorkEffects: IOSPrivateWorkEffects? = nil, testVault: IOSVaultCoordinator, admission: IOSRustAdmission,
       testPresentationSafe: (() -> Bool)? = nil, testCameraAuthorized: (() -> Bool)? = nil,
       testInventory: (() -> IOSVaultInventory)? = nil, testCapabilities: (() -> [String: Any])? = nil,
       testInventoryObservation: (() -> IOSVaultInventoryObservation)? = nil,
       testCapacityReached: (() throws -> Bool)? = nil,
       testSelectedWalletReady: (() -> Bool)? = nil,
       testSigningRounds: IOSSigningRoundCoordinator? = nil,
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
    if let testSigningRounds { signingRounds = testSigningRounds }
    if let testSessionSnapshot { sessionSnapshot = testSessionSnapshot }
    cameraAdapter.attachBridge(self)
    installAutoLockProtection()
    multiWallet.onClearedFailures = { [weak self] in
      DispatchQueue.main.async { self?.securityLogObserver.flushPending() }
    }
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
    if let testCameraAuthorizationStatus { return testCameraAuthorizationStatus }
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

  private func startRustReauthorization(
    _ request: IOSSelectedReauthorizationRequest,
    completion: @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) {
    let kind: UInt32
    let parent: UInt64
    let isPhrase: Bool
    switch request.purpose {
    case .ordinarySign, .sharedSpendFinish, .signingRoundFinish:
      kind = VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
      parent = signingRounds.operation?.storageOwner.privateWork?.ticket ?? 0
      isPhrase = false
    case .pqAccountQr:
      kind = VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL; parent = 0; isPhrase = false
    case .phrase:
      kind = VAULT_CREDENTIAL_KIND_PHRASE_VIEW; parent = 0; isPhrase = true
    }
    startRustSelectedCredential(
      kind: kind, parent: parent, material: request.intent,
      verificationOnly: false, isPhrase: isPhrase,
      isCurrent: { true }, completion: completion)
  }

  private func startRustVerification(
    _ request: IOSSelectedWalletVerificationRequest,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    let kind: UInt32 = request.purpose == .networkSwitch
      ? VAULT_CREDENTIAL_KIND_NETWORK_SWITCH : VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
    startRustSelectedCredential(
      kind: kind, parent: 0, material: request.lease,
      verificationOnly: true, isPhrase: false,
      isCurrent: request.isCurrent) { result in
      switch result {
      case .success(let value) where value.isEmpty: completion(.success(()))
      case .success: completion(.failure(.storage))
      case .failure(let failure): completion(.failure(failure))
      }
    }
  }

  private func startRustSelectedCredential(
    kind: UInt32,
    parent: UInt64,
    material: Data,
    verificationOnly: Bool,
    isPhrase: Bool,
    isCurrent: @escaping () -> Bool,
    completion: @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard isCurrent() else { completion(.failure(.cancelled)); return }
    let selectedSession: IOSWalletSelectionSession
    let identity: IOSWalletCredentialIdentity
    let policy: UInt32
    do {
      selectedSession = try multiWallet.selectionSession()
      identity = try multiWallet.selectedCredentialIdentity()
      if isPhrase {
        policy = VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
      } else {
        let p = try multiWallet.signingPolicy(for: identity, selectedSession: selectedSession)
        policy = p == .credentialThenBiometrics
          ? VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
          : VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
      }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    guard recoveryPresentationSource() != nil else {
      completion(.failure(.inactive)); return
    }
    // Account reveal, phrase view, and network switch pass VAULT_ADMIT_START
    // before reserving their own storage root. Do not report that own root
    // back to Rust's decide_start as a conflicting owner.
    let selfOwnedFacts = parent == 0 && !storageGate.removalPending
      ? (VAULT_FACT_ROOT | VAULT_FACT_OPERATION) : 0
    rustCredentialRelay.beginReauthorization(
      kind: kind, parent: parent, method: identity.method,
      intent: material, session: selectedSession.bytes,
      expectedSigningPolicy: policy,
      facts: nativeFacts(foreground: lifecycleGate.ticketIfActive() != nil) & ~selfOwnedFacts,
      verificationOnly: verificationOnly,
      completion: completion)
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
    lifecycle.send(VAULT_LIFECYCLE_DETACHED)
    wordDisplayEngine = nil
    phraseAuthorizationReady = nil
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
          if let operation = packet.string(fields["operation"], maximum: 64),
             self.rustCredentialRelay.owns(operation: operation) {
            self.rustCredentialRelay.handleChannel(method, fields: fields, packet: packet, reply: reply)
          } else {
            self.credentialOperations.handle(method, fields: fields, packet: packet, reply: reply)
          }
        }
      }, didDetach: { [weak self] in
        self?.extraWordInput?.close()
        self?.interruptWordDisplay("interrupted")
        self?.privacyCover.detach()
        self?.rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_DETACHED)
        self?.credentialOperations.revoke(reason: "detached")
      })
    vault.installSelectedReauthorization { [weak self] request, completion in
      guard let self else { completion(.failure(.cancelled)); return }
      self.startRustReauthorization(request, completion: completion)
    }
    vault.installSelectedVerification { [weak self] request, completion in
      guard let self else { completion(.failure(.cancelled)); return }
      self.startRustVerification(request, completion: completion)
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

  // Only the bridge admits channel calls. Only the routing extension can
  // obtain this live view of the bridge, including inside delayed callbacks.
  struct PurposeCall { fileprivate init() {} }

  struct PurposeContext {
    fileprivate let owner: NativeBridge
    var sessionCall: SessionCall { SessionCall() }
    var setupCall: SetupCall { SetupCall() }
    func policySetting(_ s: UInt32, _ op: UInt32, _ v: UInt32, facts: UInt32,
                       completion: @escaping (UInt32, UInt32) -> Void) {
      owner.policySetting(s, op, v, facts: facts, completion: completion)
    }
    func policyFacts() -> UInt32 { owner.policyFacts() }
    func admissionFacts(foreground: Bool) -> UInt32 { owner.nativeFacts(foreground: foreground) }
    var lifecycle: IOSLifecycleDriver { owner.lifecycle }
    var multiWallet: IOSMultiWalletStore { owner.multiWallet }
    var biometricSettings: IOSBiometricSettingsOperation? {
      get { owner.biometricSettings }
      nonmutating set { owner.biometricSettings = newValue }
    }
    var biometricSettingsProvider: IOSBiometricSettingsProvider { owner.biometricSettingsProvider }
    var walletAttempt: IOSWalletPINAttemptFlow? { owner.walletAttempt }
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
    var rustCredentialRelay: IOSRustCredentialRelay { owner.rustCredentialRelay }
    var privacyCover: IOSAppPrivacyCover { owner.privacyCover }
    var multiWalletMutationLock: NSLock { owner.multiWalletMutationLock }
    var multiWalletMutationEpoch: UInt64 { owner.multiWalletMutationEpoch }
    var sessionSnapshot: IOSSessionSnapshot { owner.sessionSnapshot }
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
    func sessionDeliveryDidFail() { owner.sessionDeliveryDidFail() }
    func contextError(_ failure: IOSSessionSnapshot.Failure, completion: Bool) -> FlutterError {
      owner.contextError(failure, completion: completion)
    }
    func inspectVaultObservation() -> IOSVaultInventoryObservation { owner.inspectVaultObservation() }
    func selectedWalletReadiness() -> SelectedWalletReadiness { owner.selectedWalletReadiness() }
    func lockMultiWalletForRecoveryEntry() throws { try owner.lockMultiWalletForRecoveryEntry() }
    func avatarContext() -> IOSAvatarContext? { owner.avatarContext() }
    func updateSelectedWalletPresentation(
      name: String?, avatar: UInt8?, expectedSession: IOSWalletSelectionSession,
      completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
    ) {
      owner.updateSelectedWalletPresentation(
        name: name, avatar: avatar, expectedSession: expectedSession, completion: completion)
    }
  }

  func purposeContext(_: PurposeAccess) -> PurposeContext { PurposeContext(owner: self) }

  private func avatarContext() -> IOSAvatarContext? {
    guard admissionFailure(VAULT_ADMIT_READ) == nil, let foreground = lifecycleGate.ticketIfActive() else { return nil }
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

  static func jsonData(_ object: [String: Any]) -> Data? {
    guard JSONSerialization.isValidJSONObject(object) else { return nil }
    return try? JSONSerialization.data(withJSONObject: object)
  }
}

extension NativeBridge: IOSWalletSecurityLogHost {
  func securityLogFacts() -> UInt32 {
    (lifecycleGate.ticketIfActive() != nil ? VAULT_FACT_FOREGROUND : 0)
      | (vault.hasCleanupFault ? VAULT_FACT_CLEANUP_FAULT : 0)
  }
  func securityLogCanDeliver() -> Bool {
    lifecycleGate.ticketIfActive() != nil && !vault.hasCleanupFault
  }
  func postSecurityLogDelivery(_ delivery: @escaping () -> Void) {
    DispatchQueue.main.async(execute: delivery)
  }
}

// MARK: - Process camera adapter lifecycle relay

extension NativeBridge {
  func cameraSendEvent(_ event: UInt32, camera: UInt64, facts: UInt32? = nil) -> VaultLifecycleResult {
    lifecycle.send(event, camera, facts: facts)
  }

  func cameraApplyResult(_ result: VaultLifecycleResult) {
    lifecycle.apply(result)
  }

  func cameraAdmissionFacts() -> UInt32 {
    nativeFacts(foreground: lifecycleGate.foregroundActive)
  }

  func cameraEventFacts(cleanupFault: Bool) -> UInt32 {
    (cleanupFault ? VAULT_FACT_CLEANUP_FAULT : 0)
      | (lifecycleGate.foregroundActive ? VAULT_FACT_FOREGROUND : 0)
  }

  var cameraForegroundActive: Bool { lifecycleGate.foregroundActive }

  func cameraSelectedHandle(forOwnerTicket ticket: UInt64) -> String? {
    unifiedScans.selectedCameraHandle(forOwnerTicket: ticket)
  }

  func closeCameraAfterTerminalFrame(ownerTicket: UInt64, completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    guard cameraAdapter.lease(ownerTicket: ownerTicket) != nil else {
      completion(false); return
    }
    cameraAdapter.closeAfterTerminalFrame { ok in
      if Thread.isMainThread { completion(ok) }
      else { DispatchQueue.main.async { completion(ok) } }
    }
  }
}
