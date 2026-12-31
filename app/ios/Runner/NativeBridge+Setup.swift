import AVFoundation
import Flutter
import Foundation
import UIKit

extension NativeBridge {
  struct SetupAccess { fileprivate init() {} }
  private var flowContext: SetupContext { setupContext(SetupAccess()) }
  private static var setupFlowGeneration: Int64 = 0

  func handlePassphraseAccount(_ access: SetupCall, _ method: String,
    fields: [String: IOSCredentialWirePacket.Value], packet: IOSCredentialWirePacket,
    reply: @escaping (Any?) -> Void) {
    let id = packet.string(fields["id"], maximum: 64) ?? String(repeating: "0", count: 64)
    let keys: Set<String> = method == "passphraseAccount.submit"
      ? ["version", "id", "token", "primary", "confirmation"] : ["version", "id"]
    guard Set(fields.keys) == keys, case .integer(1)? = fields["version"],
          IOSCredentialOperationOwner.validID(id) else {
      reply(IOSPassphraseAccountInputOwner.failure(id, .storage)); return
    }
    if method == "passphraseAccount.begin" {
      if let failure = admissionFailure(VAULT_ADMIT_START) {
        reply(IOSPassphraseAccountInputOwner.failure(id, failure)); return
      }
      guard accountDisplayIsSafe, !flowContext.privacyCover.requiresCover else {
        reply(IOSPassphraseAccountInputOwner.failure(id, .unavailable)); return
      }
      let facts = cameraAdmissionFacts() | VAULT_FACT_UNCOVERED
      let root: IOSVaultStorageGate.Owner
      let use: IOSVaultStorageGate.Use
      do {
        root = try storageGate.reserveOwner()
        do { use = try root.acquireUse() } catch { root.close(); throw error }
      } catch {
        reply(IOSPassphraseAccountInputOwner.failure(id, (error as? IOSVaultFailure) ?? .storage)); return
      }
      if let failure = flowContext.passphraseAdmission.reserve() {
        use.close(); root.close(); reply(IOSPassphraseAccountInputOwner.failure(id, failure)); return
      }
      guard flowContext.bindWalletWork(root), let ticket = root.privateWork?.ticket else {
        flowContext.passphraseAdmission.finish(.failure(.busy))
        use.close(); root.close()
        reply(IOSPassphraseAccountInputOwner.failure(id, .busy)); return
      }
      let owner = IOSPassphraseAccountInputOwner(
        id: id, ticket: ticket, lifecycle: vault.lifecycleDriver,
        multiWallet: flowContext.multiWallet, worker: rustQueue,
        storageOwner: root, storageUse: use
      ) { [weak self] outcome in
        guard let self else { root.abandon(); return }
        if case .failure(.storage) = outcome { root.block() }
        self.flowContext.passphraseAdmission.finish(outcome)
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        if case .success = outcome, self.vault.passphraseContextKind() == .passphrase {
          CoverageDevice.post("hidden-opened")
        }
        #endif
        self.flowContext.activePassphraseAccountTicket = 0
        if self.flowContext.passphraseAccountInput?.ticket == ticket { self.flowContext.passphraseAccountInput = nil }
        root.close()
        self.notifyPrivacyCoverMayBeRemovedIfSafe()
      }
      flowContext.activePassphraseAccountTicket = ticket
      rustAdmission.transition { flowContext.passphraseAccountInput = owner }
      owner.begin(facts: facts) { reply($0) }
      return
    }
    guard let owner = flowContext.passphraseAccountInput, owner.id == id else {
      if method == "passphraseAccount.cancel", !flowContext.passphraseAdmission.hasFault, !vault.hasCleanupFault {
        reply(["version": 1, "id": id, "status": "absent"])
      } else { reply(IOSPassphraseAccountInputOwner.failure(id, .cancelled)) }
      return
    }
    switch method {
    case "passphraseAccount.submit":
      let uncovered = accountDisplayIsSafe && !flowContext.privacyCover.requiresCover
      let facts = cameraAdmissionFacts() | (uncovered ? VAULT_FACT_UNCOVERED : 0)
      owner.submit(fields: fields, packet: packet, facts: facts) { reply($0) }
    case "passphraseAccount.await": owner.awaitOpened { reply($0) }
    case "passphraseAccount.cancel":
      guard !flowContext.passphraseAdmission.hasFault, !vault.hasCleanupFault else {
        reply(IOSPassphraseAccountInputOwner.failure(id, .storage)); return
      }
      owner.cancel { reply($0) }
    default: reply(IOSPassphraseAccountInputOwner.failure(id, .storage))
    }
  }

