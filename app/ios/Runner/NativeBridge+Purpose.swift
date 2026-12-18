import AVFoundation
import Flutter
import Foundation
import UIKit

extension NativeBridge {
  struct PurposeAccess { fileprivate init() {} }
  private var routing: PurposeContext { purposeContext(PurposeAccess()) }

  func cancelDisplayedAccount(_: PurposeCall, id: String) {
    handlePurpose(FlutterMethodCall(methodName: "cancelAccountReveal", arguments: ["version": 1, "id": id])) { _ in }
  }

  private static let credentialStartMethods: Set<String> = [
    "vaultInspect", "configureVaultBiometrics", "configureVaultSigningSettings",
    "launchVaultPasscodeChange", "launchVaultRetirement", "launchPhraseView",
    "revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount",
    "finishSharedSpend", "continueSetupFlow", "networkSwitch",
  ]
  /// Account QR with or without Quantum-Safe keys, My address and its
  /// Quantum-Safe view share one private display owner.
  private static let accountRevealMethods: Set<String> = [
    "revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount",
  ]

  func handle(_: PurposeCall, _ incoming: FlutterMethodCall, result: @escaping FlutterResult) {
    guard !routing.sessionDeliveryFailed else {
      result(Self.flutterError(code: "vault_storage", message: "Session state is unavailable.")); return
    }
    let expectedMessenger = routing.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
    // Report native cleanup uncertainty before any protected admission. Public
    // methods are still classified independently by the Rust context checker.
    if routing.sessionNativeCleanupFault { _ = routing.sessionSnapshot.fields(nativeFault: true) }
    let decision: IOSSessionSnapshot.Decision
    switch routing.sessionSnapshot.contextCheck(stage: 1, method: incoming.method, arguments: incoming.arguments) {
    case .success(let accepted): decision = accepted
    case .failure(let failure):
      if case .storage = failure { routing.sessionDeliveryDidFail() }
      result(routing.contextError(failure, completion: false)); return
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
        guard self.routing.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == expectedMessenger else {
          reply(Self.flutterError(code: "vault_inactive", message: "The host engine changed.")); return
        }
        if value is FlutterError || value as AnyObject === FlutterMethodNotImplemented as AnyObject { reply(value); return }
        if self.routing.sessionNativeCleanupFault { _ = self.routing.sessionSnapshot.fields(nativeFault: true) }
        switch self.routing.sessionSnapshot.contextCheck(stage: 2, method: incoming.method,
          arguments: incoming.arguments, reply: value) {
        case .failure(let failure):
          if case .storage = failure { self.routing.sessionDeliveryDidFail() }
          reply(self.routing.contextError(failure, completion: true))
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
    let engine = routing.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
    let root = routing.recoveryPresentationSource()
    let window = root?.viewIfLoaded?.window
    let current = { [weak self, weak root, weak window] in
      guard let self, let root, let window,
            let messenger = self.routing.credentialMessenger else { return false }
      return ObjectIdentifier(messenger as AnyObject) == engine &&
        self.routing.recoveryPresentationSource() === root && root.viewIfLoaded?.window === window
    }
    guard routing.credentialOperations.operationID == nil else {
      if method == "finishSharedSpend", let parentID {
        result(Self.sharedSpendError(id: parentID, failure: .busy))
      } else { result(Self.flutterError(code: "vault_busy", message: "Credential work is already active.")) }
      return
    }
    // Rust refuses new credential tickets under cover. Preserve the exact
    // review before attempting to register a child that would report busy.
    if method == "finishSharedSpend", !lifecycleGate.foregroundActive,
       let request = IOSSigningRoundRequest.finish(arguments),
       signingRounds.retainsReview(id: request.id, reviewId: request.reviewId, binding: request.binding) {
      observeContext(result)(Self.sharedSpendError(id: request.id, failure: .inactive))
      return
    }
    // The setup parent is retained behind transient cover. Report the refused
    // start as inactive, not busy, so Flutter pauses instead of cancelling.
    if method == "continueSetupFlow", !lifecycleGate.foregroundActive,
       let flow = routing.setupFlow, flow.id == parentID, !flow.isTerminal {
      result(IOSCredentialOperationOwner.failure(operation, "inactive"))
      return
    }
    guard routing.credentialOperations.begin(id: operation, current: current, cancel: { [weak self] allowRewind, reason in
      guard let self, self.routing.credentialOperations.operationID == operation else { return false }
      return self.cancelCredentialOperation(method: method, parentID: parentID, allowRewind: allowRewind, reason: reason)
    }, reply: result) else { return }
    let purposeResult: FlutterResult = { [weak self] value in
      guard let self else { return }
      if Self.accountRevealMethods.contains(method),
         let payload = value as? [String: Any], let id = payload["id"] as? String {
        guard current(), !self.routing.credentialOperations.isRevoked, let session = try? self.routing.multiWallet.selectionSession(),
              self.routing.accountDisplayId == id else {
          self.handlePurpose(FlutterMethodCall(methodName: "cancelAccountReveal", arguments: ["version": 1, "id": id])) { closed in
            let failure = closed is FlutterError ? closed : Self.flutterError(
              code: "vault_cancelled", message: "Account reveal was interrupted.")
            self.routing.credentialOperations.complete(id: operation, value: failure)
            self.routing.privacyCover.observeOperationSettlement()
          }
          return
        }
        self.routing.accountRevealObservation = (id, payload, { [weak self] in
          current() && (try? self?.routing.multiWallet.selectionSession()) == session
        })
        self.routing.credentialOperations.complete(id: operation, value: nil)
      } else {
        let payload = value as? [String: Any]
        let rewound = method == "continueSetupFlow" && self.routing.credentialOperations.isRevoked &&
          (payload?["status"] as? String == "rewound" || payload?["phase"] as? String == "lockChoice")
        self.routing.credentialOperations.complete(id: operation, value: value, cancelledChild: rewound)
      }
      self.routing.privacyCover.observeOperationSettlement()
    }
    handlePurpose(FlutterMethodCall(methodName: method, arguments: arguments), result: observeContext(purposeResult))
  }

  private func cancelCredentialOperation(method: String, parentID: String?, allowRewind: Bool, reason: String?) -> Bool {
    if allowRewind, reason == nil {
      if method == "launchVaultPasscodeChange", routing.walletPasscodeChangeRequestId == parentID,
         routing.walletPasscodeChange?.rewindConfirmation() == true,
         let operation = routing.credentialOperations.operationID, let parentID {
        routing.walletPasscodeChangeReply = nil
        routing.credentialOperations.complete(id: operation,
          value: ["version": 1, "id": parentID, "status": "rewound"], cancelledChild: true)
        return true
      }
      if method == "continueSetupFlow", let flow = routing.setupFlow, flow.id == parentID,
         flow.canRewindCredentialChild, let recovery = routing.recoveryPresenter {
        if routing.credentialPrompt?.purpose == .confirm, recovery.rewindCredentialConfirmation() {
          flow.completeCredentialRewind()
          return true
        }
        if routing.credentialPrompt?.purpose == .set, recovery.returnCredentialChildToChoice() { return true }
      }
    }
    switch method {
    case "vaultInspect": routing.walletAttempt?.cancel()
    case "launchVaultPasscodeChange":
      if routing.walletPasscodeChangeRequestId == parentID {
        if reason == "expired", routing.walletPasscodeChange?.grantExpired == true {
          routing.walletPasscodeChange?.expireAtDeadline()
        }
        else { routing.walletPasscodeChange?.cancel() }
      }
    case "launchVaultRetirement":
      if routing.walletAttemptRequestId == parentID { routing.walletAttempt?.cancel() }
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      routing.walletAttempt?.cancel(); routing.biometricSettings?.revoke()
    case "networkSwitch":
      routing.selectedAuthorizationPresenter.cancel()
    case "continueSetupFlow":
      let failure: IOSVaultFailure
      switch reason {
      case "capture": failure = .screenCaptureActive
      case "screenshot": failure = .screenshotTaken
      case "expired": failure = .expired
      case nil: failure = .cancelled
      default: failure = .recoveryInterrupted
      }
      routing.setupFlow?.interrupt(failure)
    case "launchPhraseView":
      if let parentID {
        if let phrase = routing.phrasePresenter, phrase.id == parentID {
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
      if reason != "expired" && (!allowRewind || reason != nil) { signingRounds.interrupt() }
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
    let result = routing.securityLogObserver.wrap(call, original: originalResult)
    if routing.securityLogObserver.handle(call, result: result) { return }

    if call.method == "autoLockRead" || call.method == "autoLockSet" {
      let requested = call.method == "autoLockSet" ? IOSPresentationRequest.autoLockSet(call.arguments) : nil
      guard call.method == "autoLockRead" ? IOSPresentationRequest.read(call.arguments) : requested != nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid auto-lock request.")); return
      }
      do {
        if let requested { try routing.writeAutoLockDelay(requested) }
        result(["version": 1, "delaySeconds": try routing.readAutoLockDelay()])
      } catch {
        routing.autoLock.lockImmediately()
        result(Self.flutterError(code: "auto_lock_unavailable", message: "Auto-lock setting is unavailable."))
      }
      return
    }

    if call.method == "startConnectionPath" || call.method == "stopConnectionPath" {
      guard let request = IOSConnectionPathRequest.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid connection path request.")); return
      }
      if call.method == "startConnectionPath" {
        routing.connectionPath.start(request) { result($0) }
      } else {
        routing.connectionPath.stop(request)
        result(nil)
      }
      return
    }
    routing.bootstrapExperimentalSettings()
    if IOSApplicationSettingsLauncher.route(call, open: { url, completion in
      UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }, result: result) { return }
    if let method = IOSWalletPresentationMethod(rawValue: call.method) {
      method.handle(
        call.arguments, store: routing.multiWallet, active: { self.lifecycleGate.ticketIfActive() != nil },
        context: routing.avatarContext, update: routing.updateSelectedWalletPresentation, result: result)
      return
    }
    switch call.method {
    case "readScreenLockAdvice":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid connection settings request.")); return
      }
      result(IOSScreenLockAdvice.read())
    case "oneTimeAddressVerificationRead":
      guard let setting = routing.experimentalSetting(call.method), IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid experimental setting read.")); return
      }
      result(Self.experimentalResponse(rustAdmission.withPolicyBarrier { setting.read() }, setting.preference))
    case "oneTimeAddressVerificationSet":
      guard let setting = routing.experimentalSetting(call.method),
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
        call, selection: routing.multiWallet,
        available: { self.lifecycleGate.ticketIfActive() != nil && !self.custodyUnavailable },
        result: result)
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      guard let change = IOSWalletSettingsChange(call, result: result) else { return }
      let requestedPolicy = change.policy
      guard lifecycleGate.ticketIfActive() != nil,
            routing.biometricSettings == nil,
            !custodyUnavailable, routing.walletAttempt == nil, routing.walletPasscodeChange == nil,
            let presenter = routing.recoveryPresentationSource(),
            presenter.viewIfLoaded?.window != nil,
            presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Biometric settings are unavailable now.")); return
      }
      guard let admission = change.prepare(
        gate: storageGate, selection: routing.multiWallet, bind: { self.bindWalletWork(self.routing.sessionCall, $0) },
        admitted: { self.routing.credentialOperations.didAdmitSecurityOwner() }, result: result
      ) else { return }
      let identity = admission.identity
      let selectedSession = admission.session
      let authorizationLifetime = admission.lifetime
      let mutation = selectedAuthorizationMutationTicket()
      let backgroundEpoch = routing.credentialBackgroundEpoch
      let provider = routing.biometricSettingsProvider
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
            self.routing.multiWalletMutationLock.lock()
            let sameEpoch = self.routing.credentialBackgroundEpoch == backgroundEpoch
            self.routing.multiWalletMutationLock.unlock()
            return sameEpoch && self.selectedAuthorizationIsCurrent(mutation, selectedSession: selectedSession) &&
              (try? self.routing.multiWallet.selectedCredentialIdentity()) == identity
          },
          foregroundAdmission: { [weak self] in self?.lifecycleGate.ticketIfActive() != nil },
          signingPolicyUpdate: policyUpdate,
          authorization: authorization,
          releaseAuthorization: { [multiWallet = self.routing.multiWallet] in try multiWallet.releasePending($0) },
          presentCredential: { [weak self, weak presenter] prompt, current in
            guard let self, let presenter else { throw IOSVaultFailure.cancelled }
            try self.requestCredential(prompt, from: presenter, current: current)
          },
          fallbackAttempt: requestedPolicy == nil ? { [multiWallet = self.routing.multiWallet] pin, current in
            try multiWallet.authorizeBiometricRemoval(pin: pin, identity: identity,
              selectedSession: selectedSession, current: { settingsUse.isCurrent && current() })
          } : nil)
        self.routing.biometricSettings = operation
        operation.start { [weak self, weak operation] configured in
          guard let self else {
            result(Self.biometricSettingsResponse(.failure(.storage))); return
          }
          if self.routing.biometricSettings === operation { self.routing.biometricSettings = nil }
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
          routing.sessionCall,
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
          if self.routing.credentialOperations.isRevoked || self.routing.credentialBackgroundEpoch != backgroundEpoch {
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
        guard let flow = routing.walletAttempt, case .delete? = routing.walletAttemptKind,
              routing.walletAttemptRequestId == id else {
          result(["version": 1, "id": id, "status": "absent"])
          return
        }
        flow.cancelReporting { outcome in
          switch outcome {
          case .success(let attempt) where attempt.outcome == .ok:
            self.routing.qrPresentation?.revokeAll()
            self.routing.responseDisplayId = nil
            self.routing.accountDisplayId = nil
          self.routing.accountRevealObservation = nil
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
            !routing.recoveryAdmission.hasFault, !routing.phraseAdmission.hasFault, !routing.passphraseAdmission.hasFault,
            !custodyUnavailable, !cameraAdmissions.hasOwner,
            let presenter = routing.recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet removal is unavailable now.")); return
      }
      beginWalletAttempt(
        routing.sessionCall,
        kind: .delete, purpose: .delete, requestId: id,
        from: presenter
      ) { outcome, _, _ in
        switch outcome {
        case .success(let attempt) where attempt.outcome == .ok:
          self.routing.qrPresentation?.revokeAll()
          self.routing.responseDisplayId = nil
          self.routing.accountDisplayId = nil
          self.routing.accountRevealObservation = nil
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
        guard let flow = routing.walletPasscodeChange,
              routing.walletPasscodeChangeRequestId == id else {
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
            !addressScans.hasCleanupFault, !routing.recoveryAdmission.hasFault,
            !routing.phraseAdmission.hasFault, !routing.passphraseAdmission.hasFault,
            !custodyUnavailable, !cameraAdmissions.hasOwner,
            let presenter = routing.recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_busy", message: "Passcode change is unavailable now.")); return
      }
      beginWalletPasscodeChange(routing.sessionCall, requestId: id, from: presenter) { outcome in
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
      lockVaultWallet(routing.sessionCall, publicFramePainted: painted, result: result)
    case "readAccountReveal":
      guard let id = IOSAccountReveal.parse(call.arguments),
            let observation = routing.accountRevealObservation, observation.id == id,
            observation.current(), routing.accountDisplayId == id, accountDisplayIsSafe,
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
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault, !routing.recoveryAdmission.hasFault, !routing.phraseAdmission.hasFault, !routing.passphraseAdmission.hasFault else {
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
      if routing.accountDisplayId == id {
        _ = routing.qrPresentation?.end(id: id)
        let root = routing.accountStorageOwner
        routing.accountDisplayId = nil
        routing.accountRevealObservation = nil
        NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
        if routing.accountStorageOwner === root { routing.accountStorageOwner = nil }
        root?.close()
        result(["version": 1, "status": "closed"])
        return
      }
      if routing.accountRevealId == id { beginAccountCleanup(routing.sessionCall, id) }
      let root = routing.accountStorageOwner
      if routing.accountCleanup.join(id, completion: { cleanup in
        if !self.hasAccountReveal { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
        if case .failure = cleanup { root?.block() }
        if self.routing.accountStorageOwner === root { self.routing.accountStorageOwner = nil }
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
      guard routing.extraWordInput?.hasWork != true else {
        result(Self.flutterError(code: "vault_busy", message: "Passphrase entry is still open.")); return
      }
      // Closing replaces the selected wallet, so like every other selection
      // change it needs the single storage root and cannot run beneath an open
      // signing round, scan or reveal. An extra-word open still in progress
      // already owns that root; the close retires that exact operation.
      var root: IOSVaultStorageGate.Owner?
      if !vault.passphraseOpenInProgress {
        let reserved: IOSVaultStorageGate.Owner
        do { reserved = try storageGate.reserveOwner() }
        catch {
          result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage, message: "Vault did not close.")); return
        }
        guard bindWalletWork(routing.sessionCall, reserved) else {
          reserved.close()
          result(Self.flutterError(code: "vault_busy", message: "Vault did not close.")); return
        }
        root = reserved
      }
      vault.closePassphraseContext { completion in
        root?.close()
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
      guard !routing.completedPhraseParents.contains(id) else {
        result(Self.flutterError(code: "vault_cancelled", message: "Phrase viewing already ended.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Phrase viewing is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault,
            !routing.recoveryAdmission.hasFault, !routing.phraseAdmission.hasFault, !routing.passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Phrase viewing is unavailable now.")); return
      }
      guard accountDisplayIsSafe, let presenter = routing.recoveryPresentationSource(), presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed, !presenter.isBeingPresented, presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private display is unavailable now.")); return
      }
      let root: IOSVaultStorageGate.Owner
      do { root = try storageGate.reserveOwner() }
      catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "Phrase viewing is unavailable now.")); return }
      if let failure = routing.phraseAdmission.reserve() {
        root.close()
        result(Self.flutterError(failure: failure, message: "Phrase viewing is unavailable now.")); return
      }
      routing.credentialOperations.didAdmitSecurityOwner()
      guard routing.credentialMessenger != nil, let credentialID = routing.credentialOperations.operationID else {
        root.close(); routing.phraseAdmission.finish(.failure(.cancelled))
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
        if self.routing.phrasePresenter === presented { self.routing.phrasePresenter = nil; self.routing.phraseAuthorizationReady = nil }
        self.routing.phraseAdmission.finish(completion)
        if self.routing.wordDisplayBorrow?.request.id == id {
          let cause: String
          switch completion {
          case .success: cause = "closed"
          case .failure(let failure): cause = IOSWordDisplayBorrow.reason(failure)
          }
          self.routing.wordDisplayBorrow?.end(cause)
        }
        self.routing.privacyCover.observeOperationSettlement()
        self.routing.appendCompletedPhrase(id)
        if !authenticated {
          if case .failure(let failure) = completion {
            result(Self.flutterError(failure: failure, message: "Phrase authorization did not complete."))
          } else { result(["version": 1, "id": id, "status": "cancelled"]) }
        }
      }
      presented = owner
      rustAdmission.transition { routing.phrasePresenter = owner }
      guard routing.privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
        protect: { [weak self] in self?.routing.recoveryAdmission.latchFault(); self?.routing.privacyCover.require() },
        retire: { [weak owner] _ in owner?.interrupt() }) != nil else {
        owner.interrupt(.busy); return
      }
      owner.prepare { [weak self, weak owner] in
        guard let self, let owner, !authenticated, self.routing.phrasePresenter === owner,
              self.routing.credentialOperations.operationID == credentialID,
              !self.routing.credentialOperations.isRevoked else { owner?.close(); return }
        // Keep the original bounded grant while the existing global public
        // frame becomes safe. No W borrow or new acknowledgement is introduced.
        self.routing.phraseAuthorizationReady = { [weak self, weak owner] in
          guard let self, let owner, !authenticated, self.routing.phrasePresenter === owner,
                self.routing.credentialOperations.operationID == credentialID,
                !self.routing.credentialOperations.isRevoked,
                self.vault.phrasePresentationIsCurrent(id: id),
                self.lifecycleGate.ticketIfActive() != nil,
                !self.routing.privacyCover.requiresCover else { return }
          self.routing.phraseAuthorizationReady = nil
          guard root.privateWork?.phase(.privateContent) == true else { return }
          authenticated = true
          result(["version": 1, "id": id, "status": "readAuthorized"])
        }
        self.routing.phraseAuthorizationReady?()
      }
    case "cancelPhraseView":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid phrase viewing cancellation.")); return
      }
      guard let presenter = routing.phrasePresenter, presenter.id == id else {
        if routing.phraseAdmission.hasFault || vault.hasCleanupFault {
          result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        } else { result(["version": 1, "id": id, "status": "absent"]) }
        return
      }
      if routing.wordDisplayBorrow?.request.id == id { routing.wordDisplayBorrow?.cancel() }
      presenter.close { cleanup in
        switch cleanup {
        case .success: result(["version": 1, "id": id, "status": "closed"])
        case .failure: result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        }
      }
    case "beginSetupFlow", "continueSetupFlow", "readSetupFlow", "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination":
      handleSetupFlow(routing.setupCall, call, result: result)
    case "beginWalletAddition":
      handleWalletAddition(routing.setupCall, call, result: result)
    case "beginQrPresentation":
      guard let request = IOSPresentationRequest.beginQR(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR presentation request.")); return
      }
      do {
        guard let qrPresentation = routing.qrPresentation, try qrPresentation.begin(id: request.0, boostBrightness: request.1 && request.0 == self.routing.responseDisplayId && request.0 != self.routing.accountDisplayId,
          authorized: { $0 == self.routing.accountDisplayId || $0 == self.routing.responseDisplayId }) else {
          result(Self.flutterError(code: "vault_unavailable", message: "QR presentation has no current native owner.")); return
        }
        result(["version": 1, "id": request.0, "status": "active"])
      } catch { result(Self.flutterError(code: "vault_inactive", message: "QR presentation is unavailable now.")) }
    case "endQrPresentation":
      guard let id = IOSPresentationRequest.endQR(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR presentation closure.")); return
      }
      let ended = routing.qrPresentation?.end(id: id) == true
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
            self.routing.responseDisplayId == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Finish the current step before switching networks.")); return
      }
      let backgroundEpoch = routing.credentialBackgroundEpoch
      let mutation: UInt64
      routing.multiWalletMutationLock.lock(); mutation = routing.multiWalletMutationEpoch
      routing.multiWalletMutationLock.unlock()
      let current = { [weak self] in
        // An admitted Face ID / Touch ID check may make the scene inactive.
        // Actual background, Lock and capture still revoke the credential owner.
        guard let self, !self.routing.credentialOperations.isRevoked else { return false }
        self.routing.multiWalletMutationLock.lock(); defer { self.routing.multiWalletMutationLock.unlock() }
        return self.routing.multiWalletMutationEpoch == mutation && self.routing.credentialBackgroundEpoch == backgroundEpoch
      }
      do {
        guard current(), try routing.multiWallet.selectionSession() == expectedSession else {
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
      let observation = routing.inspectVaultObservation()
      if observation.state != .locked {
        storageObservation.close()
        result(["version": 2, "status": "observed", "inventory": observation.wire])
        return
      }
      let selectedReadiness = routing.selectedWalletReadiness()
      if case .ready = selectedReadiness {
        storageObservation.close()
        result(["version": 2, "status": "opened", "inventory": observation.wire])
        return
      }
      storageObservation.close()
      if case .selectedWithoutViewing = selectedReadiness {
        do { try routing.lockMultiWalletForRecoveryEntry() }
        catch {
          let failure = (error as? IOSVaultFailure) ?? .storage
          diagnostics.fail(failure.diagnosticReason)
          result(Self.flutterError(failure: failure,
            message: "Vault selection cleanup did not complete.", diagnostic: diagnostics.wire))
          return
        }
      }
      guard let presenter = routing.recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_inactive", message: "Vault unlock presentation is unavailable.")); return
      }
      beginWalletAttempt(routing.sessionCall, kind: .unlock, purpose: .unlock, from: presenter) { outcome, _, _ in
        switch outcome {
        case .success(let attempt) where attempt.outcome == .ok:
          let opened = self.routing.inspectVaultObservation()
          guard opened.state == .locked,
                case .ready = self.routing.selectedWalletReadiness() else {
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
      switch routing.vaultObservationAvailability {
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
          ? self.routing.inspectVaultObservation() : IOSVaultInventoryObservation(.unavailable)
        DispatchQueue.main.async {
          defer { observation.close() }
          let availability = self.routing.vaultObservationAvailability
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
      switch routing.vaultObservationAvailability {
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
        let capacity = Result { try self.routing.multiWallet.capacityReached() }
        DispatchQueue.main.async {
          defer { observation.close() }
          let availability = self.routing.vaultObservationAvailability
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
      guard !routing.nativeReset.hasOwner, !hasPrivatePresentation, !cameraAdmissions.hasOwner,
            !cameraPermission.isPending, !storageGate.removalPending else {
        result(Self.flutterError(code: "session_pending", message: "A native custody operation is pending.")); return
      }
      if custodyUnavailable {
        routing.recoveryPresenter?.close()
        vault.cancel { cleanup in
          guard self.lifecycleGate.isCurrent(ticket) else { result(Self.inactiveFlutterError()); return }
          guard case .success = cleanup, !self.routing.recoveryAdmission.hasFault,
                !self.routing.phraseAdmission.hasFault, !self.routing.passphraseAdmission.hasFault else {
            result(Self.flutterError(code: "native_failure", message: "Native custody cleanup could not be confirmed."))
            return
          }
          result(FlutterStandardTypedData(bytes: Data(#"{"ok":true}"#.utf8)))
        }
        return
      }
      routing.dispatchNativeReset(payload.data, ticket: ticket, result: result)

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
        if let testCapabilities = self.routing.testCapabilities {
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
    routing.credentialOperations.didAdmitSecurityOwner()
    routing.accountStorageOwner = root
    routing.accountRevealId = id
    func failed(_ failure: IOSVaultFailure) {
      if routing.accountRevealId == id { routing.accountRevealId = nil }
      if failure == .storage { root.block() }
      result(Self.flutterError(failure: failure, message: "Account reveal did not complete."))
      if !hasAccountReveal {
        if routing.accountStorageOwner === root { routing.accountStorageOwner = nil }
        root.close()
      }
    }
    guard routing.privateWorkEffects.bind(VAULT_WORK_CREDENTIAL, root: root,
      protect: { [weak self] in self?.routing.recoveryAdmission.latchFault(); self?.routing.privacyCover.require() },
      retire: { [weak self, weak root] _ in
        guard let self, self.routing.accountStorageOwner === root else { return }
        self.revokeAccountDisplay(cancelPending: true)
      }) != nil else { failed(.busy); return }
    cameraAdmissions.invalidate()?()
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return root.isCurrent
    }
    guard cleared else { routing.recoveryAdmission.latchFault(); failed(.storage); return }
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
      guard self.routing.accountRevealId == id, root.privateWork?.phase(.privateContent) == true else { failed(.cancelled); return }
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
        guard self.routing.accountRevealId == id, self.lifecycleGate.ticketIfActive() != nil else { failed(.cancelled); return }
        guard self.accountDisplayIsSafe else { failed(.unavailable); return }
        self.routing.accountRevealId = nil
        self.routing.accountDisplayId = id
        result(["version": 1, "id": id, "display": FlutterStandardTypedData(bytes: display)])
      }
    } }
  }

  private func networkStateResponse() -> [String: Any] {
    let value = vault_network_state()
    return ["version": 1, "network": Int(value.network), "epoch": value.epoch]
  }
}
