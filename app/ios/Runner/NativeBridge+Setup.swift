import AVFoundation
import Flutter
import Foundation
import UIKit

extension NativeBridge {
  struct SetupAccess { fileprivate init() {} }
  private var flowContext: SetupContext { setupContext(SetupAccess()) }
  private static var setupFlowGeneration: Int64 = 0

  func handleExtraWord(_ access: SetupCall, _ method: String,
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
            !flowContext.recoveryAdmission.hasFault, !flowContext.phraseAdmission.hasFault, !flowContext.passphraseAdmission.hasFault else {
        reply(IOSExtraWordInputOwner.failure(id, .storage)); return
      }
      guard flowContext.extraWordInput?.hasWork != true, !custodyUnavailable, !cameraAdmissions.hasOwner else {
        reply(IOSExtraWordInputOwner.failure(id, .busy)); return
      }
      guard accountDisplayIsSafe, !flowContext.privacyCover.requiresCover else {
        reply(IOSExtraWordInputOwner.failure(id, .unavailable)); return
      }
      let root: IOSVaultStorageGate.Owner
      do { root = try storageGate.reserveOwner() }
      catch {
        reply(IOSExtraWordInputOwner.failure(id, (error as? IOSVaultFailure) ?? .storage)); return
      }
      if let failure = flowContext.passphraseAdmission.reserve() {
        root.close(); reply(IOSExtraWordInputOwner.failure(id, failure)); return
      }
      let owner = IOSExtraWordInputOwner(id: id, coordinator: vault, storageOwner: root) { [weak self] outcome in
        guard let self else { root.abandon(); return }
        if case .failure(.storage) = outcome { root.block() }
        self.flowContext.passphraseAdmission.finish(outcome)
        root.close()
        self.notifyPrivacyCoverMayBeRemovedIfSafe()
      }
      rustAdmission.transition { flowContext.extraWordInput = owner }
      guard flowContext.privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
        protect: { [weak self] in self?.flowContext.passphraseAdmission.latchFault(); self?.flowContext.privacyCover.require() },
        retire: { [weak owner] _ in owner?.close() }) != nil else {
        owner.close { _ in reply(IOSExtraWordInputOwner.failure(id, .busy)) }; return
      }
      owner.begin { reply($0) }
      return
    }
    guard let owner = flowContext.extraWordInput, owner.id == id else {
      if method == "extraWord.cancel", !flowContext.passphraseAdmission.hasFault, !vault.hasCleanupFault {
        reply(["version": 1, "id": id, "status": "absent"])
      } else { reply(IOSExtraWordInputOwner.failure(id, .cancelled)) }
      return
    }
    switch method {
    case "extraWord.submit":
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, !flowContext.privacyCover.requiresCover else {
        owner.close { _ in reply(IOSExtraWordInputOwner.failure(id, .inactive)) }; return
      }
      owner.submit(fields: fields, packet: packet) { reply($0) }
    case "extraWord.await": owner.awaitOpened { reply($0) }
    case "extraWord.cancel":
      guard !flowContext.passphraseAdmission.hasFault, !vault.hasCleanupFault else {
        reply(IOSExtraWordInputOwner.failure(id, .storage)); return
      }
      owner.close { reply($0) }
    default: reply(IOSExtraWordInputOwner.failure(id, .storage))
    }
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
      try flowContext.lockMultiWalletForRecoveryEntry()
      return .emptyStore
    case .locked:
      return .claimedAddition(try flowContext.multiWallet.claimAdditionRecovery())
    default:
      throw IOSVaultFailure.unavailable
    }
  }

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
    if let failure = flowContext.recoveryAdmission.reserve() { completion(.failure(failure)); return nil }
    let entryAuthorization: RecoveryEntryAuthorization
    do {
      entryAuthorization = try authorizeRecoveryEntry(inventory: flowContext.inspectVaultInventory())
    } catch {
      flowContext.recoveryAdmission.finish(.failure((error as? IOSVaultFailure) ?? .storage))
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
      flowContext.recoveryAdmission.finish(.failure(.storage)); completion(.failure(.storage)); return nil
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
      store: flowContext.multiWallet, storageOwner: root, worker: rustQueue,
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
    let controller = IOSRecoveryOwner(workEffects: flowContext.privateWorkEffects, mode: mode, native: native,
      committer: committer,
      screenshotShielded: { [weak self] in self?.screenshotShieldConfirmed() == true },
      safe: { [weak self, weak presenter] in
        guard let self, let presenter else { return false }
        return root.isCurrent && self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe &&
          presenter.viewIfLoaded?.window != nil && presenter.presentedViewController == nil &&
          !presenter.isBeingPresented && !presenter.isBeingDismissed
      },
      cleanupFailure: { [recoveryAdmission = flowContext.recoveryAdmission] in root.block(); recoveryAdmission.latchFault() }) { [weak self] result in
        guard let self else { root.abandon(); completion(.failure(.storage)); return }
        let finish: (Result<Void, IOSVaultFailure>) -> Void = { settled in
          if self.flowContext.recoveryPresenter === presented { self.flowContext.recoveryPresenter = nil }
          self.flowContext.recoveryAdmission.finish(settled)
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
        let mayRetry = self.flowContext.setupFlow?.cancellationAllowsAdditionRetry == true
        self.rustQueue.async {
          let revoked: Result<Void, IOSVaultFailure>
          do {
            if case .failure(.cancelled) = result,
               root.isCurrent, self.lifecycleGate.ticketIfActive() != nil,
               mayRetry {
              try self.flowContext.multiWallet.renewAdditionRecovery(attempt)
            } else { try self.flowContext.multiWallet.lockUntilSettled() }
            revoked = result
          } catch {
            try? self.flowContext.multiWallet.lockUntilSettled()
            revoked = .failure(.storage)
          }
          DispatchQueue.main.async { finish(revoked) }
        }
      }
    presented = controller
    flowContext.recoveryPresenter = controller
    presentedOwner = true
    return (controller, concreteCommitter)
  }

  func handleRecoveryInput(_ access: SetupCall, _ method: String,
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
    guard let parent = flowContext.setupFlow, let owner = flowContext.recoveryPresenter,
          parent.id == id, parent.generation == generation else {
      if method == "recoveryInput.cancel" { reply(response("absent")) }
      else { failure(.cancelled) }
      return
    }
    guard flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == ObjectIdentifier(engine as AnyObject),
          !parent.isTerminal, parent.snapshot["phase"] as? String == "restoreInput",
          parent.revision == revision else { failure(.cancelled); return }
    if method == "recoveryInput.cancel" {
      do { reply(response(try owner.cancelInput(operation) ? "closed" : "absent")) }
      catch { failure((error as? IOSVaultFailure) ?? .storage) }
      return
    }
    guard !flowContext.recoveryAdmission.hasFault, !vault.hasCleanupFault else { failure(.storage); return }
    guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe,
          !flowContext.privacyCover.requiresCover else { failure(.inactive); return }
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
    guard flowContext.setupFlow?.isTerminal != false, flowContext.setupFlow?.id != request.id,
          Self.setupFlowGeneration < Int64.max else {
      result(Self.flutterError(code: "vault_busy", message: "Setup already has an owner.")); return
    }
    guard let ticket = lifecycleGate.ticketIfActive(), accountDisplayIsSafe else {
      result(Self.flutterError(code: "vault_inactive", message: "Setup is unavailable now.")); return
    }
    guard !vault.hasCleanupFault, !addressScans.hasCleanupFault, !flowContext.recoveryAdmission.hasFault,
          !flowContext.phraseAdmission.hasFault, !flowContext.passphraseAdmission.hasFault else {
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
      let inventory = preflight.isCurrent ? self.flowContext.inspectVaultInventory() : .unavailable
      DispatchQueue.main.async {
        var transferred = false
        defer { preflight.close(); if !transferred { root.close() } }
        guard preflight.isCurrent, self.lifecycleGate.isCurrent(ticket),
              self.rustAdmission.isCurrent(ownerTicket), self.accountDisplayIsSafe else {
          result(Self.flutterError(code: "vault_inactive", message: "Setup was interrupted.")); return
        }
        guard !self.vault.hasCleanupFault, !self.addressScans.hasCleanupFault,
              !self.flowContext.recoveryAdmission.hasFault, !self.flowContext.phraseAdmission.hasFault,
              !self.flowContext.passphraseAdmission.hasFault else {
          result(Self.flutterError(code: "vault_storage", message: "Setup cleanup was not confirmed.")); return
        }
        guard !self.custodyUnavailable else {
          result(Self.flutterError(code: "vault_busy", message: "Setup is unavailable now.")); return
        }
        guard inventory == .empty || inventory == .locked else {
          result(Self.flutterError(code: "vault_unavailable", message: "Setup requires usable storage.")); return
        }
        guard let mode = request.mode, let presenter = self.flowContext.recoveryPresentationSource(),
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
              self?.flowContext.quizCleanupResult = confirmed
              if self?.flowContext.wordDisplayBorrow?.request.id == owner.id { self?.flowContext.wordDisplayBorrow?.end("interrupted") }
              let cleanup = self?.flowContext.quizReadCleanup; self?.flowContext.quizReadCleanup = nil
              cleanup?(confirmed)
              owner.finishQuizCleanup(confirmed: confirmed)
              if !confirmed { self?.flowContext.wordDisplayCleanupFault = true }
              self?.flowContext.quizCleanupResult = nil
              self?.flowContext.privacyCover.observeOperationSettlement()
            }
            if case .success = outcome { self?.flowContext.securityLogObserver.recordCompletedSetup(mode: mode) }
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
        guard let setupWork = self.flowContext.privateWorkEffects.bind(VAULT_WORK_SETUP, root: root,
          protect: { [weak self] in self?.flowContext.recoveryAdmission.latchFault(); self?.flowContext.privacyCover.require() },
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
            guard let self, let presenter, let window, let scene, self.flowContext.setupFlow?.generation == generation,
                  self.flowContext.setupFlow?.id == request.id, root.isCurrent,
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
                  self.flowContext.setupFlow?.id == request.id, self.flowContext.setupFlow?.generation == generation,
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
                  self.flowContext.setupFlow?.id == request.id, self.flowContext.setupFlow?.generation == generation,
                  presenter.viewIfLoaded?.window === window, window.windowScene === scene,
                  presenter.presentedViewController == nil,
                  !presenter.isBeingPresented, !presenter.isBeingDismissed,
                  self.lifecycleGate.ticketIfActive() != nil, self.accountDisplayIsSafe else {
              throw IOSVaultFailure.inactive
            }
            try controller.continuePublicBackup(action)
            if action == .beginQuiz { try self.flowContext.setupFlow?.publishQuiz(controller.quizState()) }
          },
          cancel: { controller.close() })
        accepted = owner
        registeredSetup = owner
        controller.configurePublicBackup(
          accepted: { [weak owner] in owner?.acceptCreateSave() },
          quizExposed: { [weak self, weak owner] in owner?.quizScopeActive == true && self?.flowContext.privacyCover.requiresCover == false },
          transition: { [weak self, weak owner, weak presenter, weak window, weak scene] phase in
            guard let self, let owner else { return }
            guard let presenter, let window, let scene, self.flowContext.setupFlow === owner, root.isCurrent,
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
        self.flowContext.setupFlow = owner
        transferred = true
        result(owner.snapshot)
      }
    }
  }

  func handleSetupDisplay(_ access: SetupCall, _ method: String, fields: [String: IOSCredentialWirePacket.Value],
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
    guard let flow = flowContext.setupFlow, flow.id == request.id, flow.generation == request.generation else {
      reply(request.failed("staleRead")); return
    }
    if flow.displaySuspended {
      reply(request.failed(flow.matchesSuspendedDisplay(request) ? "inactive" : "staleRead")); return
    }
    guard (flow.isQuizReady && request.round != nil) || (flow.matchesWords(request) && request.round == nil),
          method != "quizDisplay.setup.choose" || request.round != nil else {
      reply(request.failed(flow.isQuizReady == (request.round != nil) ? "staleRead" : "invalidRequest")); return
    }
    guard !flowContext.quizAdvancePending else { reply(request.failed("busy")); return }
    if method == "quizDisplay.setup.choose" {
      guard case .integer(let slot)? = fields["slot"], (1...5).contains(slot) else {
        reply(request.failed("invalidRequest")); return
      }
      guard flow.matchesQuiz(request), !flow.quizReadAnswered,
            let borrow = flowContext.wordDisplayBorrow, borrow.request == request, borrow.delivered,
            borrow.isOpen, !borrow.closing,
            flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == flowContext.wordDisplayEngine else {
        reply(request.failed("staleRead")); return
      }
      if let failure = borrow.currentFailure() {
        reply(request.failed(IOSWordDisplayBorrow.code(failure))); flowContext.interruptWordDisplay(IOSWordDisplayBorrow.reason(failure)); return
      }
      do {
        try flow.reserveQuizAnswer(request)
        guard let controller = flowContext.recoveryPresenter else { throw IOSVaultFailure.cancelled }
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
      guard let borrow = flowContext.wordDisplayBorrow, borrow.request == request, borrow.delivered,
            borrow.isOpen, !borrow.closing,
            flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == flowContext.wordDisplayEngine else {
        reply(request.failed("staleRead")); return
      }
      if let failure = borrow.currentFailure() {
        reply(request.failed(IOSWordDisplayBorrow.code(failure))); flowContext.interruptWordDisplay(IOSWordDisplayBorrow.reason(failure)); return
      }
      do { try flow.beginQuizScope(request) }
      catch { reply(request.failed("staleRead")); return }
      flowContext.quizAdvancePending = true
      borrow.end("continued") { [weak self] confirmed in
        self?.flowContext.quizAdvancePending = false
        if confirmed { flow.continuedWords(request) }
        var value = request.fields; value["status"] = "retired"; value["cleanup"] = confirmed ? "settled" : "uncertain"
        reply(value)
      }
      return
    }
    guard flow.matchesQuiz(request) else { reply(request.failed("staleRead")); return }
    guard let borrow = flowContext.wordDisplayBorrow, borrow.request == request else {
      guard !flow.quizReadAnswered else { reply(request.failed("staleRead")); return }
      handleWordDisplay(access, method, fields: fields, packet: packet, request: request, reply: reply)
      return
    }
    guard borrow.isOpen, !borrow.closing, borrow.delivered, flow.quizReadAnswered else {
      reply(request.failed("staleRead")); return
    }
    if let failure = borrow.currentFailure() {
      reply(request.failed(IOSWordDisplayBorrow.code(failure))); flowContext.interruptWordDisplay(IOSWordDisplayBorrow.reason(failure)); return
    }
    flowContext.quizAdvancePending = true
    borrow.end("continued") { [weak self] confirmed in
      guard let self else { reply(request.failed("unavailable")); return }
      self.flowContext.quizAdvancePending = false
      guard confirmed else { reply(request.failed("cleanupUncertain")); flow.interrupt(.storage); return }
      do {
        guard let controller = self.flowContext.recoveryPresenter else { throw IOSVaultFailure.cancelled }
        try flow.publishQuiz(controller.quizState(), advancing: true)
        if flow.isQuizReady {
          var next = IOSWordDisplayRequest(id: flow.id, generation: flow.generation, revision: flow.revision)
          next.round = Int64((flow.snapshot["round"] as? Int) ?? 0)
          self.handleWordDisplay(access, method, fields: fields, packet: packet, request: next) { value in
            if let failure = value as? [String: Any], failure["status"] as? String == "failed",
               let code = failure["code"] as? String { reply(request.failed(code)) }
            else { reply(value) }
          }
        } else {
          var value = flow.snapshot; value["status"] = "advanced"; value["cleanup"] = "settled"
          self.flowContext.privacyCover.observeOperationSettlement()
          reply(value)
        }
      } catch {
        let failure = (error as? IOSVaultFailure) ?? .native
        reply(request.failed(IOSWordDisplayBorrow.code(failure))); flow.interrupt(failure)
      }
    }
  }

  func handleWordDisplay(_ access: SetupCall, _ method: String, fields: [String: IOSCredentialWirePacket.Value],
                                 packet: IOSCredentialWirePacket, request supplied: IOSWordDisplayRequest? = nil,
                                 reply: @escaping (Any?) -> Void) {
    let absent = IOSWordDisplayRequest(id: String(repeating: "0", count: 64), generation: nil, revision: nil)
    guard let request = supplied ?? IOSWordDisplayRequest.parse(method, fields: fields, packet: packet) else {
      reply(absent.failed("invalidRequest")); return
    }
    if flowContext.wordDisplayBorrow?.request == request,
       flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) != flowContext.wordDisplayEngine {
      reply(request.failed("staleRead")); return
    }
    if flowContext.wordDisplayBorrow?.request != request {
      guard flowContext.wordDisplayBorrow?.isOpen != true, !flowContext.wordDisplayCleanupFault else {
        reply(request.failed(flowContext.wordDisplayCleanupFault ? "cleanupUncertain" : "busy")); return
      }
      let source = flowContext.recoveryPresentationSource()
      let window = source?.viewIfLoaded?.window
      let scene = window?.windowScene
      let engine = flowContext.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
      let safe: () -> IOSVaultFailure? = { [weak self, weak source, weak window, weak scene] in
        guard let self, let source, let window, let scene, let messenger = self.flowContext.credentialMessenger,
              ObjectIdentifier(messenger as AnyObject) == engine,
              self.flowContext.recoveryPresentationSource() === source, source.viewIfLoaded?.window === window,
              window.windowScene === scene else { return .cancelled }
        guard !self.flowContext.wordDisplayCleanupFault, !self.vault.hasCleanupFault,
              !self.flowContext.recoveryAdmission.hasFault, !self.flowContext.phraseAdmission.hasFault else { return .storage }
        guard self.lifecycleGate.ticketIfActive() != nil, self.flowContext.protectedDataAvailable else { return .inactive }
        guard self.accountDisplayIsSafe else { return .screenCaptureActive }
        // A pre-existing global cover needs a public frame before Ready. Do
        // not open W there and make that same Ready permanently unsafe.
        guard !self.flowContext.privacyCover.requiresCover else { return .inactive }
        if request.setup {
          guard request.round == nil ? self.flowContext.setupFlow?.matchesWords(request) == true && self.flowContext.setupFlow?.quizScopeActive != true :
            self.flowContext.setupFlow?.matchesQuiz(request) == true else { return .cancelled }
        } else {
          guard self.flowContext.phrasePresenter?.id == request.id, self.flowContext.phrasePresenter?.readAuthorized == true,
                self.vault.phrasePresentationIsCurrent(id: request.id) else { return .cancelled }
        }
        return nil
      }
      if let failure = safe() { reply(request.failed(IOSWordDisplayBorrow.code(failure))); return }
      flowContext.wordDisplayEngine = engine
      flowContext.wordDisplayBorrow = IOSWordDisplayBorrow(workEffects: flowContext.privateWorkEffects, request: request, safe: safe,
        read: { [weak self] completion in
          guard let self else { completion(.failure(.cancelled)); return }
          if request.setup {
            do {
              guard let controller = self.flowContext.recoveryPresenter else { throw IOSVaultFailure.cancelled }
              self.flowContext.setupFlow?.displayReadStarted(request)
              let packet = try request.round == nil ? controller.wordDisplayPacket(request) : controller.quizDisplayPacket(request)
              if request.round == nil { self.flowContext.setupFlow?.deliveredWords(request) }
              completion(.success(packet))
            } catch {
              let failure = (error as? IOSVaultFailure) ?? .native
              if request.round != nil { self.flowContext.setupFlow?.noteQuizFailure(failure) }
              completion(.failure(failure))
            }
          } else if let owner = self.flowContext.phrasePresenter, owner.id == request.id { owner.consume(completion) }
          else { completion(.failure(.cancelled)) }
        }, cleanup: { [weak self] reason, complete in
          guard let self else { complete(false); return }
          if request.setup {
            guard let flow = self.flowContext.setupFlow, flow.id == request.id, flow.generation == request.generation else {
              complete(false); return
            }
            self.flowContext.recoveryPresenter?.retireWordDisplay()
            if reason == "continued" { complete(true); return }
            if reason == "suspended" {
              flow.suspendDisplay()
              self.flowContext.recoveryPresenter?.suspendDisplay()
              complete(true)
              return
            }
            let failure = Self.wordDisplayFailure(reason)
            if flow.quizScopeActive {
              flow.noteQuizFailure(failure)
              if let confirmed = self.flowContext.quizCleanupResult { complete(confirmed) }
              else { self.flowContext.quizReadCleanup = complete; flow.interrupt(failure) }
              return
            }
            flow.interrupt(failure)
            flow.cancel { value in complete(value["code"] as? String != "vault_storage") }
          } else if let owner = self.flowContext.phrasePresenter, owner.id == request.id {
            owner.close { outcome in if case .success = outcome { complete(true) } else { complete(false) } }
          } else { complete(!self.flowContext.phraseAdmission.hasFault && !self.vault.hasCleanupFault) }
        }, settled: { [weak self] confirmed in
          guard let self else { return }
          if !confirmed { self.flowContext.wordDisplayCleanupFault = true }
          self.flowContext.privacyCover.observeWordSettlement()
        })
      guard flowContext.wordDisplayBorrow != nil else { reply(request.failed("busy")); return }
      if request.round != nil { flowContext.wordDisplayBorrow?.observe { _ in } }
    }
    guard let borrow = flowContext.wordDisplayBorrow else { reply(request.failed("staleRead")); return }
    if method.hasSuffix(".awaitTerminal") { borrow.observe(reply) }
    else { borrow.consume(reply) }
  }

  func handleSetupFlow(_: SetupCall, _ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let request = IOSSetupFlowRequest.parse(call.method, call.arguments) else {
      result(Self.flutterError(code: "invalid_argument", message: "Invalid setup request.")); return
    }
    if call.method == "beginSetupFlow" { beginSetupFlow(request, result: result); return }
    guard let flow = flowContext.setupFlow, flow.matches(request) else {
      if ["readSetupFlow", "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination"].contains(call.method) { result(request.absent) }
      else { result(Self.flutterError(code: "invalid_argument", message: "Setup owner does not match.")) }
      return
    }
    switch call.method {
    case "readSetupFlow":
      if flow.quizScopeActive, flowContext.wordDisplayBorrow?.isOpen == true {
        result(Self.flutterError(code: "vault_busy", message: "Backup read is pending."))
      } else { result(flow.snapshot) }
    case "cancelSetupFlow":
      if flowContext.wordDisplayBorrow?.request.id == flow.id { flowContext.wordDisplayBorrow?.end("cancelled") }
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
              flowContext.wordDisplayBorrow?.isOpen != true, !flowContext.quizAdvancePending,
              !flowContext.wordDisplayCleanupFault, let controller = flowContext.recoveryPresenter else {
          result(Self.flutterError(code: "vault_inactive", message: "Setup display is not ready to resume.")); return
        }
        do { try flow.resumeDisplay(request, refresh: controller.resumeDisplay) { result($0) } }
        catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .native,
          message: "Setup display did not resume.")) }
        return
      }
      if (request.action == .save || request.action == .showWordsAgain),
         flow.quizScopeActive || flowContext.wordDisplayBorrow?.isOpen == true {
        result(Self.flutterError(code: "vault_busy", message: "Backup cleanup is pending.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, !flow.displaySuspended else {
        result(Self.flutterError(code: "vault_inactive", message: "Setup presentation is unavailable.")); return
      }
      if request.action == .revealWords || request.action == .showWordsAgain,
         flowContext.privacyCover.requiresCover {
        result(Self.flutterError(code: "vault_inactive", message: "Setup is awaiting its safe public frame.")); return
      }
      if request.action == .beginQuiz {
        guard flow.quizScopeActive, flowContext.wordDisplayBorrow?.isOpen != true,
              flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == flowContext.wordDisplayEngine else {
          result(Self.flutterError(code: "vault_busy", message: "Backup cleanup is pending.")); return
        }
      }
      do { try flow.proceed(request, admitted: { self.flowContext.credentialOperations.didAdmitSecurityOwner() }) { result($0) } }
      catch { result(Self.flutterError(code: "invalid_argument", message: "Setup step was not admitted.")) }
    }
  }

  func handleWalletAddition(_: SetupCall, _ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let painted = IOSPresentationRequest.lockWallet(call.arguments) else {
      result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet lock request.")); return
    }
    guard let ticket = lifecycleGate.ticketIfActive() else {
      result(Self.flutterError(code: "vault_inactive", message: "Wallet lock is unavailable now.")); return
    }
    guard !vault.hasCleanupFault, !addressScans.hasCleanupFault,
          !flowContext.recoveryAdmission.hasFault, !flowContext.phraseAdmission.hasFault, !flowContext.passphraseAdmission.hasFault else {
      result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
    }
    guard !custodyUnavailable, !hasPrivatePresentation, !cameraAdmissions.hasOwner,
          flowContext.walletAttempt == nil, flowContext.walletPasscodeChange == nil,
          flowContext.responseDisplayId == nil else {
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
    guard flowContext.bindWalletWork(root) else {
      use.close(); root.close()
      result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
    }
    let ownerTicket = rustAdmission.ticket()
    rustQueue.async {
      let capacity = Result {
        #if DEBUG
        if let testCapacityReached = self.flowContext.testCapacityReached {
          return try testCapacityReached()
        }
        #endif
        return try self.flowContext.multiWallet.capacityReached()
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
          self.flowContext.publishMultiWalletRetirement(publicFramePainted: painted)
          self.rustQueue.async {
            #if DEBUG
            self.testBeforeWalletAdditionTransfer?()
            #endif
            let isCurrent = {
              use.isCurrent && root.privateWork?.live == true && self.lifecycleGate.isCurrent(ticket) &&
                self.rustAdmission.isCurrent(ownerTicket)
            }
            var transfer = Result {
              try self.flowContext.multiWallet.beginAdditionTransfer(current: {
                isCurrent()
              })
            }
            #if DEBUG
            self.testAfterWalletAdditionTransfer?()
            #endif
            if case .failure = transfer {
              do { try self.flowContext.multiWallet.lockUntilSettled() }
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
                    try self.flowContext.multiWallet.lockUntilSettled()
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
                self.flowContext.privacyCover.observeOperationSettlement()
                result(["version": 1, "status": "locked"])
              case .success:
                result(Self.flutterError(code: "vault_inactive",
                  message: "Recovery was interrupted."))
              case .failure(let error):
                self.flowContext.privacyCover.require(republish: true)
                let failure = (error as? IOSVaultFailure) ?? .storage
                result(Self.flutterError(failure: failure,
                  message: "Wallet lock did not complete."))
              }
            }
          }
        }
      }
    }
  }
}
