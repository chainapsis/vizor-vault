import AVFoundation
import Flutter
import Foundation
import UIKit

extension NativeBridge {
  struct PurposeAccess { fileprivate init() {} }
  private var routing: PurposeContext { purposeContext(PurposeAccess()) }

  #if DEBUG
  /// Exercises the purpose switch without the outer engine-context wrapper.
  func testDispatchPurpose(_ method: String, arguments: Any?, result: @escaping FlutterResult) {
    precondition(Thread.isMainThread)
    handlePurpose(FlutterMethodCall(methodName: method, arguments: arguments), result: result)
  }
  #endif

  func cancelDisplayedAccount(_: PurposeCall, id: String) {
    handlePurpose(FlutterMethodCall(methodName: "cancelAccountReveal", arguments: ["version": 1, "id": id])) { _ in }
  }

  private static let credentialStartMethods: Set<String> = [
    "vaultInspect", "configureVaultBiometrics", "configureVaultSigningSettings",
    "launchVaultPasscodeChange", "launchVaultRetirement", "launchPhraseView",
    "revealAccount", "revealReceiveAddress", "revealQuantumSafeAccount",
    "finishSharedSpend", "continueSetupFlow", "networkSwitch",
  ]
  /// Account QR with or without Quantum-Safe keys and My address share one
  /// private display owner.
  private static let accountRevealMethods: Set<String> = [
    "revealAccount", "revealReceiveAddress", "revealQuantumSafeAccount",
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
    guard !routing.rustCredentialRelay.isBusy,
          !routing.rustSettingsRelay.isBusy else {
      if method == "finishSharedSpend", let parentID {
        observeContext(result)(Self.sharedSpendError(id: parentID, failure: .busy))
      } else { result(Self.flutterError(code: "vault_busy", message: "Credential work is already active.")) }
      return
    }
    if method == "vaultInspect" {
      handleVaultInspect(operation: operation, arguments: arguments, result: observeContext(result))
      return
    }
    if method == "launchVaultRetirement" {
      handleVaultRetirement(operation: operation, arguments: arguments, result: observeContext(result))
      return
    }
    if method == "launchVaultPasscodeChange" {
      guard let id = IOSAccountReveal.parse(arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passcode change request.")); return
      }
      guard !refuses(VAULT_ADMIT_START, result, "Passcode change is unavailable now.") else { return }
      guard let credMethod = try? routing.multiWallet.selectedCredentialIdentity().method else {
        result(Self.flutterError(code: "vault_unavailable", message: "Passcode change is unavailable now.")); return
      }
      let facts = routing.admissionFacts(foreground: lifecycleGate.ticketIfActive() != nil)
      routing.rustCredentialRelay.beginPasscodeChange(
        id: operation, requestId: id, method: credMethod, facts: facts,
        observe: { self.routing.securityLogObserver.credentialCompletion(call) }, reply: observeContext(result))
      return
    }
    if method == "configureVaultBiometrics" || method == "configureVaultSigningSettings" {
      let isSigning = method == "configureVaultSigningSettings"
      let settingsOp: UInt32
      let target: UInt32
      if isSigning {
        guard let policy = IOSSigningAuthorizationPolicy.request(arguments) else {
          result(Self.flutterError(code: "invalid_argument", message: "Invalid signing setting.")); return
        }
        settingsOp = VAULT_SETTINGS_OPERATION_POLICY
        target = policy == .credentialThenBiometrics
          ? VAULT_SETTINGS_POLICY_THEN_BIOMETRICS : VAULT_SETTINGS_POLICY_CREDENTIAL
      } else {
        guard arguments == nil else {
          result(Self.flutterError(code: "invalid_argument", message: "Biometric settings take no arguments.")); return
        }
        guard let identity = try? routing.multiWallet.selectedCredentialIdentity(),
              let enabled = try? IOSVaultBiometrics.shared.isEnabled(identity) else {
          result(Self.flutterError(code: "vault_storage", message: "Biometric settings are unavailable now.")); return
        }
        settingsOp = enabled ? VAULT_SETTINGS_OPERATION_DISABLE : VAULT_SETTINGS_OPERATION_ENABLE
        target = 0
      }
      guard !refuses(VAULT_ADMIT_START, result, "Biometric settings are unavailable now.") else { return }
      guard let session = try? routing.multiWallet.selectionSession() else {
        result(Self.flutterError(code: "vault_storage", message: "The selected vault is unavailable.")); return
      }
      let sessionData = session.bytes
      let facts = routing.admissionFacts(foreground: lifecycleGate.ticketIfActive() != nil)
      routing.rustSettingsRelay.begin(
        id: operation, operation: settingsOp, target: target,
        session: sessionData, facts: facts,
        observe: { self.routing.securityLogObserver.credentialCompletion(call) }, reply: observeContext(result)
      ) { [weak self] _ in
        guard let self else { return }
        if self.requiresPrivacyCover {
          NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
        }
        self.notifyPrivacyCoverMayBeRemovedIfSafe()
      }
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
    let cancelParent: (Bool, String?) -> Bool = { [weak self] allowRewind, reason in
      guard let self, self.routing.rustCredentialRelay.pendingParentID == operation else { return false }
      return self.cancelCredentialOperation(method: method, parentID: parentID, allowRewind: allowRewind, reason: reason)
    }
    guard routing.rustCredentialRelay.beginParent(id: operation, method: method, parentID: parentID,
                                                  current: current, cancel: cancelParent, reply: result) else { return }
    let completeOp: (Any?, Bool) -> Void = { [weak self] value, cancelledChild in
      self?.routing.rustCredentialRelay.completeParent(id: operation, value: value, cancelledChild: cancelledChild)
    }
    let isOpRevoked: () -> Bool = { [weak self] in
      self?.routing.rustCredentialRelay.isParentRevoked(id: operation) ?? true
    }
    let purposeResult: FlutterResult = { [weak self] value in
      guard let self else { return }
      if Self.accountRevealMethods.contains(method),
         let payload = value as? [String: Any], let id = payload["id"] as? String {
        guard let display = payload["display"] as? IOSWalletBytes, current(), !isOpRevoked(), let session = try? self.routing.multiWallet.selectionSession(),
              self.routing.accountDisplayId == id else {
          self.handlePurpose(FlutterMethodCall(methodName: "cancelAccountReveal", arguments: ["version": 1, "id": id])) { closed in
            let failure = closed is FlutterError ? closed : Self.flutterError(
              code: "vault_cancelled", message: "Account reveal was interrupted.")
            completeOp(failure, false)
            self.routing.privacyCover.observeOperationSettlement()
          }
          return
        }
        self.routing.accountRevealObservation = (id, display, { [weak self] in
          current() && (try? self?.routing.multiWallet.selectionSession()) == session
        })
        completeOp(nil, false)
      } else {
        let payload = value as? [String: Any]
        let rewound = method == "continueSetupFlow" && isOpRevoked() &&
          (payload?["status"] as? String == "rewound" || payload?["phase"] as? String == "lockChoice")
        completeOp(value, rewound)
      }
      self.routing.privacyCover.observeOperationSettlement()
    }
    handlePurpose(FlutterMethodCall(methodName: method, arguments: arguments), result: observeContext(purposeResult))
  }

  private func cancelCredentialOperation(method: String, parentID: String?, allowRewind: Bool, reason: String?) -> Bool {
    if allowRewind, reason == nil {
      if method == "continueSetupFlow", let flow = routing.setupFlow, flow.id == parentID,
         flow.canRewindCredentialChild, let recovery = routing.recoveryPresenter {
        if routing.rustCredentialRelay.ownsPendingParent(method: "continueSetupFlow") {
          let promptPurpose = routing.rustCredentialRelay.currentPromptPurpose
          if promptPurpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM,
             recovery.rewindCredentialConfirmation() {
            flow.completeCredentialRewind()
            return true
          }
          if promptPurpose == VAULT_CREDENTIAL_PURPOSE_SET,
             recovery.returnCredentialChildToChoice() {
            return true
          }
        }
      }
    }
    switch method {
    case "vaultInspect":
      routing.rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_USER)
    case "launchVaultPasscodeChange":
      routing.rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_USER)
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      routing.rustSettingsRelay.cancel(reason: VAULT_SETTINGS_REASON_USER)
    case "networkSwitch":
      routing.rustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_USER)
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
    case "revealAccount", "revealReceiveAddress", "revealQuantumSafeAccount":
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
      let set = call.method == "autoLockSet"
      let requested = set ? IOSPresentationRequest.autoLockSet(call.arguments) : nil
      guard set ? requested != nil : IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid auto-lock request.")); return
      }
      routing.policySetting(
        VAULT_POLICY_SETTING_AUTO_LOCK, set ? VAULT_POLICY_OP_SET : VAULT_POLICY_OP_READ,
        UInt32(requested ?? 0), facts: set ? routing.policyFacts() : 0
      ) { status, delay in
        if status == VAULT_STATUS_OK {
          result(["version": 1, "delaySeconds": Int(delay)])
        } else {
          self.routing.lifecycle.lockImmediately()
          result(Self.flutterError(code: "auto_lock_unavailable", message: "Auto-lock setting is unavailable."))
        }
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
    case "oneTimeAddressVerificationRead", "oneTimeAddressVerificationSet":
      let set = call.method == "oneTimeAddressVerificationSet"
      let enabled = set ? IOSPresentationRequest.experimentalSet(call.arguments) : nil
      guard set ? enabled != nil : IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid experimental setting request.")); return
      }
      routing.policySetting(
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
        set ? VAULT_POLICY_OP_SET : VAULT_POLICY_OP_READ,
        set ? (enabled == true ? 1 : 0) : 0,
        facts: set ? routing.policyFacts() : 0
      ) { status, value in
        result(Self.experimentalResponse(status, value))
      }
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
        available: { self.admissionFailure(VAULT_ADMIT_READ) == nil },
        result: result)
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      result(Self.flutterError(code: "invalid_argument", message: "Invalid settings request."))
    case "cancelVaultRetirement":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet removal request.")); return
      }
      routing.rustCredentialRelay.cancelDelete(requestId: id, reply: result)
    case "launchVaultRetirement":
      result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet removal request."))
    case "cancelVaultPasscodeChange":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passcode change request.")); return
      }
      routing.rustCredentialRelay.cancelPasscodeChange(requestId: id, reply: result)
    case "launchVaultPasscodeChange":
      result(Self.flutterError(code: "invalid_argument", message: "Invalid passcode change request."))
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
      routing.accountRevealObservation = nil
      let copy = observation.value.transportCopy()
      observation.value.erase()
      result(["version": 1, "id": id, "display": FlutterStandardTypedData(bytes: copy)])
    case "revealAccount", "revealReceiveAddress", "revealQuantumSafeAccount":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account reveal.")); return
      }
      guard !refuses(VAULT_ADMIT_START, result, "Account reveal is unavailable now.") else { return }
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
        if routing.accountStorageOwner === root { routing.accountStorageOwner = nil }
        let settled = root?.privateWork?.end(confirmed: true) ?? true
        if !settled { root?.block() }
        root?.close()
        notifyPrivacyCoverMayBeRemovedIfSafe()
        result(["version": 1, "status": "closed"])
        return
      }
      if routing.accountRevealId == id { beginAccountCleanup(routing.sessionCall, id) }
      let root = routing.accountStorageOwner
      if routing.accountCleanup.join(id, completion: { cleanup in
        if self.routing.accountStorageOwner === root { self.routing.accountStorageOwner = nil }
        let confirmed: Bool
        switch cleanup {
        case .success: confirmed = true
        case .failure: confirmed = false
        }
        let settled = root?.privateWork?.end(confirmed: confirmed) ?? confirmed
        if !settled { root?.block() }
        root?.close()
        self.notifyPrivacyCoverMayBeRemovedIfSafe()
        if case .failure = cleanup { result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")) }
        else { result(["version": 1, "status": "closed"]) }
      }) { return }
      if !hasAccountReveal { notifyPrivacyCoverMayBeRemovedIfSafe() }
      result(["version": 1, "status": "absent"])
    case "closePassphraseWallet":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid vault closure.")); return
      }
      if let owner = routing.extraWordInput, owner.hasWork {
        owner.closeContext { reply in
          if reply["status"] as? String == "failed" {
            let code = (reply["code"] as? String) ?? "vault_storage"
            result(Self.flutterError(code: code, message: "Vault did not close."))
          } else {
            result(reply)
          }
        }
        return
      }
      guard !refuses(VAULT_ADMIT_CLOSE, result, "Vault did not close.") else { return }
      let reserved: IOSVaultStorageGate.Owner
      do { reserved = try storageGate.reserveOwner() }
      catch {
        result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage, message: "Vault did not close.")); return
      }
      guard bindWalletWork(routing.sessionCall, reserved) else {
        reserved.close()
        result(Self.flutterError(code: "vault_busy", message: "Vault did not close.")); return
      }
      let closeRes = vault.lifecycleDriver.send(VAULT_LIFECYCLE_CLOSE_HIDDEN)
      vault.lifecycleDriver.answer(closeRes) { reply in
        reserved.close()
        switch reply {
        case VAULT_LIFECYCLE_REPLY_CLOSED: result(["version": 1, "id": id, "status": "closed"])
        case VAULT_LIFECYCLE_REPLY_NOT_OPEN: result(["version": 1, "id": id, "status": "absent"])
        case VAULT_LIFECYCLE_REPLY_INTERRUPTED: result(Self.flutterError(code: "vault_cancelled", message: "Vault did not close."))
        default: result(Self.flutterError(code: "vault_storage", message: "Vault did not close."))
        }
      }
    case "launchPhraseView":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid phrase viewing request.")); return
      }
      guard !routing.completedPhraseParents.contains(id) else {
        result(Self.flutterError(code: "vault_cancelled", message: "Phrase viewing already ended.")); return
      }
      guard !refuses(VAULT_ADMIT_START, result, "Phrase viewing is unavailable now.") else { return }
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
      guard routing.credentialMessenger != nil,
            let credentialID = routing.rustCredentialRelay.pendingParentID else {
        root.close(); routing.phraseAdmission.finish(.failure(.cancelled))
        result(Self.flutterError(code: "vault_cancelled", message: "Phrase authorization is no longer current.")); return
      }
      var authenticated = false
      var phrasePublished = false
      var presented: IOSPhraseDisplayOwner!
      let securityLogTicket = routing.securityLogObserver.beginPhraseView()
      let owner = IOSPhraseDisplayOwner(id: id, coordinator: vault, storageOwner: root, published: { [weak self] in
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        if CoverageDevice.enabled { CoverageDevice.post("phrase-published") }
        #endif
        guard let self, !phrasePublished, securityLogTicket != 0 else { return }
        phrasePublished = true
        self.routing.securityLogObserver.endPhraseView(securityLogTicket)
      }) { [weak self] completion in
        guard let self else { return }
        if !phrasePublished { self.routing.securityLogObserver.cancelPhraseView(securityLogTicket) }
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
              self.routing.rustCredentialRelay.pendingParentID == credentialID,
              !self.routing.rustCredentialRelay.isParentRevoked(id: credentialID) else { owner?.close(); return }
        // Keep the original bounded grant while the existing global public
        // frame becomes safe. No W borrow or new acknowledgement is introduced.
        self.routing.phraseAuthorizationReady = { [weak self, weak owner] in
          guard let self, let owner, !authenticated, self.routing.phrasePresenter === owner,
                self.routing.rustCredentialRelay.pendingParentID == credentialID,
                !self.routing.rustCredentialRelay.isParentRevoked(id: credentialID),
                self.vault.phrasePresentationIsCurrent(id: id),
                self.lifecycleGate.ticketIfActive() != nil,
                !self.routing.privacyCover.requiresCover else { return }
          self.routing.phraseAuthorizationReady = nil
          guard root.privateWork?.phase(VAULT_WORK_PHASE_PRIVATE) == true else { return }
          authenticated = true
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          if CoverageDevice.enabled { CoverageDevice.post("phrase-authorized") }
          #endif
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
        guard let qrPresentation = routing.qrPresentation, try qrPresentation.begin(id: request.0, facts: Self.facts([
          (VAULT_QR_ACCOUNT, request.0 == routing.accountDisplayId), (VAULT_QR_RESPONSE, request.0 == routing.responseDisplayId),
          (VAULT_QR_BOOST, request.1)])) else {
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
      guard let (target, expectedSession) = IOSPresentationRequest.networkSwitch(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid network selection.")); return
      }
      guard !refuses(VAULT_ADMIT_START, result, "Finish the current step before switching networks.") else { return }
      let backgroundEpoch = routing.credentialBackgroundEpoch
      let mutation: UInt64
      routing.multiWalletMutationLock.lock(); mutation = routing.multiWalletMutationEpoch
      routing.multiWalletMutationLock.unlock()
      let networkCredentialID = routing.rustCredentialRelay.pendingParentID
      let current = { [weak self] in
        // An admitted Face ID / Touch ID check may make the scene inactive.
        // Actual background, Lock and capture still revoke the credential owner.
        guard let self, let networkCredentialID,
              !self.routing.rustCredentialRelay.isParentRevoked(id: networkCredentialID) else { return false }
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
        diagnostics: diagnostics, workEffects: routing.privateWorkEffects,
        facts: routing.admissionFacts(foreground: lifecycleGate.ticketIfActive() != nil),
        shareWork: routing.rustCredentialRelay.setActiveSlotWork
      ) { outcome in
        self.routing.rustCredentialRelay.setActiveSlotWork(nil)
        switch outcome {
        case .success:
          result(self.networkStateResponse())
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "The network could not be changed.", diagnostic: diagnostics.wire))
        }
      }
    case "vaultInspect":
      result(Self.flutterError(code: "invalid_argument", message: "Invalid vault inspection request."))
    case "vaultInventory":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Vault inventory takes no arguments.")); return
      }
      guard !refuses(VAULT_ADMIT_READ, result, "Vault inventory is unavailable now.") else { return }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.flutterError(failure: .inactive, message: "Vault inventory is unavailable now.")); return
      }
      let observation: IOSVaultStorageGate.Observation
      do { observation = try storageGate.acquireObservation() }
      catch { result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "Vault inventory is unavailable now.")); return }
      let ownerTicket = rustAdmission.ticket()
      let engine = routing.credentialMessenger.map { ObjectIdentifier($0 as AnyObject) }
      rustQueue.async {
        let inventory = observation.isCurrent
          ? self.routing.inspectVaultObservation() : IOSVaultInventoryObservation(.unavailable)
        DispatchQueue.main.async {
          defer { observation.close() }
          let current = observation.isCurrent && self.lifecycleGate.isCurrent(ticket) &&
            self.rustAdmission.isCurrent(ownerTicket) &&
            self.routing.credentialMessenger.map({ ObjectIdentifier($0 as AnyObject) }) == engine
          guard !self.refuses(VAULT_ADMIT_READ, result, "The vault read was interrupted.", stale: !current) else { return }
          result(inventory.wire)
        }
      }
    case "vaultCapacityReached":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Vault capacity takes no arguments.")); return
      }
      guard !refuses(VAULT_ADMIT_READ, result, "Vault capacity is unavailable now.") else { return }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.flutterError(failure: .inactive, message: "Vault capacity is unavailable now.")); return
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
          let current = observation.isCurrent && self.lifecycleGate.isCurrent(ticket) &&
            self.rustAdmission.isCurrent(ownerTicket)
          guard !self.refuses(VAULT_ADMIT_READ, result, "The vault read was interrupted.", stale: !current) else { return }
          switch capacity {
          case .success(let full): result(full)
          case .failure(let error):
            let failure = (error as? IOSVaultFailure) ?? .storage
            result(Self.flutterError(failure: failure, message: "Vault capacity is unavailable now."))
          }
        }
      }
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
    let revealIntent: UInt32
    switch method {
    case "revealQuantumSafeAccount": revealIntent = VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL
    case "revealAccount": revealIntent = VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL
    default: revealIntent = VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL
    }
    let facts = routing.admissionFacts(foreground: lifecycleGate.ticketIfActive() != nil)
    var createdRoot: IOSVaultStorageGate.Owner?
    let work = routing.privateWorkEffects.begin(VAULT_WORK_CREDENTIAL, retire: { [weak self] _ in
      guard let self else { return }
      if let expected = createdRoot, self.routing.accountStorageOwner !== expected { return }
      if self.routing.accountRevealId == id {
        self.handlePurpose(FlutterMethodCall(
          methodName: "cancelAccountReveal",
          arguments: ["version": 1, "id": id])) { _ in }
      } else {
        self.revokeAccountDisplay(cancelPending: true)
      }
    })
    guard let work else {
      result(Self.flutterError(failure: .busy, message: "Account reveal is unavailable now.")); return
    }
    let slotTicket = work.ticket
    // S6d rule (a): begin the Rust protected slot BEFORE acquiring VAULT_FACT_ROOT.
    let relay = routing.rustProtectedRelay
    let plain = revealIntent == VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL
    let slotStart = relay.beginReveal(ticket: slotTicket, intent: revealIntent, facts: facts) { _ in }
    func cancelSlot() {
      _ = relay.cancelReveal(ticket: slotTicket, reason: VAULT_PROTECTED_REASON_USER)
    }
    guard slotStart.status == 0, slotStart.ticket == slotTicket, slotStart.reply == VAULT_PROTECTED_OUTCOME_NONE else {
      let fault = IOSRustProtectedRelay.revealFailure(status: slotStart.status, outcome: slotStart.reply) == .storage
      let failure: IOSVaultFailure = fault ? .storage : (slotStart.reply == VAULT_PROTECTED_OUTCOME_BUSY ? .busy : .unavailable)
      let final = IOSRustProtectedRelay.endFailedReveal(failure, gate: storageGate, work: work)
      result(Self.flutterError(failure: final,
        message: "Account reveal is unavailable now.")); return
    }
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch {
      cancelSlot()
      let final = IOSRustProtectedRelay.endFailedReveal((error as? IOSVaultFailure) ?? .storage, gate: storageGate, work: work)
      result(Self.flutterError(failure: final,
        message: "Account reveal is unavailable now.")); return
    }
    createdRoot = root
    root.privateWork = work
    routing.rustCredentialRelay.setActiveSlotWork(work)
    routing.accountStorageOwner = root
    routing.accountRevealId = id
    func failed(_ original: IOSVaultFailure) {
      let failure: IOSVaultFailure = storageGate.hasCleanupFault ? .storage : original
      routing.rustCredentialRelay.setActiveSlotWork(nil)
      if routing.accountRevealId == id { routing.accountRevealId = nil }
      if failure == .storage { storageGate.block(); root.block() }
      let snap = vault_protected_reveal_snapshot(slotTicket)
      // A held authorization has no render worker to finish. Cancel the slot directly.
      if snap.ticket == slotTicket, snap.flags & VAULT_REVEAL_FLAG_RELEASE_PENDING != 0,
         snap.phase == VAULT_REVEAL_PHASE_RENDERING || snap.phase == VAULT_REVEAL_PHASE_CANCELLING {
        _ = relay.revealStep(ticket: slotTicket, step: failure == .storage
          ? VAULT_REVEAL_STEP_RENDER_UNCERTAIN : VAULT_REVEAL_STEP_RENDER_FAILED)
      }
      cancelSlot()
      let final = IOSRustProtectedRelay.endFailedReveal(failure, gate: storageGate, work: work)
      if routing.accountStorageOwner === root { routing.accountStorageOwner = nil }
      root.close()
      notifyPrivacyCoverMayBeRemovedIfSafe()
      result(Self.flutterError(failure: final, message: "Account reveal did not complete."))
    }
    let workIsLive = work.liveReceipt()
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return root.isCurrent && workIsLive()
    }
    guard cleared else { routing.recoveryAdmission.latchFault(); failed(.storage); return }
    let reveal: (@escaping IOSVaultCoordinator.AccountExportCompletion) -> Void
    switch method {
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
      self.awaitAccountActivation { active in
        guard active, self.routing.accountRevealId == id, root.isCurrent, workIsLive(),
              self.accountDisplayIsSafe, root.privateWork?.phase(VAULT_WORK_PHASE_PRIVATE) == true else {
          self.vault.cancel { cleanup in
            if case .failure = cleanup { failed(.storage) } else { failed(.cancelled) }
          }
          return
        }
        var conversionFailure: IOSVaultFailure = .native
        let display = buffer?.withBytes { bytes -> IOSWalletBytes? in
          guard self.lifecycleGate.ticketIfActive() != nil else { conversionFailure = .cancelled; return nil }
          guard self.accountDisplayIsSafe else { conversionFailure = .unavailable; return nil }
          guard !bytes.isEmpty, bytes.count <= IOSRustProtectedRelay.largeRevealMaxBytes else { return nil }
          if !plain {
            let stored = relay.storeReveal(ticket: slotTicket, bytes: bytes)
            guard stored.status == 0, stored.ticket == slotTicket, stored.reply == VAULT_PROTECTED_OUTCOME_NONE
            else {
              conversionFailure = IOSRustProtectedRelay.revealFailure(status: stored.status, outcome: stored.reply)
              return nil
            }
            let read = relay.readRevealOnce(ticket: slotTicket, maxBytes: IOSRustProtectedRelay.largeRevealMaxBytes)
            guard let payload = read.payload else {
              conversionFailure = IOSRustProtectedRelay.revealFailure(status: read.status, outcome: read.outcome)
              return nil
            }
            return payload
          }
          let rendered = IOSWalletBytes(count: bytes.count)
          rendered.pointer.update(from: bytes.baseAddress!, count: bytes.count)
          return rendered
        } ?? nil
        guard let display else { self.vault.cancel { cleanup in
          if case .failure = cleanup { failed(.storage) } else { failed(conversionFailure) }
        }; return }
        self.vault.discardResponse { cleanup in
          if case .failure = cleanup { failed(.storage); return }
          guard self.routing.accountRevealId == id, self.lifecycleGate.ticketIfActive() != nil else { failed(.cancelled); return }
          guard self.accountDisplayIsSafe else { failed(.unavailable); return }
          relay.sync()
          let snap = vault_protected_reveal_snapshot(slotTicket)
          guard snap.ticket == slotTicket, snap.outcome == VAULT_PROTECTED_OUTCOME_COMPLETED,
                !self.storageGate.hasCleanupFault else { failed(.storage); return }
          self.routing.rustCredentialRelay.setActiveSlotWork(nil)
          self.routing.accountRevealId = nil
          self.routing.accountDisplayId = id
          result(["version": 1, "id": id, "display": display])
        }
      }
    } }
  }

  private func handleVaultRetirement(operation: String, arguments: Any?, result: @escaping FlutterResult) {
    guard let id = IOSAccountReveal.parse(arguments) else {
      result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet removal request.")); return
    }
    guard !refuses(VAULT_ADMIT_START, result, "Wallet removal is unavailable now.") else { return }
    guard routing.recoveryPresentationSource() != nil else {
      result(Self.flutterError(code: "vault_busy", message: "Wallet removal is unavailable now.")); return
    }
    let method: IOSWalletCredentialMethod
    do { method = try routing.multiWallet.selectedCredentialIdentity().method }
    catch {
      result(Self.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
        message: "The selected wallet was not removed.")); return
    }
    routing.rustCredentialRelay.beginDelete(
      id: operation, requestId: id, method: method,
      facts: routing.admissionFacts(foreground: lifecycleGate.ticketIfActive() != nil),
      reply: result)
  }

  private func handleVaultInspect(operation: String, arguments: Any?, result: @escaping FlutterResult) {
    let diagnostics = IOSPhraseDiagnosticTrace()
    diagnostics.mark("inventory")
    guard let arguments = arguments as? [String: Any], arguments.count == 1,
          let version = arguments["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(version), version.int64Value == 2 else {
      diagnostics.fail(IOSVaultFailure.invalidInput.diagnosticReason)
      result(Self.flutterError(code: "invalid_argument", message: "Invalid vault inspection request.",
        diagnostic: diagnostics.wire))
      return
    }
    // No diagnostic: Dart reads its absence as an inspection that never began.
    guard !refuses(VAULT_ADMIT_START, result, "Vault inspection is unavailable now.") else { return }
    let storageObservation: IOSVaultStorageGate.Observation
    do { storageObservation = try storageGate.acquireObservation() }
    catch {
      let failure = (error as? IOSVaultFailure) ?? .storage
      result(Self.flutterError(failure: failure,
        message: "Vault inspection is unavailable now.", diagnostic: diagnostics.wire))
      return
    }
    let observation = routing.inspectVaultObservation()
    func wrapDone(_ value: [String: Any]) -> [String: Any] {
      ["version": 1, "operation": operation, "next": "done", "result": [
        "outcome": "completed",
        "selectionSession": (try? routing.multiWallet.selectionSession().wire) as Any? ?? NSNull(),
        "biometricEnrollmentRetired": false,
        "value": value,
      ]]
    }
    if observation.state != .locked {
      storageObservation.close()
      result(wrapDone(["version": 2, "status": "observed", "inventory": observation.wire]))
      return
    }
    let selectedReadiness = routing.selectedWalletReadiness()
    if case .ready = selectedReadiness {
      storageObservation.close()
      result(wrapDone(["version": 2, "status": "opened", "inventory": observation.wire]))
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
    guard routing.recoveryPresentationSource() != nil else {
      result(Self.flutterError(code: "vault_inactive", message: "Vault unlock presentation is unavailable."))
      return
    }
    routing.rustCredentialRelay.beginUnlock(
      id: operation,
      facts: routing.admissionFacts(foreground: lifecycleGate.ticketIfActive() != nil),
      reply: result)
  }

  private func networkStateResponse() -> [String: Any] {
    let value = vault_network_state()
    return ["version": 1, "network": Int(value.network), "epoch": value.epoch]
  }
}
