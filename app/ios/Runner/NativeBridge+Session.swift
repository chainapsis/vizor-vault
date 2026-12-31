import AVFoundation
import Flutter
import Foundation
import UIKit

extension NativeBridge {
  struct SessionAccess { fileprivate init() {} }
  private var session: SessionContext { sessionContext(SessionAccess()) }

  func installCredentialCover(_: SessionCall) {
    precondition(Thread.isMainThread)
    session.privacyCover.require(republish: true)
  }

  func publishMultiWalletRetirement(_: SessionCall, publicFramePainted: Bool = false) {
    precondition(Thread.isMainThread)
    session.multiWalletMutationLock.lock()
    session.multiWalletMutationEpoch &+= 1
    session.multiWalletMutationLock.unlock()
    if !publicFramePainted || !lifecycleGate.foregroundActive || session.privacyCover.requiresCover {
      session.privacyCover.require(selectionChanged: true)
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    }
    _ = session.publishSessionState()
  }

  /// Runs one effect of a lifecycle result. Rust chose it and its order.
  /// Explicit cases only: an unknown or retired bit never falls through to a
  /// privacy cover, and camera bits always route to the process adapter.
  func applyDirtyOwner(_ owner: UInt32) {
    switch owner {
    case VAULT_DIRTY_CREDENTIAL: session.rustCredentialRelay.sync()
    case VAULT_DIRTY_PROTECTED, VAULT_DIRTY_SWITCH, VAULT_DIRTY_REVEAL: session.rustProtectedRelay.sync(owner)
    case VAULT_DIRTY_SETTINGS: session.rustSettingsRelay.sync()
    case VAULT_DIRTY_PRESENTATION: session.rustPresentationRelay.sync()
    case VAULT_DIRTY_SETUP, VAULT_DIRTY_PASSPHRASE_ACCOUNT, VAULT_DIRTY_ADDITION: handleSetupChanged(owner)
    case VAULT_DIRTY_CAMERA: cameraAdapter.sync()
    case VAULT_DIRTY_PERMISSION: cameraPermission.effect()
    case VAULT_DIRTY_ADDRESS_FLOW: addressScans.effect(VAULT_SCAN_SIGNAL_FLOW_CHANGED)
    case VAULT_DIRTY_UNIFIED_FLOW: unifiedScans.effect(VAULT_SCAN_SIGNAL_UNIFIED_CHANGED)
    default: break
    }
  }

