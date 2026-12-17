import AVFoundation
import Flutter
import Foundation
import UIKit

extension NativeBridge {
  struct SessionAccess { fileprivate init() {} }
  private var session: SessionContext { sessionContext(SessionAccess()) }

  private enum EntrySelectionFence: Equatable {
    case selected(IOSWalletSelectionSession)
    case absent
    case unavailable
  }

  func beginWalletAttempt(
    _: SessionCall,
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
    guard session.walletAttempt == nil, !session.credentialOperations.hasPrivateWork,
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
    session.credentialOperations.didAdmitSecurityOwner()
    let store = session.multiWallet
    guard bindWalletWork(self.session.call, owner) else {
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
    session.walletAttempt = flow
    session.walletAttemptKind = kind
    session.walletAttemptRequestId = requestId
    let clearFlowState: () -> Bool = { [weak self, weak flow] in
      guard let self else { use.block(); return false }
      if self.session.walletAttempt === flow {
        self.session.walletAttempt = nil
        self.session.walletAttemptKind = nil
        self.session.walletAttemptRequestId = nil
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
      return .selected(try session.multiWallet.selectionSession())
    } catch IOSVaultFailure.cancelled { return .absent }
    catch { return .unavailable }
  }

  func installCredentialCover(_: SessionCall) {
    precondition(Thread.isMainThread)
    session.privacyCover.require(republish: true)
  }

  private func credentialPresentationFailed() {
    session.multiWalletCleanupFault = true
    session.privacyCover.require(selectionChanged: true)
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
  }

  func selectedAuthorizationRequestCredential(_ prompt: IOSCredentialPrompt,
    from presenter: UIViewController, current: @escaping () -> Bool) throws {
    try requestCredential(prompt, from: presenter, current: current)
  }

  func requestCredential(_ prompt: IOSCredentialPrompt, from presenter: UIViewController,
                         current: @escaping () -> Bool) throws {
    precondition(Thread.isMainThread)
    guard session.credentialPrompt == nil, let root = session.recoveryPresentationSource(),
          let window = root.viewIfLoaded?.window, current(),
          lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe else { throw IOSVaultFailure.inactive }
    let sameRoot = { [weak self, weak root, weak window] in
      guard let self, let root, let window else { return false }
      return self.session.recoveryPresentationSource() === root && root.viewIfLoaded?.window === window
    }
    let parent: IOSCredentialNativeSurface?
    if presenter !== root {
      let local = try IOSCredentialNativeSurface(root: root, parent: presenter, rootIsCurrent: sameRoot)
      try local.suspend(); parent = local
    } else { parent = nil }
    session.credentialPrompt = prompt
    do {
      try session.credentialOperations.bind(prompt, current: { sameRoot() && current() }) { [weak self, weak prompt] in
        if self?.session.credentialPrompt === prompt { self?.session.credentialPrompt = nil }
        parent?.completeRelease()
      }
    } catch {
      session.credentialPrompt = nil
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
      guard let prompt = session.credentialPrompt else { throw IOSVaultFailure.cancelled }
      try prompt.beginBiometrics(presentation)
    }
    guard current() else { throw IOSVaultFailure.cancelled }
  }

  func beginWalletPasscodeChange(
    _: SessionCall,
    requestId: String,
    from presenter: UIViewController,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    if let flow = session.walletPasscodeChange {
      guard session.walletPasscodeChangeRequestId == requestId, flow.awaitsSetAdvance else {
        completion(.failure(.busy)); return
      }
      guard lifecycleGate.ticketIfActive() != nil, presenter.viewIfLoaded?.window != nil,
            presenter.presentedViewController == nil else { completion(.failure(.inactive)); return }
      session.walletPasscodeChangeReply = completion
      session.credentialOperations.didAdmitSecurityOwner()
      do { try flow.resumeSetAdvance() }
      catch { flow.failSetAdvance((error as? IOSVaultFailure) ?? .storage) }
      return
    }
    if let completed = session.completedPasscodeChangeParents.first(where: { $0.id == requestId }) {
      completion(.failure(completed.expired ? .expired : .cancelled)); return
    }
    guard session.walletAttempt == nil, session.walletPasscodeChange == nil,
          !session.credentialOperations.hasPrivateWork,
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
    session.credentialOperations.didAdmitSecurityOwner()
    let oldMethod: IOSWalletCredentialMethod
    guard bindWalletWork(self.session.call, owner) else { use.close(); owner.close(); completion(.failure(.busy)); return }
    do { oldMethod = try session.multiWallet.selectedCredentialIdentity().method }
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
      store: session.multiWallet, oldMethod: oldMethod, worker: rustQueue,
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
      guard let self, let flow, self.session.walletPasscodeChange === flow else { return }
      // Flutter learns of the expiry from the same revocation event as other
      // native interruptions; the cancel hook below expires the flow.
      if self.session.credentialOperations.operationID != nil {
        self.session.credentialOperations.revoke(reason: "expired")
      }
      flow.expireAtDeadline()
    }
    session.walletPasscodeChange = flow
    session.walletPasscodeChangeRequestId = requestId
    session.walletPasscodeChangeReply = completion
    flow.start { [weak self, weak flow] outcome in
      guard let self else { use.block(); use.close(); owner.close(); return }
      if self.session.walletPasscodeChange === flow {
        self.session.walletPasscodeChange = nil
        self.session.walletPasscodeChangeRequestId = nil
      }
      let reply = self.session.walletPasscodeChangeReply
      self.session.walletPasscodeChangeReply = nil
      var expired = false
      if case .failure(.expired) = outcome { expired = true }
      self.session.completedPasscodeChangeParents.append((requestId, expired))
      if self.session.completedPasscodeChangeParents.count > 8 { self.session.completedPasscodeChangeParents.removeFirst() }
      use.close(); owner.close(); reply?(outcome)
    }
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

  func lockMultiWalletAfterBackground(_: SessionCall) {
    precondition(Thread.isMainThread)
    guard !session.sessionLifecycleFenceQueued else { return }
    #if DEBUG
    testBeforeLifecycleLockFence?()
    let didFence = testLifecycleLockDidFence
    #endif
    session.sessionLifecycleFenceQueued = true
    let requestGeneration = session.sessionLockRequestGeneration
    let transitions = session.sessionTransitions
    rustQueue.async {
      // Every Lock step uses this same serial worker. Its completion cannot
      // split the pending observation from installing the lifecycle fence.
      let wasPending = transitions.state().flags & IOSSessionTransitions.Flag.lockPending != 0
      let fenced = transitions.call(.fence)
      #if DEBUG
      didFence?()
      #endif
      DispatchQueue.main.async {
        self.session.sessionLifecycleFenceQueued = false
        if !wasPending, self.session.sessionLockRequestGeneration == requestGeneration {
          self.session.sessionLockNeedsExplicitRetry = false
        }
        guard fenced.status == 0 else {
          self.session.privacyCover.require(republish: true)
          return
        }
        self.session.privateWorkEffects.applyRetirements()
        if !wasPending { self.publishMultiWalletRetirement(self.session.call) }
        self.startMultiWalletBackgroundLockAttemptIfIdle()
      }
    }
  }

  func retireWalletCredentialWork(_: SessionCall) {
    session.walletAttempt?.cancel()
    session.walletPasscodeChange?.cancel()
    session.biometricSettings?.revoke()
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
    // Lock is terminal cleanup, not protected-work admission. A prior Lock may
    // still block admission precisely until this fresh exact receipt settles.
    guard lifecycleGate.foregroundActive else {
      result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
    }
    let root = storageGate.currentOwner
    let registeredRoot = root.map(session.privateWorkEffects.ownsRoot) ?? false
    // The existing Rust Lock fence is joinable/retryable; unrelated native
    // resources still need their own registered root before Lock can join them.
    let needsRoot = vault.isBusy || scanPreviewPresentation.hasWork ||
      session.recoveryAdmission.isBusy || session.phraseAdmission.isBusy || session.passphraseAdmission.isBusy ||
      hasAccountReveal || signingRounds.hasOwner || addressScans.hasOwner || unifiedScans.hasOwner ||
      session.walletAttempt != nil || session.walletPasscodeChange != nil || session.responseDisplayId != nil
    guard !storageGate.removalPending, !storageGate.hasObservations, !cameraPermission.isPending,
          root == nil || registeredRoot, !cameraAdmissions.hasOwner || registeredRoot,
          !needsRoot || registeredRoot,
          !session.credentialOperations.hasPrivateWork || session.privateWorkEffects.hasWork else {
      let fault = session.sessionNativeCleanupFault
      if fault { session.privacyCover.require(republish: true) }
      result(Self.flutterError(code: fault ? "vault_storage" : "vault_busy",
        message: fault ? "Wallet lock did not complete." : "Wallet lock is unavailable now.")); return
    }
    let skipPlate = publicFramePainted && lifecycleGate.foregroundActive && !session.privacyCover.requiresCover &&
      !session.privateWorkEffects.hasWork
    let lease: UInt64
    do {
      // A completed Rust receipt can outlive its native cleanup. Newly admitted
      // work needs a new Rust fence rather than joining that earlier receipt.
      let existing = session.privateWorkEffects.hasLiveWork ? nil : session.sessionLockTask
      guard let claimed = try (existing ?? session.sessionTransitions.claim()) else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
      }
      lease = claimed
    } catch {
      session.privateWorkEffects.applyRetirements()
      session.privacyCover.require(republish: true)
      result(Self.flutterError(code: "vault_storage", message: "Wallet lock did not complete.")); return
    }
    // Only an admitted explicit request owns retry policy. A refusal must not
    // supersede the generation captured by a queued lifecycle continuation.
    session.sessionLockRequestGeneration &+= 1
    session.sessionLockNeedsExplicitRetry = true
    session.sessionLockForegroundRetryPending = false
    session.sessionLockTask = lease
    if !skipPlate { session.privacyCover.require(republish: true) }
    revokeQrKeepAwake()
    var reply: FlutterResult? = result
    var cleanup: Bool?
    var receipt: VaultSessionTransitionResult?
    var deadline: DispatchWorkItem?
    var expireJoin: (() -> Void)?
    func finish() {
      guard let closed = receipt, reply != nil, closed.status != 0 || cleanup != nil else { return }
      if closed.status == VaultStatusCode.expired, cleanup == nil {
        // Either deadline must settle the same exact native cleanup facts.
        // Expiry retains and faults outstanding debts; it is no drain receipt.
        let expire = expireJoin; expireJoin = nil
        expire?()
        guard reply != nil else { return } // Cleanup may synchronously finish.
      }
      let callback = reply; reply = nil
      deadline?.cancel(); deadline = nil; expireJoin = nil
      let replaced = self.session.sessionLockTask != nil && self.session.sessionLockTask != lease
      if self.session.sessionLockTask == lease { self.session.sessionLockTask = nil }
      guard !replaced,
            closed.status != VaultStatusCode.viewingStale,
            closed.status != 0 || self.session.sessionTransitions.isCurrent(lease) else {
        callback?(Self.flutterError(code: "vault_inactive", message: "Wallet lock was interrupted.")); return
      }
      if closed.status == 0, cleanup == true, !self.session.sessionNativeCleanupFault {
        self.session.autoLock.didLock()
        if skipPlate && self.lifecycleGate.foregroundActive && !self.session.privacyCover.requiresCover {
          self.session.privacyCover.observeOperationSettlement()
        } else { self.session.privacyCover.require(republish: true) }
        self.resumeCustodyIfReady(self.session.call)
        callback?(["version": 1, "status": "locked"])
      } else {
        self.session.privacyCover.require(republish: true)
        let expiredCleanly = closed.status == VaultStatusCode.expired && cleanup == true && !self.session.sessionNativeCleanupFault
        callback?(Self.flutterError(code: expiredCleanly ? "vault_busy" : "vault_storage",
          message: "Wallet lock did not complete."))
      }
    }
    expireJoin = session.privateWorkEffects.applyRetirementsAndJoin { clean in cleanup = clean; finish() }
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, reply != nil else { return }
      let expire = expireJoin; expireJoin = nil
      expire?()
      guard let callback = reply else { return }
      reply = nil; deadline = nil
      if self.session.sessionLockTask == lease { self.session.sessionLockTask = nil }
      _ = self.session.sessionTransitions.call(.failed, ticket: lease)
      self.session.privacyCover.require(republish: true)
      callback(Self.flutterError(code: cleanup == true && !self.session.sessionNativeCleanupFault ? "vault_busy" : "vault_storage",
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
    if let (ticket, reply) = session.sessionLockReply, ticket == lease { completion(reply); return }
    if session.sessionLockWaiters[lease] != nil { session.sessionLockWaiters[lease]?.append(completion); return }
    session.sessionLockWaiters[lease] = [completion]
    let transitions = session.sessionTransitions
    rustQueue.async {
      let closed: VaultSessionTransitionResult
      do {
        try beforeStep?()
        var next = transitions.call(.step, ticket: lease)
        while next.status == VaultStatusCode.pending {
          Thread.sleep(forTimeInterval: 0.01)
          next = transitions.call(.step, ticket: lease)
        }
        if !VaultNativeStatusTable.lockTerminalStatuses.contains(next.status) {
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
        self.session.sessionLockReply = (lease, closed)
        let callbacks = self.session.sessionLockWaiters.removeValue(forKey: lease) ?? []
        callbacks.forEach { $0(closed) }
      }
    }
  }

  /// Rust retains the admission fence after a failed or expired attempt.
  /// Foreground readiness may schedule a fresh exact executor to retry it.
  private func startMultiWalletBackgroundLockAttemptIfIdle() {
    precondition(Thread.isMainThread)
    guard !session.sessionLifecycleFenceQueued, session.sessionLockPending, !session.userLockRetryIsRequired() else { return }
    let lease: UInt64
    do {
      guard let claimed = try session.sessionTransitions.claim() else { return }
      lease = claimed
      #if DEBUG
      testSessionLockDidClaim?(lease)
      #endif
    } catch {
      session.privacyCover.require(republish: true)
      return
    }
    session.sessionLockTask = lease
    session.sessionLockForegroundRetryPending = false
    #if DEBUG
    let beforeStep = testMultiWalletBackgroundLock
    #else
    let beforeStep: (() throws -> Void)? = nil
    #endif
    driveSessionLock(lease, beforeStep: beforeStep) { closed in
      guard self.session.sessionLockTask == lease else { return }
      self.session.sessionLockTask = nil
      let current = closed.status != 0 || self.session.sessionTransitions.isCurrent(lease)
      if closed.status == 0, current {
        self.session.autoLock.didLock()
        self.session.privacyCover.require(republish: true)
        self.resumeCustodyIfReady(self.session.call)
        self.notifyPrivacyCoverMayBeRemovedIfSafe()
      } else if closed.status != VaultStatusCode.viewingStale, current {
        self.session.privacyCover.require(republish: true)
        if closed.status != VaultStatusCode.expired {
          NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
        }
      }
      #if DEBUG
      self.testMultiWalletBackgroundLockDidFinish?()
      #endif
      if closed.status == VaultStatusCode.expired, self.session.sessionLockForegroundRetryPending,
         self.lifecycleGate.foregroundActive {
        self.startMultiWalletBackgroundLockAttemptIfIdle()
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
    // Failure is strict immediate lock, never a silently restored grace default.
    let delay = Result { try session.readAutoLockDelay() }
    session.autoLock.didEnterBackground(delaySeconds: try? delay.get()) { self.retireSensitiveState() }
    if case .failure = delay { session.autoLock.lockImmediately() }
    // Retirement has enqueued its cleanup; the drain check queues behind it.
    holdBackgroundRetirement()
  }

  /// Background retirement hands Rust cleanup and Lock to async workers. Ask
  /// iOS to defer suspension until they settle; a grace-period Lock is not held.
  private func holdBackgroundRetirement() {
    precondition(Thread.isMainThread)
    guard session.backgroundRetirementTask == .invalid else { return }
    let expire: () -> Void = { [weak self] in self?.endBackgroundRetirement() }
    #if DEBUG
    let task = testBeginBackgroundTask?(expire) ?? UIApplication.shared.beginBackgroundTask(
      withName: "VaultBackgroundRetirement", expirationHandler: expire)
    #else
    let task = UIApplication.shared.beginBackgroundTask(
      withName: "VaultBackgroundRetirement", expirationHandler: expire)
    #endif
    guard task != .invalid else { return }
    session.backgroundRetirementTask = task
    observeBackgroundRetirementDrain()
  }

  /// Every owner retired above stays pending until its exact cleanup receipt.
  private var backgroundRetirementPending: Bool {
    session.sessionLifecycleFenceQueued || session.sessionLockTask != nil || session.sessionLockInFlight || session.walletAttempt != nil ||
      session.walletPasscodeChange != nil || session.biometricSettings != nil || vault.isBusy ||
      session.recoveryAdmission.isBusy || session.setupFlow?.isTerminal == false ||
      session.phraseAdmission.isBusy || session.passphraseAdmission.isBusy ||
      (signingRounds.hasOwner && !signingRounds.hasSigningDisplay) || addressScans.hasOwner || unifiedScans.hasOwner
  }

  /// Each check first drains work already queued on the Rust worker.
  private func observeBackgroundRetirementDrain() {
    rustQueue.async {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.session.backgroundRetirementTask != .invalid else { return }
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

  func resetSensitiveState() {
    installCredentialCover(self.session.call)
    session.autoLock.lockImmediately()
    retireSensitiveState()
  }

  private func retireSensitiveState() {
    installCredentialCover(self.session.call)
    session.privateWorkEffects.applyRetirements()
    addressScans.applyRetirements()
    session.multiWalletMutationLock.lock()
    session.credentialBackgroundEpoch &+= 1
    session.multiWalletMutationLock.unlock()
    revokeQrKeepAwake()
    session.connectionPath.didBecomeInactive()
    scanPreviewPresentation.clearAll()
    // Close the admission gate before waiting on the Rust queue. Native work
    // already queued for the old generation will be rejected before dispatch.
    lifecycleGate.didBecomeInactive()
    session.interruptNativeReset()
    session.multiWalletForegroundResumePending = false
    session.sessionLockForegroundRetryPending = false
    let qrRevoked = session.qrPresentation?.revokeAll() == true
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if qrRevoked { IOSAppE2E.recordPresentationSnapshot(action: "background") }
    else { IOSAppE2E.recordPresentationBackgroundIfPending() }
    #endif
    cameraPermission.interrupt()
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = session.privateWorkEffects.hasWork || session.phraseAdmission.unavailable || session.passphraseAdmission.unavailable || signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault || cameraAdmissions.hasOwner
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
    let priorCoverReason = session.wordCoverReason
    if session.wordCoverReason == nil { session.wordCoverReason = "suspended" }
    defer { session.wordCoverReason = priorCoverReason }
    session.interruptWordDisplay(session.wordCoverReason!)
    session.recoveryPresenter?.suspendRestoreWakeHold()
    session.privacyCover.require(republish: lifecycleGate.foregroundActive)
    session.autoLock.didResignActive()
    session.privateWorkEffects.applyRetirements()
    addressScans.applyRetirements()
    revokeQrKeepAwake()
    session.connectionPath.didBecomeInactive()
    scanPreviewPresentation.clearAll()
    cameraPermission.willResignActive()
    session.credentialOperations.suspend()
    lifecycleGate.didBecomeInactive()
    session.multiWalletForegroundResumePending = false
    session.sessionLockForegroundRetryPending = false
    let qrRevoked = session.qrPresentation?.revokeAll() == true
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if qrRevoked { IOSAppE2E.recordPresentationSnapshot(action: "inactive") }
    #endif
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = session.phraseAdmission.unavailable || session.passphraseAdmission.unavailable || signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault || cameraAdmissions.hasOwner
    // Temporary inactivity (for example Control Center) keeps native setup
    // behind the privacy cover. Actual background retires it in resetSensitiveState().
    vault.willResignActive(allowIdleReset: !externalOwner, preserveAdmittedOperation: session.privateWorkEffects.hasLiveWork)
    unifiedScans.didBecomeInactive()
  }

  func didBecomeActive() {
    bindPrivacyWindow(self.session.call)
    session.autoLock.didBecomeActive()
    session.connectionPath.didBecomeActive()
    lifecycleGate.didBecomeActive()
    session.credentialOperations.resume()
    session.recoveryPresenter?.resume()
    session.multiWalletForegroundResumePending = true
    session.sessionLockForegroundRetryPending = session.sessionLockPending && !session.userLockRetryIsRequired()
    startMultiWalletBackgroundLockAttemptIfIdle()
    resumeCustodyIfReady(self.session.call)
  }

  func resumeCustodyIfReady(_: SessionCall) {
    precondition(Thread.isMainThread)
    // Foreground can precede protected-data readiness or the Rust Lock drain.
    // Retain this foreground's wake-up until both are ready. Inactivity clears
    // it, so a late OS notification cannot reopen a retired foreground.
    guard session.multiWalletForegroundResumePending,
          !session.sessionLifecycleFenceQueued, !session.sessionLockPending, !session.autoLock.requiresCover,
          lifecycleGate.ticketIfActive() != nil else { return }
    session.multiWalletForegroundResumePending = false
    resumeCustodyAfterBackgroundLock()
  }

  private func resumeCustodyAfterBackgroundLock() {
    precondition(Thread.isMainThread)
    vault.didBecomeActive()
    session.privacyCover.require(republish: true)
    session.biometricSettings?.resume()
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
    session.extraWordInput?.close()
    session.credentialOperations.revoke(reason: cause == .screenshot ? "screenshot" : "capture")
    session.walletPasscodeChange?.cancel()
    if session.setupFlow?.isPublicChoice == true {
      session.setupFlow?.interrupt(cause == .screenshot ? .screenshotTaken : .screenCaptureActive)
    }
    revokePrivatePresentation(closePhrase: true)
    session.biometricSettings?.revoke()
  }

  /// A capture-trait transition may arrive during the exact phrase OS handoff.
  /// Every other private owner retains its existing strict interruption policy.
  func captureProtectionChanged() {
    session.wordCoverReason = "capture"
    defer { session.wordCoverReason = nil }
    let unsafe = !accountDisplayIsSafe
    if unsafe { session.privacyCover.require(republish: true) }
    signingRounds.notifyPrivacyRevocation(cause: .capture)
    if unsafe {
      session.extraWordInput?.close()
      session.credentialOperations.revoke(reason: "capture")
      session.walletPasscodeChange?.cancel()
    }
    // Secret editors retain their own OS-prompt inactivity handling. Public
    // Lock still owns admission, and active capture revokes that exact owner.
    if session.setupFlow?.isPublicChoice == true,
       UIApplication.shared.applicationState == .active, !accountDisplayIsSafe {
      session.setupFlow?.interrupt(.screenCaptureActive)
    }
    revokePrivatePresentation(closePhrase: false)
    if !accountDisplayIsSafe { session.wordDisplayBorrow?.end("capture") }
    session.biometricSettings?.captureProtectionChanged()
  }

  func resumeCredentialVisualProtectionIfSafe() {
    precondition(Thread.isMainThread)
    guard accountDisplayIsSafe, lifecycleGate.ticketIfActive() != nil else { return }
    session.privacyCover.require(republish: true)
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
    if closePhrase { session.phrasePresenter?.close() }
    session.extraWordInput?.close()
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

  func bindPrivacyWindow(_: SessionCall) {
    let next = session.recoveryPresentationSource()?.viewIfLoaded?.window
    guard session.privacyWindow !== next else { return }
    session.credentialOperations.revoke(reason: "detached")
    retireWalletCredentialWork(self.session.call)
    if session.setupFlow?.isTerminal == false { session.setupFlow?.interrupt(.recoveryInterrupted) }
    session.wordDisplayBorrow?.end("interrupted")
    session.phrasePresenter?.interrupt()
    session.privacyWindow = next
    session.privacyCover.require(republish: true)
  }
}