  private func prepareRecovery(mode: IOSRecoveryMode, from presenter: UIViewController,
                       storageOwner suppliedOwner: IOSVaultStorageGate.Owner? = nil,
                       preserveLockedAddition: Bool = false,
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
    // This flow already holds the root, which a read ignores.
    if let failure = admissionFailure(VAULT_ADMIT_READ) { completion(.failure(failure)); return nil }
    guard presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil, !presenter.isBeingDismissed, !presenter.isBeingPresented
    else { completion(.failure(.busy)); return nil }
    if let failure = flowContext.recoveryAdmission.reserve() { completion(.failure(failure)); return nil }
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return root.isCurrent && IOSNativeOwner.reset()
    }
    guard cleared else {
      root.block()
      flowContext.recoveryAdmission.finish(.failure(.storage)); completion(.failure(.storage)); return nil
    }
    weak var presented: IOSRecoveryOwner?
    let concreteCommitter = IOSMultiWalletRecoveryCommitter(
      store: flowContext.multiWallet, storageOwner: root, worker: rustQueue,
      preserveLockedAddition: preserveLockedAddition,
      authorizeSetup: { [weak self] method, completion in
        guard let self, let setupTicket = root.privateWork?.ticket else {
          completion(.failure(.inactive)); return
        }
        self.flowContext.rustCredentialRelay.beginSetup(
          parent: setupTicket, method: method,
          facts: self.flowContext.admissionFacts(foreground: self.lifecycleGate.ticketIfActive() != nil),
          completion: completion)
      })
    #if DEBUG
    concreteCommitter.testPrepareBiometricEnrollment = testPrepareSetupBiometricEnrollment
    #endif
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let committer: IOSRecoveryCommitter = IOSAppE2E.recoveryCommitter(concreteCommitter)
    #else
    let committer: IOSRecoveryCommitter = concreteCommitter
    #endif
    let controller = IOSRecoveryOwner(mode: mode,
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
        if self.flowContext.recoveryPresenter === presented { self.flowContext.recoveryPresenter = nil }
        self.flowContext.recoveryAdmission.finish(result)
        if case .failure(.storage) = result { root.block() }
        root.close()
        completion(result)
      }
    presented = controller
    flowContext.recoveryPresenter = controller
    presentedOwner = true
    return (controller, concreteCommitter)
  }

  static func restoreSubmission(status: UInt32, reply: UInt32) -> Result<Bool, IOSVaultFailure> {
    guard status == 0 else { return .failure(.storage) }
    switch reply {
    case VAULT_SETUP_OUTCOME_COMPLETED, VAULT_SETUP_OUTCOME_NONE: return .success(true)
    case VAULT_SETUP_OUTCOME_INVALID_WORDS: return .success(false)
    case VAULT_SETUP_OUTCOME_STALE, VAULT_SETUP_OUTCOME_CANCELLED: return .failure(.cancelled)
    case VAULT_SETUP_OUTCOME_INVALID_REQUEST: return .failure(.invalidInput)
    case VAULT_SETUP_OUTCOME_INACTIVE: return .failure(.inactive)
    case VAULT_SETUP_OUTCOME_EXPIRED: return .failure(.expired)
    case VAULT_SETUP_OUTCOME_BUSY: return .failure(.busy)
    case VAULT_SETUP_OUTCOME_DENIED: return .failure(.denied)
    case VAULT_SETUP_OUTCOME_UNAVAILABLE: return .failure(.unavailable)
    default: return .failure(.storage)
    }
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
      let code = [IOSVaultFailure.busy, .inactive, .cancelled, .expired, .denied, .unavailable, .invalidInput].contains(error)
        ? error.channelCode : "vault_storage"
      reply(response("failed", ["code": code]))
    }
    guard let parent = flowContext.setupFlow, flowContext.recoveryPresenter?.isCurrent == true,
          parent.id == id, parent.generation == generation else {
      if method == "recoveryInput.cancel" { reply(response("absent")) }
      else { failure(.cancelled) }
      return
    }
    guard flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == ObjectIdentifier(engine as AnyObject),
          !parent.isTerminal, parent.snapshot["phase"] as? String == "restoreInput",
          parent.revision == revision else {
      if storageGate.hasCleanupFault { parent.interrupt(.storage); failure(.storage) }
      else { failure(.cancelled) }
      return
    }
    if method == "recoveryInput.cancel" {
      let cancelled = vault_setup_action(parent.ticket, VAULT_SETUP_COMMAND_INPUT_CANCEL,
        UInt32(revision), 0, IOSMonotonicClock.milliseconds(), cameraAdmissionFacts())
      vault.lifecycleDriver.apply(cancelled)
      if cancelled.status != 0 || cancelled.reply == VAULT_SETUP_OUTCOME_STORAGE ||
          cancelled.reply == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN {
        storageGate.block(); parent.interrupt(.storage); failure(.storage); return
      }
      guard cancelled.reply == VAULT_SETUP_OUTCOME_CLOSED else { reply(response("absent")); return }
      reply(response("closed"))
      return
    }
    guard !flowContext.recoveryAdmission.hasFault, !vault.hasCleanupFault else { failure(.storage); return }
    guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe,
          !flowContext.privacyCover.requiresCover else { failure(.inactive); return }
    if method == "recoveryInput.begin" {
      let token = IOSWalletBytes(count: 32)
      defer { token.erase() }
      let status = vault_setup_token(parent.ticket, token.pointer)
      if status == UInt32(VAULT_STATUS_INTERNAL) {
        storageGate.block(); parent.interrupt(.storage); failure(.storage); return
      }
      guard status == 0 else { failure(.unavailable); return }
      reply(response("input", ["token": FlutterStandardTypedData(bytes: token.transportCopy())]))
    } else {
      let outcome: Result<Bool, IOSVaultFailure>? = packet.withInput(fields["token"]) { token in
        packet.withInput(fields["indices"]) { indices in
          guard token.count == 32, indices.count == 48,
                stride(from: 0, to: indices.count, by: 2).allSatisfy({ indices[$0] < 8 }) else { return nil }
          let submitRes = vault_setup_submit(parent.ticket, token.baseAddress, token.count,
            indices.baseAddress, indices.count, IOSMonotonicClock.milliseconds())
          vault.lifecycleDriver.apply(submitRes)
          return Self.restoreSubmission(status: submitRes.status, reply: submitRes.reply)
        }
      }
      guard let outcome else { failure(.storage); return }
      switch outcome {
      case .success(let ok): reply(response(ok ? "accepted" : "invalidWords"))
      case .failure(let err):
        if err == .storage { storageGate.block(); parent.interrupt(.storage) }
        failure(err)
      }
    }
  }

  func handleRecoveryCheck(_ access: SetupCall,
      fields: [String: IOSCredentialWirePacket.Value], packet: IOSCredentialWirePacket,
      engine: FlutterBinaryMessenger, reply: @escaping (Any?) -> Void) {
    precondition(Thread.isMainThread)
    guard Set(fields.keys) == ["version", "operation", "indices"],
          case .integer(1)? = fields["version"],
          let operation = packet.string(fields["operation"], maximum: 64),
          IOSCredentialOperationOwner.validID(operation) else {
      reply(nil); return
    }
    func response(_ status: String, _ extra: [String: Any] = [:]) -> [String: Any] {
      ["version": 1, "operation": operation, "status": status].merging(extra) { _, new in new }
    }
    func failure(_ error: IOSVaultFailure) {
      let code = [IOSVaultFailure.busy, .inactive, .cancelled, .expired, .denied, .unavailable, .invalidInput].contains(error)
        ? error.channelCode : "vault_storage"
      reply(response("failed", ["code": code]))
    }
    guard flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == ObjectIdentifier(engine as AnyObject) else {
      failure(.cancelled); return
    }
    if let error = admissionFailure(VAULT_ADMIT_READ) { failure(error); return }
    guard let ticket = lifecycleGate.ticketIfActive(), accountDisplayIsSafe,
          !flowContext.privacyCover.requiresCover else {
      failure(.inactive); return
    }
    let copied: IOSWalletBytes? = packet.withInput(fields["indices"]) { indices in
      guard indices.count == 48,
            stride(from: 0, to: indices.count, by: 2).allSatisfy({ indices[$0] < 8 }),
            let base = indices.baseAddress else { return nil }
      let buffer = IOSWalletBytes(count: 48)
      buffer.pointer.update(from: base, count: 48)
      return buffer
    }
    guard let bytes = copied else {
      failure(.invalidInput); return
    }
    let slot = flowContext.recoveryCheck
    guard let work = slot.begin(bytes) else { bytes.erase(); failure(.busy); return }
    let admissionTicket = rustAdmission.ticket()
    let engineId = ObjectIdentifier(engine as AnyObject)
    rustQueue.async { [weak self] in
      let result = work.verify { input -> VaultRecoveryCheckResult? in
        guard let self, self.lifecycleGate.foregroundActive,
              self.rustAdmission.isCurrent(admissionTicket) else { return nil }
        return vault_recovery_check_verify(input.pointer, input.count)
      }
      DispatchQueue.main.async { [weak self] in
        let current = slot.finish(work)
        guard let self,
              self.flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == engineId else {
          failure(.cancelled); return
        }
        if let error = self.admissionFailure(VAULT_ADMIT_READ) { failure(error); return }
        guard self.lifecycleGate.isCurrent(ticket), self.accountDisplayIsSafe,
              !self.flowContext.privacyCover.requiresCover else {
          failure(.inactive); return
        }
        guard current, self.rustAdmission.isCurrent(admissionTicket), let result else {
          failure(.cancelled); return
        }
        switch result.status {
        case VaultStatusCode.ok:
          switch result.verdict {
          case UInt32(VAULT_RECOVERY_CHECK_VERDICT_MATCHED): reply(response("matched"))
          case UInt32(VAULT_RECOVERY_CHECK_VERDICT_MISMATCH): reply(response("mismatch"))
          case UInt32(VAULT_RECOVERY_CHECK_VERDICT_INVALID_WORDS): reply(response("invalidWords"))
          default: failure(.storage)
          }
        case VaultStatusCode.invalidInput: failure(.invalidInput)
        case VaultStatusCode.pending: failure(.busy)
        case VaultStatusCode.viewingStale, VaultStatusCode.viewingUnavailable, VaultStatusCode.unavailable:
          failure(.unavailable)
        default: failure(.storage)
        }
      }
    }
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
    guard flowContext.setupFlow?.isSettled != false, flowContext.setupFlow?.id != request.id,
          Self.setupFlowGeneration < Int64.max else {
      result(Self.flutterError(code: "vault_busy", message: "Setup already has an owner.")); return
    }
    guard !refuses(VAULT_ADMIT_START, result, "Setup is unavailable now.") else { return }
    guard let ticket = lifecycleGate.ticketIfActive(), accountDisplayIsSafe else {
      result(Self.flutterError(code: "vault_inactive", message: "Setup is unavailable now.")); return
    }
    let initialFacts = cameraAdmissionFacts()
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
    let engine = flowContext.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
    rustQueue.async {
      let inventory = preflight.isCurrent ? self.flowContext.inspectVaultInventory() : .unavailable
      DispatchQueue.main.async {
        var transferred = false
        defer { preflight.close(); if !transferred { root.close() } }
        guard self.flowContext.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == engine,
              preflight.isCurrent, self.lifecycleGate.isCurrent(ticket),
              self.rustAdmission.isCurrent(ownerTicket), self.accountDisplayIsSafe else {
          result(Self.flutterError(code: "vault_inactive", message: "Setup was interrupted.")); return
        }
        // This flow already holds the root, which a read ignores.
        guard !self.refuses(VAULT_ADMIT_READ, result, "Setup is unavailable now.") else { return }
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
          mode: mode, from: presenter, storageOwner: root,
          preserveLockedAddition: inventory == .locked,
          completion: { [weak self] outcome in
            guard let owner = accepted else {
              if case .failure(let value) = outcome { preparationFailure = value }
              else { preparationFailure = .native }
              return
            }
            guard !owner.isSettled else { return }
            owner.settle(outcome)
            if owner.snapshot["phase"] as? String == "completed" {
              self?.flowContext.securityLogObserver.recordCompletedSetup(mode: mode)
              self?.flowContext.recordPrivacyInventory(.occupied, settle: true)
            } else {
              self?.flowContext.privacyCover.observeOperationSettlement()
            }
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
          }, ended: { [weak self] in
            registeredSetup?.rootDrained(confirmed: self?.storageGate.hasCleanupFault == false &&
              self?.flowContext.recoveryAdmission.hasFault == false)
          }) else {
          controller.interrupt()
          result(Self.flutterError(code: "vault_busy", message: "Setup did not begin.")); return
        }
        let generation = Self.setupFlowGeneration + 1
        guard setupWork.phase(VAULT_WORK_PHASE_RETAINED) else {
          controller.close()
          result(Self.flutterError(code: "vault_inactive", message: "Setup was interrupted.")); return
        }
        let owner = IOSSetupFlowOwner(work: setupWork, id: request.id, generation: generation, mode: mode,
          lifecycle: self.vault.lifecycleDriver,
          credentialChildTicket: { [weak self] in self?.flowContext.rustCredentialRelay.activeWorkTicket ?? 0 },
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
          continueBackup: { [weak self, weak presenter, weak window, weak scene] _ in
            guard let self, let presenter, let window, let scene, root.isCurrent,
                  self.flowContext.setupFlow?.id == request.id, self.flowContext.setupFlow?.generation == generation,
                  presenter.viewIfLoaded?.window === window, window.windowScene === scene,
                  presenter.presentedViewController == nil,
                  !presenter.isBeingPresented, !presenter.isBeingDismissed,
                  self.lifecycleGate.ticketIfActive() != nil, self.accountDisplayIsSafe else {
              throw IOSVaultFailure.inactive
            }
            guard controller.isCurrent else { throw IOSVaultFailure.cancelled }
          },
          workExecutor: { ticket, kind, rev, input, done in
            committer.executeRustSetupWork(ticket: ticket, revision: rev, work: kind, input: input, completion: done)
          },
          cancel: { controller.close() })
        owner.requireRootDrain()
        owner.blockStorage = { [weak self] in
          root.block()
          self?.storageGate.block()
          self?.flowContext.recoveryAdmission.latchFault()
        }
        owner.endDisplay = { [weak self] reason, complete in
          guard let self else { complete(false); return }
          guard let borrow = self.flowContext.wordDisplayBorrow, borrow.request.id == request.id,
                borrow.request.generation == generation else {
            complete(!self.flowContext.wordDisplayCleanupFault)
            return
          }
          borrow.end(reason, complete: complete)
        }
        accepted = owner
        registeredSetup = owner
        controller.configurePublicBackup(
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
        let begun = owner.begin(facts: initialFacts)
        if begun.status != 0 || begun.reply != 0 {
          controller.close()
          let code: String
          switch begun.ownerReply(storage: VAULT_SETUP_OUTCOME_STORAGE) {
          case VAULT_SETUP_OUTCOME_BUSY: code = "vault_busy"
          case VAULT_SETUP_OUTCOME_INACTIVE: code = "vault_inactive"
          case VAULT_SETUP_OUTCOME_UNAVAILABLE: code = "vault_unavailable"
          case VAULT_SETUP_OUTCOME_CANCELLED: code = "vault_cancelled"
          case VAULT_SETUP_OUTCOME_EXPIRED: code = "vault_expired"
          case VAULT_SETUP_OUTCOME_DENIED: code = "vault_denied"
          case VAULT_SETUP_OUTCOME_SCREEN_CAPTURE: code = "vault_screen_capture_active"
          case VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE: code = "vault_recovery_screenshot_exposure"
          default: code = "vault_storage"
          }
          result(Self.flutterError(code: code, message: "Setup did not begin."))
          return
        }
        self.flowContext.activeSetupTicket = setupWork.ticket
        self.flowContext.setupFlow = owner
        transferred = true
        // begin() published the choice before this owner was registered. Acknowledge
        // it now so a queued admission cannot answer the next credential request.
        owner.drain()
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
        guard flowContext.recoveryPresenter?.isCurrent == true else { throw IOSVaultFailure.cancelled }
        let answer = try flow.chooseQuiz(request, slot: slot)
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
        guard confirmed else { reply(request.failed("cleanupUncertain")); flow.interrupt(.storage); return }
        do { try flow.advanceDisplay(request) }
        catch {
          let failure = (error as? IOSVaultFailure) ?? .native
          reply(request.failed(IOSWordDisplayBorrow.code(failure))); flow.interrupt(failure); return
        }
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
        guard self.flowContext.recoveryPresenter?.isCurrent == true else { throw IOSVaultFailure.cancelled }
        try flow.advanceDisplay(request)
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
              !self.flowContext.recoveryAdmission.hasFault else { return .storage }
        guard self.lifecycleGate.ticketIfActive() != nil, self.flowContext.protectedDataAvailable else { return .inactive }
        guard self.accountDisplayIsSafe else { return .screenCaptureActive }
        // A pre-existing global cover needs a public frame before Ready. Do
        // not open W there and make that same Ready permanently unsafe.
        guard !self.flowContext.privacyCover.requiresCover else { return .inactive }
        if request.setup {
          guard request.round == nil ? self.flowContext.setupFlow?.matchesWords(request) == true && self.flowContext.setupFlow?.quizScopeActive != true :
            self.flowContext.setupFlow?.matchesQuiz(request) == true else { return .cancelled }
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
              guard let flow = self.flowContext.setupFlow, flow.id == request.id, flow.generation == request.generation else {
                throw IOSVaultFailure.cancelled
              }
              self.flowContext.setupFlow?.displayReadStarted(request)
              let item = vault_setup_work(flow.ticket)
              var reported = false
              defer {
                if !reported && item.status == 0 && item.work != VAULT_SETUP_WORK_NONE {
                  try? flow.completeDisplayWork(item, success: false)
                }
              }
              defer {
                if let p = item.bytes.data, item.bytes.len > 0 { _ = memset_s(p, item.bytes.len, 0, item.bytes.len) }
                vault_mobile_free(item.bytes)
              }
              guard item.status == 0 else { throw IOSVaultFailure.storage }
              if item.revision == UInt32(flow.revision), let ptr = item.bytes.data {
                let dict = try IOSRecoveryDictionary.load(vault_custody_dictionary())
                if request.round == nil && item.work == VAULT_SETUP_WORK_DRAFT_WORDS && item.bytes.len == 48 {
                  let packet = try IOSWordDisplayPacket(request: request, dictionary: dict) { pos in
                    (Int(ptr[pos * 2]) << 8) | Int(ptr[pos * 2 + 1])
                  }
                  reported = true
                  do { try flow.completeDisplayWork(item, success: true) }
                  catch { packet.close(); throw error }
                  completion(.success(packet))
                  return
                }
                if request.round != nil && item.work == VAULT_SETUP_WORK_QUIZ_CHOICES && item.bytes.len == 22 {
                  let tries = Int((flow.snapshot["triesLeft"] as? Int) ?? 3)
                  let packet = try IOSWordDisplayPacket(request: request, dictionary: dict, triesLeft: tries) { pos in
                    let off = 12 + pos * 2
                    return (Int(ptr[off]) << 8) | Int(ptr[off + 1])
                  }
                  reported = true
                  do { try flow.completeDisplayWork(item, success: true) }
                  catch { packet.close(); throw error }
                  completion(.success(packet))
                  return
                }
              }
              throw IOSVaultFailure.cancelled
            } catch {
              let failure = (error as? IOSVaultFailure) ?? .native
              completion(.failure(failure))
            }
          }
          else { completion(.failure(.cancelled)) }
        }, cleanup: { [weak self] reason, complete in
          guard let self else { complete(false); return }
          if request.setup {
            guard let flow = self.flowContext.setupFlow, flow.id == request.id, flow.generation == request.generation else {
              complete(false); return
            }
            if reason == "continued" { complete(true); return }
            if reason == "suspended" {
              flow.suspendDisplay()
              self.flowContext.recoveryPresenter?.suspendDisplay()
              complete(true)
              return
            }
            let failure = Self.wordDisplayFailure(reason)
            // The display registration settles independently of the parent receipt.
            complete(!self.flowContext.wordDisplayCleanupFault && !self.storageGate.hasCleanupFault)
            if !flow.isTerminal { flow.interrupt(failure) }
          } else { complete(false) }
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
      if (flow.isTerminal && !flow.isSettled) || (flow.quizScopeActive && flowContext.wordDisplayBorrow?.isOpen == true) {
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
              !flowContext.wordDisplayCleanupFault, flowContext.recoveryPresenter?.isCurrent == true else {
          result(Self.flutterError(code: "vault_inactive", message: "Setup display is not ready to resume.")); return
        }
        do { try flow.resumeDisplay(request) { result($0) } }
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
      do {
        try flow.proceed(request, admitted: {}) { result($0) }
      }
      catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .native,
        message: "Setup step was not admitted.")) }
    }
  }

  /// Dispatch the exact setup-family owner.
  /// Reads each active owner snapshot independently and routes every direct
  /// result through `vault.lifecycleDriver.apply(_:)`.
  func handleSetupChanged(_ owner: UInt32) {
    precondition(Thread.isMainThread)
    if owner == VAULT_DIRTY_SETUP, flowContext.activeSetupTicket != 0 {
      if let flow = flowContext.setupFlow {
        flow.drain()
      } else {
        let s = vault_setup_snapshot(flowContext.activeSetupTicket)
        guard s.ticket == flowContext.activeSetupTicket else { storageGate.block(); return }
        if s.retry_delay_ms == 0 && s.action != 0 {
          RustOwnerRelay(.setup).apply(vault_setup_ack(s.ticket, s.revision),
            block: storageGate.block) { vault.lifecycleDriver.apply($0) }
        }
      }
    }
    if owner == VAULT_DIRTY_PASSPHRASE_ACCOUNT, flowContext.activePassphraseAccountTicket != 0 {
      if let owner = flowContext.passphraseAccountInput {
        owner.drain()
      } else {
        let e = vault_passphrase_account_snapshot(flowContext.activePassphraseAccountTicket)
        guard e.ticket == flowContext.activePassphraseAccountTicket else { storageGate.block(); return }
        if e.retry_delay_ms == 0 && e.action != 0 {
          RustOwnerRelay(.passphraseAccount).apply(vault_passphrase_account_ack(e.ticket, e.revision, IOSMonotonicClock.milliseconds()),
            block: storageGate.block) { vault.lifecycleDriver.apply($0) }
        }
      }
    }
    if owner == VAULT_DIRTY_ADDITION { drainAdditionSnapshot() }
  }

  @discardableResult
  private func applyAddition(_ result: VaultLifecycleResult) -> Bool {
    RustOwnerRelay(.addition).apply(result, block: storageGate.block) { vault.lifecycleDriver.apply($0) }
  }

  private func failAddition() {
    storageGate.block()
    flowContext.activeAdditionTicket = 0
    let reply = flowContext.additionReply
    flowContext.additionReply = nil
    flowContext.additionUse?.close(); flowContext.additionUse = nil
    flowContext.additionRoot?.close(); flowContext.additionRoot = nil
    deliverAdditionOutcome(VAULT_ADDITION_OUTCOME_STORAGE, to: reply)
  }

  private func drainAdditionSnapshot() {
    let ticket = flowContext.activeAdditionTicket
    guard ticket != 0, !flowContext.additionWorking else { return }
    let snap = vault_addition_snapshot(ticket)
    guard snap.ticket == ticket else { failAddition(); return }
    guard snap.retry_delay_ms == 0 else { return }
    switch snap.action {
    case VAULT_ADDITION_ACTION_CHECK_CAPACITY, VAULT_ADDITION_ACTION_TRANSFER, VAULT_ADDITION_ACTION_LOCK:
      let isTransfer = snap.action == VAULT_ADDITION_ACTION_TRANSFER
      if isTransfer {
        flowContext.publishMultiWalletRetirement(publicFramePainted: (snap.flags & VAULT_ADDITION_FLAG_PAINTED) != 0)
      }
      flowContext.additionWorking = true
      rustQueue.async {
        #if DEBUG
        if isTransfer { self.testBeforeWalletAdditionTransfer?() }
        #endif
        let res = vault_addition_step(ticket, snap.revision, IOSMonotonicClock.milliseconds())
        DispatchQueue.main.async {
          let ok = self.applyAddition(res)
          self.flowContext.additionWorking = false
          guard self.flowContext.activeAdditionTicket == ticket else { return }
          if !ok && vault_addition_snapshot(ticket).action != VAULT_ADDITION_ACTION_RETIRE {
            self.failAddition()
          } else { self.drainAdditionSnapshot() }
        }
      }
    case VAULT_ADDITION_ACTION_RETIRE:
      let outcome = snap.outcome, uncertain = outcome == VAULT_ADDITION_OUTCOME_STORAGE || outcome == VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN
      let reply = flowContext.additionReply; flowContext.additionReply = nil; flowContext.activeAdditionTicket = 0
      let use = flowContext.additionUse; flowContext.additionUse = nil
      let root = flowContext.additionRoot; flowContext.additionRoot = nil
      if uncertain { root?.block() }
      let now = IOSMonotonicClock.milliseconds()
      let cleaned = applyAddition(vault_addition_effects_done(ticket, snap.revision, uncertain ? UInt32(VAULT_FACT_CLEANUP_FAULT) : 0, now))
      let acknowledged = applyAddition(vault_addition_ack(ticket, snap.revision, now))
      use?.close(); root?.close()
      deliverAdditionOutcome(cleaned && acknowledged && !storageGate.hasCleanupFault ? outcome : VAULT_ADDITION_OUTCOME_STORAGE, to: reply)
    default: break
    }
  }

  private func deliverAdditionOutcome(_ outcome: UInt32, to result: FlutterResult?) {
    guard let result else { return }
    switch outcome {
    case VAULT_ADDITION_OUTCOME_LOCKED:
      flowContext.recordPrivacyInventory(.occupied, settle: true)
      result(["version": 1, "status": "locked"])
    case VAULT_ADDITION_OUTCOME_FULL:
      flowContext.recordPrivacyInventory(.occupied)
      result(["version": 1, "status": "full"])
    case VAULT_ADDITION_OUTCOME_CANCELLED, VAULT_ADDITION_OUTCOME_STALE: result(Self.flutterError(code: "vault_cancelled", message: "Wallet lock was cancelled."))
    case VAULT_ADDITION_OUTCOME_BUSY: result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now."))
    case VAULT_ADDITION_OUTCOME_INACTIVE: result(Self.flutterError(code: "vault_inactive", message: "Recovery was interrupted."))
    default: flowContext.privacyCover.require(republish: true); result(Self.flutterError(code: "vault_storage", message: "Wallet lock did not complete."))
    }
  }

  func handleWalletAddition(_: SetupCall, _ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let painted = IOSPresentationRequest.lockWallet(call.arguments) else {
      result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet lock request.")); return
    }
    guard !refuses(VAULT_ADMIT_START, result, "Wallet lock is unavailable now.") else { return }
    guard lifecycleGate.ticketIfActive() != nil,
          !flowContext.rustCredentialRelay.hasActiveFlow,
          flowContext.activeAdditionTicket == 0 else {
      result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
    }
    let facts = cameraAdmissionFacts()
    let root: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      root = try storageGate.reserveOwner()
      do { use = try root.acquireUse() } catch { root.close(); throw error }
    } catch {
      result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "Wallet lock is unavailable now.")); return
    }
    guard flowContext.bindWalletWork(root), let ticket = root.privateWork?.ticket else {
      use.close(); root.close()
      result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
    }
    flowContext.activeAdditionTicket = ticket
    flowContext.additionReply = result
    flowContext.additionRoot = root
    flowContext.additionUse = use
    let begun = vault_addition_begin(ticket, painted ? 1 : 0, IOSMonotonicClock.milliseconds(), facts)
    let outcome = begun.ownerReply(storage: VAULT_ADDITION_OUTCOME_STORAGE)
    if outcome == VAULT_ADDITION_OUTCOME_STORAGE || outcome == VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN {
      root.block()
    }
    vault.lifecycleDriver.apply(begun)
    if outcome != 0 {
      flowContext.activeAdditionTicket = 0
      flowContext.additionReply = nil
      flowContext.additionUse = nil
      flowContext.additionRoot = nil
      use.close(); root.close()
      deliverAdditionOutcome(outcome, to: result)
      return
    }
    drainAdditionSnapshot()
  }
}

/// Main-thread admission. Cancellation can erase queued input without waiting
/// for the Rust queue or racing an active synchronous borrow.
final class IOSRecoveryCheckSlot {
  private var active: Work?

  func begin(_ bytes: IOSWalletBytes) -> Work? {
    guard active == nil else { return nil }
    let work = Work(bytes)
    active = work
    return work
  }

  func cancel() { active?.cancel() }

  func finish(_ work: Work) -> Bool {
    guard active === work else { return false }
    active = nil
    let current = !work.cancelled
    work.cancel()
    return current
  }

  final class Work {
    private let lock = NSLock()
    private var input: IOSWalletBytes?
    private(set) var cancelled = false

    fileprivate init(_ bytes: IOSWalletBytes) { input = bytes }

    private func take() -> IOSWalletBytes? {
      lock.lock()
      defer { input = nil; lock.unlock() }
      return input
    }

    fileprivate func cancel() {
      cancelled = true
      take()?.erase()
    }

    func verify(_ check: (IOSWalletBytes) -> VaultRecoveryCheckResult?) -> VaultRecoveryCheckResult? {
      guard let bytes = take() else { return nil }
      defer { bytes.erase() }
      return check(bytes)
    }
  }
}