  func applyLifecycleEffect(_: SessionCall, _ effect: UInt32) {
    precondition(Thread.isMainThread)
    switch effect {
    case VAULT_LIFECYCLE_EFFECT_COVER:
      session.privacyCover.require(republish: true)
    case VAULT_LIFECYCLE_EFFECT_RETIRE:
      revokeQrKeepAwake()
      let qrRevoked = session.qrPresentation?.revokeAll() == true
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      if qrRevoked { IOSAppE2E.recordPresentationSnapshot(action: lifecycleGate.foregroundActive ? "inactive" : "background") }
      #else
      _ = qrRevoked
      #endif
      session.privateWorkEffects.applyRetirements()
    case VAULT_LIFECYCLE_EFFECT_END_OWNERS:
      signingRounds.interrupt(endingOwner: true)
      addressScans.interrupt()
      unifiedScans.interrupt()
      revokeAccountDisplay(cancelPending: true)
      session.accountRevealObservation = nil
      if let id = session.accountDisplayId { session.closeAccountDisplay(id) }
      session.rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_DETACHED)
      session.rustSettingsRelay.cancel(reason: VAULT_SETTINGS_REASON_DETACHED)
      session.rustPresentationRelay.cancel(reason: VAULT_PRESENTATION_WRITE_REASON_DETACHED)
      retireWalletCredentialWork(session.call)
      if session.setupFlow?.isTerminal == false { session.setupFlow?.interrupt(.recoveryInterrupted) }
      session.wordDisplayBorrow?.end("interrupted")
    case VAULT_LIFECYCLE_EFFECT_STOP:
      session.multiWalletMutationLock.lock()
      session.credentialBackgroundEpoch &+= 1
      session.multiWalletMutationLock.unlock()
      vault.stop()
      // A foreground that stays owes its owners a resume after the Lock.
      session.multiWalletForegroundResumePending = lifecycleGate.foregroundActive
    case VAULT_LIFECYCLE_EFFECT_IDLE_RESET:
      vault.resetIdleSession()
    case VAULT_LIFECYCLE_EFFECT_PUBLISH:
      publishMultiWalletRetirement(session.call)
    case VAULT_LIFECYCLE_EFFECT_HOLD:
      beginBackgroundHold()
    case VAULT_LIFECYCLE_EFFECT_RELEASE:
      endBackgroundHold()
    case VAULT_LIFECYCLE_EFFECT_RESUME:
      resumeCustodyIfReady(session.call)
    case VAULT_LIFECYCLE_EFFECT_REFRESH_COVER:
      session.privacyCover.require(republish: true)
      session.schedulePrivacyInventoryObservation()
      notifyPrivacyCoverMayBeRemovedIfSafe()
    case VAULT_LIFECYCLE_EFFECT_KEEP_FRAME:
      session.privacyCover.observeOperationSettlement()
    case VAULT_LIFECYCLE_EFFECT_LOCK_FAILED:
      session.privacyCover.require(republish: true)
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    case VAULT_LIFECYCLE_EFFECT_EXPIRE_APPROVAL:
      endSigningApproval(expired: true)
    case VAULT_LIFECYCLE_EFFECT_CANCEL_APPROVAL:
      endSigningApproval(expired: false)
    case VAULT_LIFECYCLE_EFFECT_CLEANUP_DELAYED:
      signingRounds.reportDelayedCleanup()
    case VAULT_LIFECYCLE_EFFECT_CAMERA_CLOSE:
      cameraAdapter.effect(effect)
    case VAULT_LIFECYCLE_EFFECT_ADDRESS_VERIFY,
         VAULT_LIFECYCLE_EFFECT_FLOW_COVER,
         VAULT_LIFECYCLE_EFFECT_FLOW_RETIRE:
      addressScans.effect(effect)
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_COVER, VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE:
      unifiedScans.effect(effect)
    default:
      // Unknown or retired bits never execute an unrelated flow effect.
      break
    }
    #if DEBUG
    if effect >= VAULT_LIFECYCLE_EFFECT_REFRESH_COVER
        && effect <= VAULT_LIFECYCLE_EFFECT_CLEANUP_DELAYED {
      testMultiWalletBackgroundLockDidFinish?()
    }
    #endif
  }

  func retireWalletCredentialWork(_: SessionCall) {
    session.rustSettingsRelay.cancel(reason: VAULT_SETTINGS_REASON_LOCK)
    session.rustPresentationRelay.cancel(reason: VAULT_PRESENTATION_WRITE_REASON_LOCK)
  }

  func bindWalletWork(_: SessionCall, _ root: IOSVaultStorageGate.Owner) -> Bool {
    session.privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
      protect: { [weak self] in self?.session.recoveryAdmission.latchFault(); self?.session.privacyCover.require() },
      retire: { [weak self, weak root] _ in
        guard let self, let root, root.belongs(to: self.storageGate), !self.storageGate.hasForeignOwner(root) else { return }
        self.retireWalletCredentialWork(self.session.call)
      }) != nil
  }

  func lockVaultWallet(_: SessionCall, publicFramePainted: Bool = false, result: @escaping FlutterResult) {
    let lock = session.lifecycle.send(VAULT_LIFECYCLE_USER_LOCK, publicFramePainted ? 1 : 0)
    session.lifecycle.answer(lock) { reply in
      switch reply {
      case VAULT_LIFECYCLE_REPLY_LOCKED: result(["version": 1, "status": "locked"])
      case VAULT_LIFECYCLE_REPLY_BUSY:
        result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now."))
      case VAULT_LIFECYCLE_REPLY_INTERRUPTED:
        result(Self.flutterError(code: "vault_inactive", message: "Wallet lock was interrupted."))
      default: result(Self.flutterError(code: "vault_storage", message: "Wallet lock did not complete."))
      }
    }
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
    signingRounds.reportBackgroundDisplay()
    installCredentialCover(session.call)
    leaveForeground()
    session.lifecycle.didEnterBackground()
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    recordE2EBackground()
    #endif
  }

  private func beginBackgroundHold() {
    precondition(Thread.isMainThread)
    guard session.backgroundRetirementTask == .invalid else { return }
    let expire: () -> Void = { [weak self] in
      if Thread.isMainThread {
        self?.endBackgroundHold()
      } else {
        DispatchQueue.main.async { [weak self] in self?.endBackgroundHold() }
      }
    }
    #if DEBUG
    let task = testBeginBackgroundTask?(expire) ?? UIApplication.shared.beginBackgroundTask(
      withName: "VaultBackgroundRetirement", expirationHandler: expire)
    #else
    let task = UIApplication.shared.beginBackgroundTask(
      withName: "VaultBackgroundRetirement", expirationHandler: expire)
    #endif
    session.backgroundRetirementTask = task
  }

  /// Rust releases the hold; iOS may expire it first.
  private func endBackgroundHold() {
    precondition(Thread.isMainThread)
    let task = session.backgroundRetirementTask
    guard task != .invalid else { return }
    session.backgroundRetirementTask = .invalid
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

  /// Locks and stops everything when this process can no longer show private work.
  func resetSensitiveState() {
    installCredentialCover(self.session.call)
    leaveForeground()
    session.lifecycle.lockImmediately(screenLost: true)
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
  }

  /// Records the OS fact. Queued native work of the old foreground is refused.
  private func leaveForeground() {
    session.connectionPath.didBecomeInactive()
    lifecycleGate.didBecomeInactive()
    vault.suspend()
    session.multiWalletForegroundResumePending = false
  }

  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  private func recordE2EBackground() {
    IOSAppE2E.recordPresentationBackgroundIfPending()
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
    } else if IOSAppE2E.observesSigningBackground {
      // Rust's background drain can finish asynchronously. Observe it without
      // cancelling the operation or synthesizing a successful retirement.
      let deadline = ProcessInfo.processInfo.systemUptime + 10
      func observe() {
        if self.signingRounds.hasOwner && !self.signingRounds.hasCleanupFault &&
            ProcessInfo.processInfo.systemUptime < deadline {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { observe() }
          return
        }
        recordSigningRoundBackgroundDrain()
        IOSAppE2E.postSigningRoundBackgroundDrainComplete()
      }
      observe()
    }
  }
  #endif

  func willResignActive() {
    let priorCoverReason = session.wordCoverReason
    if session.wordCoverReason == nil { session.wordCoverReason = "suspended" }
    defer { session.wordCoverReason = priorCoverReason }
    session.interruptWordDisplay(session.wordCoverReason!)
    session.recoveryPresenter?.suspendRestoreWakeHold()
    session.privacyCover.require(republish: lifecycleGate.foregroundActive)
    session.lifecycle.send(VAULT_LIFECYCLE_INACTIVE)
    leaveForeground()
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
  }

  @discardableResult func didBecomeActive() -> Bool {
    let protectedOnBind = bindPrivacyWindow(self.session.call)
    lifecycleGate.didBecomeActive()
    session.lifecycle.send(VAULT_LIFECYCLE_ACTIVE)
    session.schedulePrivacyInventoryObservation()
    session.securityLogObserver.flushPending()
    session.connectionPath.didBecomeActive()
    resumeCredentialPromptsIfSafe()
    session.recoveryPresenter?.resume()
    session.multiWalletForegroundResumePending = true
    resumeCustodyIfReady(self.session.call, protectedOnBind: protectedOnBind)
    return !session.multiWalletForegroundResumePending
  }

  // Capture, protected data and the background lock can settle in any order.
  // Each relay rechecks its own safety gate and consumes only deferred work.
  func resumeCredentialPromptsIfSafe() {
    precondition(Thread.isMainThread)
    guard session.protectedDataAvailable, !session.sessionLockPending else { return }
    session.rustCredentialRelay.resume()
    session.rustSettingsRelay.resume()
  }

  func resumeCustodyIfReady(_: SessionCall, protectedOnBind: Bool = false) {
    precondition(Thread.isMainThread)
    // Foreground can precede protected-data readiness or the Rust Lock drain.
    // Retain this foreground's wake-up until both are ready. Inactivity clears
    // it, so a late OS notification cannot reopen a retired foreground.
    guard session.multiWalletForegroundResumePending,
          !session.sessionLockPending, session.protectedDataAvailable,
          lifecycleGate.ticketIfActive() != nil else { return }
    session.multiWalletForegroundResumePending = false
    resumeCustodyAfterBackgroundLock(protectedOnBind: protectedOnBind)
  }

  private func resumeCustodyAfterBackgroundLock(protectedOnBind: Bool) {
    precondition(Thread.isMainThread)
    vault.didBecomeActive()
    if !protectedOnBind { session.privacyCover.require(republish: true) }
    session.schedulePrivacyInventoryObservation()
    resolveAccountActivation()
    resumeCredentialPromptsIfSafe()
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
    let revokedId = session.accountDisplayId ?? (cancelPending ? session.accountRevealId : nil)
    if let revokedId {
      session.accountRevealObservation = nil
      _ = session.qrPresentation?.end(id: revokedId)
    }
    if cancelPending, let id = session.accountRevealId { beginAccountCleanup(self.session.call, id) }
    if let revokedId {
      session.channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "account", "id": revokedId])
    }
  }

  enum PrivacyRevocationCause { case capture, screenshot }

  /// Screenshot termination names its own cause so Flutter never describes a
  /// screenshot as recording or mirroring.
  func revokePrivatePresentation(cause: PrivacyRevocationCause = .capture) {
    // Delivered words take the scene's exposure path first; an undelivered
    // word owner retired here was not recorded or mirrored.
    session.wordCoverReason = cause == .screenshot ? "interrupted" : "capture"
    defer { session.wordCoverReason = nil }
    session.privacyCover.require(republish: true)
    signingRounds.notifyPrivacyRevocation(cause: cause == .capture ? .capture : .other)
    session.passphraseAccountInput?.cancel()
    session.rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_CAPTURE)
    session.rustSettingsRelay.cancel(reason: VAULT_SETTINGS_REASON_CAPTURE)
    session.rustPresentationRelay.cancel(reason: VAULT_PRESENTATION_WRITE_REASON_CAPTURE)
    if session.setupFlow?.isSettled == false {
      session.setupFlow?.interrupt(cause == .screenshot ? .screenshotTaken : .screenCaptureActive)
    }
    revokeDisplays()
  }

  func captureProtectionChanged() {
    session.wordCoverReason = "capture"
    defer { session.wordCoverReason = nil }
    let unsafe = !accountDisplayIsSafe
    if unsafe { session.privacyCover.require(republish: true) }
    signingRounds.notifyPrivacyRevocation(cause: .capture)
    if unsafe {
      if let setup = session.setupFlow, !setup.isSettled { setup.interrupt(.screenCaptureActive) }
      session.passphraseAccountInput?.cancel()
      session.rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_CAPTURE)
      session.rustSettingsRelay.cancel(reason: VAULT_SETTINGS_REASON_CAPTURE)
      session.rustPresentationRelay.cancel(reason: VAULT_PRESENTATION_WRITE_REASON_CAPTURE)
    }
    revokeDisplays()
    if !accountDisplayIsSafe { session.wordDisplayBorrow?.end("capture") }
  }

  func resumeCredentialVisualProtectionIfSafe() {
    precondition(Thread.isMainThread)
    guard accountDisplayIsSafe, lifecycleGate.ticketIfActive() != nil else { return }
    session.privacyCover.require(republish: true)
  }

  private func revokeDisplays() {
    revokeQrKeepAwake()
    precondition(Thread.isMainThread)
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let unifiedRequest = unifiedScans.ownsSelected(.request)
    let unifiedAddress = unifiedScans.ownsSelected(.address)
    revokeUnifiedScan()
    if !unifiedRequest { signingRounds.interrupt() }
    if !unifiedAddress { addressScans.interrupt() }
    revokeAccountDisplay(cancelPending: true)
    session.passphraseAccountInput?.cancel()
  }

  func revokeQrKeepAwake() {
    _ = requestKeepAwake.revokeAll()
    idlePreferences.revokePresentations()
  }

  func beginAccountCleanup(_: SessionCall, _ id: String) {
    let root = session.accountStorageOwner
    session.accountRevealId = nil
    session.accountCleanup.reserve(id)
    vault.cancel { cleanup in
      if case .failure = cleanup { root?.block(); self.session.recoveryAdmission.latchFault() }
      self.resolveAccountActivation(cancel: true)
      self.session.accountCleanup.finish(id, cleanup)
      self.notifyPrivacyCoverMayBeRemovedIfSafe()
    }
  }

  var accountDisplayIsSafe: Bool {
    #if DEBUG
    if let testPresentationSafe = session.testPresentationSafe { return testPresentationSafe() }
    #endif
    guard let view = session.recoveryPresentationSource()?.viewIfLoaded,
          let scene = view.window?.windowScene, scene.activationState == .foregroundActive else { return false }
    if #available(iOS 17.0, *) { return view.traitCollection.sceneCaptureState == .inactive }
    return !scene.screen.isCaptured
  }

  @discardableResult func bindPrivacyWindow(_: SessionCall) -> Bool {
    let next = session.recoveryPresentationSource()?.viewIfLoaded?.window
    guard session.privacyWindow !== next else { return false }
    session.lifecycle.send(VAULT_LIFECYCLE_DETACHED)
    session.privacyWindow = next
    session.privacyCover.require(republish: true)
    if next != nil {
      session.schedulePrivacyInventoryObservation()
    }
    return true
  }
}
