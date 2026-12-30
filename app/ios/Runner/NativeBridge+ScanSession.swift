import AVFoundation
import Flutter
import Foundation
import UIKit

// The bridge keeps the lazy instances and their existing lifetime. These factories
// wire the same storage owner, Rust queue and camera registry into every scan path.
extension NativeBridge {
  func makeSigningRounds(privateWorkEffects: IOSPrivateWorkEffects) -> IOSSigningRoundCoordinator {
    IOSSigningRoundCoordinator(native: .init(
      phase: vault_round_phase,
      request: { [unowned self] event, arg, reply in
        // Queued round calls are stale now. Never wait here for a running one.
        if [VAULT_LIFECYCLE_ROUND_CANCEL, VAULT_LIFECYCLE_ROUND_END].contains(event) { rustAdmission.revoke() }
        vault.lifecycleDriver.answer(vault.lifecycleDriver.send(event, arg), reply)
      },
      foreground: { [unowned self] in lifecycleGate.ticketIfActive() != nil && accountDisplayIsSafe },
      prepare: { [unowned self] scan, completion in
        let ticket = rustAdmission.ticket()
        let handle = IOSNativeHandle(scan)
        rustQueue.async {
          let result = self.rustAdmission.dispatch(ticket) {
            IOSNativeHandle(vault_round_prepare_hidden(handle.value))
          } ?? IOSNativeHandle(VaultRoundPreparedResult(stale: ()))
          handle.close()
          DispatchQueue.main.async {
            defer { result.close() }
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordSigningRoundHiddenAcknowledgement(status: result.value.status, outcome: result.value.outcome)
            #endif
            completion(result.value)
          }
        }
      },
      review: { [unowned self] prepared, deadline, owner, completion in
        let expected = IOSPreparedRoundSnapshot(
          binding: withUnsafeBytes(of: prepared.review_binding) { Array($0) },
          byteCount: Int(prepared.review_bytes))
        vault.withStorageOwner(owner) {
          vault.reviewSigningRound(token: prepared.candidate, deadline: deadline,
            completion: completion, prepared: expected)
        }
      },
      commit: { [unowned self] candidate, binding, completion in
        let ticket = rustAdmission.ticket()
        let lifecycle = lifecycleGate.ticketIfActive()
        let handle = IOSNativeHandle(candidate)
        rustQueue.async {
          let result = self.rustAdmission.dispatch(ticket) { () -> IOSNativeHandle<VaultRoundCommitResult>? in
            guard let lifecycle, self.lifecycleGate.isCurrent(lifecycle) else { return nil }
            return binding.withUnsafeBufferPointer {
              IOSNativeHandle(vault_round_commit_prepared(handle.value, $0.baseAddress, $0.count))
            }
          } ?? IOSNativeHandle(VaultRoundCommitResult(stale: ()))
          handle.close()
          DispatchQueue.main.async { defer { result?.close() }; completion(result?.value) }
        }
      },
      finish: { [unowned self] review, binding, owner, diagnostics, admitted, completion in
        vault.withStorageOwner(owner) {
          vault.finishSigningRound(review: review, binding: binding,
            admitted: admitted, diagnostics: diagnostics, completion: completion)
        }
      },
      redisplay: { [unowned self] response, owner, diagnostics, completion in
        vault.withStorageOwner(owner) {
          vault.redisplaySigningRound(response: response, diagnostics: diagnostics, completion: completion)
        }
      },
      frame: { [unowned self] response, index, owner, fence, diagnostics, completion in
        vault.withStorageOwner(owner) {
          vault.signingRoundFrame(response: response, index: index, fence: fence,
            diagnostics: diagnostics, completion: completion)
        }
      },
      reportCameraHidden: { [unowned self] ticket in self.cameraAdapter.reportHidden(ownerTicket: ticket) },
      concealDisplay: { [unowned self] in concealScanResponse($0) },
      endKeepAwake: { [unowned self] in _ = requestKeepAwake.end(id: $0) },
      event: { [unowned self] in handleSigningRoundEvent($0) },
      hasRoundScanAwaitingHidden: { token in
        var copy = token
        defer { withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let status = vault_round_scan_status(copy)
        return status.status == 0 && status.phase == 4
      }),
      workEffects: privateWorkEffects, retireRoot: { [weak self] in self?.retireScanRoot($0) })
  }

  func makeAddressScans(lifecycle: IOSLifecycleDriver, privateWorkEffects: IOSPrivateWorkEffects) -> IOSVaultAddressScan {
    IOSVaultAddressScan(storageGate: storageGate, lifecycle: lifecycle,
      foreground: { [unowned self] in self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe },
      reportCameraHidden: { [unowned self] ticket in self.cameraAdapter.reportHidden(ownerTicket: ticket) },
      revoke: { [unowned self] id in
        self.sendScanEvent(.privacyRevoked, arguments: ["version": 1, "kind": "addressScan", "id": id])
      },
      protect: { [weak self] in self?.protectScanRetirement() },
      workEffects: privateWorkEffects)
  }

  func makeUnifiedScans(privateWorkEffects: IOSPrivateWorkEffects) -> IOSUnifiedScanCoordinator {
    IOSUnifiedScanCoordinator(
      workEffects: privateWorkEffects, retireRoot: { [weak self] root in self?.retireScanRoot(root) },
      storageGate: storageGate,
      lifecycle: vault.lifecycleDriver,
      foreground: { [unowned self] in
        self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe
      },
      protect: { [weak self] in self?.protectScanRetirement() },
      onClosed: { [weak self] in self?.notifyPrivacyCoverMayBeRemovedIfSafe() },
      adoptAddressNative: { [unowned self] ticket, completion in
        let admissionTicket = self.rustAdmission.ticket()
        self.rustQueue.async {
          let value: UInt32? = self.rustAdmission.dispatch(admissionTicket) {
            vault_unified_scan_adopt_address(ticket)
          }
          DispatchQueue.main.async { completion(value) }
        }
      },
      adoptRoundNative: { [unowned self] ticket, completion in
        let admissionTicket = self.rustAdmission.ticket()
        self.rustQueue.async {
          let value: VaultRoundScanResult? = self.rustAdmission.dispatch(admissionTicket) {
            vault_unified_scan_adopt_round(ticket)
          }
          DispatchQueue.main.async {
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordUnifiedNativeAdoptionForE2E(ticket: ticket, result: value)
            #endif
            completion(value)
          }
        }
      },
      prepareRoundHandle: { [unowned self] in
        self.signingRounds.prepareUnifiedHandle()
      },
      adoptAddress: { [unowned self] id, status, root, bindCapture in
        self.addressScans.adoptUnified(
          id: id, status: status, storageOwner: root, bindCapture: bindCapture)
      },
      adoptRound: { [unowned self] id, native, root, selectedHandle in
        let adopted = self.signingRounds.adoptUnified(
          id: id, result: native, storageOwner: root, selectedHandle: selectedHandle)
        guard case .success(let selected) = adopted else {
          if case .failure(let failure) = adopted { return .failure(failure) }
          return .failure(.native)
        }
        guard self.signingRounds.activateKeepAwake(
          id: id, begin: { self.requestKeepAwake.begin(id: $0) }) else {
          self.signingRounds.terminate(id: id) { _ in }
          return .failure(.busy)
        }
        return .success((session: selected.session, requestState: selected.requestState))
      },
      cancelSelected: { [unowned self] selection, id, handle, userCancelled, completion in
        switch selection {
        case .address:
          _ = self.addressScans.cancel(id: id, userCancelled: userCancelled)
          completion(.success(()))
        case .request:
          self.signingRounds.terminate(id: id) { result in
            completion(result.map { _ in () })
          }
        }
      },
      acknowledgeSelectedHidden: { [unowned self] selection, id in
        if selection == .address { self.addressScans.acknowledgeHidden(id: id) { _ in } }
      },
      reportCameraHidden: { [unowned self] ticket in self.cameraAdapter.reportHidden(ownerTicket: ticket) },
      closeCameraForTerminalFrame: { [unowned self] ticket, completion in
        self.closeCameraAfterTerminalFrame(ownerTicket: ticket, completion: completion)
      },
      verifyRoundAwaitingHidden: { [unowned self] handle, emit in
        self.signingRounds.cameraStopped(handle: handle, emitEvent: emit)
      },
      openCameraIngress: { [unowned self] ticket in
        self.cameraAdapter.openIngress(ownerTicket: ticket)
      },
      selectedStateChanged: { [unowned self] value in
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        if IOSFirstScanProbe.enabled, let revision = value["revision"] as? Int64 {
          IOSFirstScanProbe.record("selectedScanStateChanged", ["revision": revision])
        }
        #endif
        self.sendScanEvent(.selectedScanStateChanged, arguments: value)
      },
      event: { [unowned self] value in
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSAppE2E.recordUnifiedEventForE2E(value)
        #endif
        self.sendScanEvent(.unifiedScanEvent, arguments: value)
      },
      keepAwake: { [unowned self] id, visible in
        let owner = "scan:\(id)"
        if visible { _ = self.idlePreferences.begin(owner: owner) }
        else { _ = self.idlePreferences.end(owner: owner) }
      })
  }

  func handleSigningRoundEvent(_ event: [String: Any]) {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if IOSAppE2E.recordsSharedSpendEvents {
      IOSAppE2E.recordSharedSpendEvent(event)
    }
    #endif
    let id = event["id"] as? String
    let handle = (event["result"] as? [String: Any])?["handle"] as? String
    let progress = event["phase"] as? String == "scanReady"
      ? id.flatMap { id in handle.flatMap { signingRounds.readyProgress(id: id, handle: $0) } }
      : nil
    if !unifiedScans.observeSelectedEvent(event, progress: progress) {
      sendScanEvent(.sharedSpendEvent, arguments: event)
    }
  }

  private func completeUnifiedSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String,
    completion: @escaping (Bool) -> Void
  ) {
    let hasUnifiedCleanup = unifiedScans.hasSelectedCleanup(selection, id: id)
    unifiedScans.beginSelectedCleanup(selection, id: id)
    guard hasUnifiedCleanup else {
      notifyPrivacyCoverMayBeRemovedIfSafe()
      completion(true)
      return
    }
    unifiedScans.finishSelectedCaptureCleanup(selection, id: id) { closed in
      #if DEBUG
      self.testUnifiedSelectedCleanupObserver?(selection, id, closed)
      #endif
      if closed { self.notifyPrivacyCoverMayBeRemovedIfSafe() }
      completion(closed)
    }
  }

  // MARK: - Camera admission and retirement

  var canRequestCameraPermission: Bool {
    precondition(Thread.isMainThread)
    return cameraAuthorized ? lifecycleGate.ticketIfActive() != nil : admissionFailure(VAULT_ADMIT_START) == nil
  }

  func requestCameraPermission(reply: @escaping (UInt32) -> Void) {
    precondition(Thread.isMainThread)
    let osStatus: UInt32
    switch cameraAuthorizationStatus {
    case .authorized: osStatus = UInt32(VAULT_CAMERA_OS_AUTHORIZED)
    case .notDetermined: osStatus = UInt32(VAULT_CAMERA_OS_NOT_DETERMINED)
    case .denied: osStatus = UInt32(VAULT_CAMERA_OS_DENIED)
    case .restricted: osStatus = UInt32(VAULT_CAMERA_OS_RESTRICTED)
    @unknown default: osStatus = UInt32(VAULT_CAMERA_OS_DENIED)
    }
    cameraPermission.request(osStatus: osStatus, prompt: { [weak self] completed in
      #if DEBUG
      if let testRequestCameraAccess = self?.testRequestCameraAccess {
        testRequestCameraAccess(completed); return
      }
      #endif
      AVCaptureDevice.requestAccess(for: .video, completionHandler: completed)
    }, reply: reply)
  }

  func revokeUnifiedScan() {
    guard let id = unifiedScans.currentId else { return }
    sendScanEvent(
      .privacyRevoked,
      arguments: ["version": 1, "kind": "unifiedScan", "id": id])
    unifiedScans.interrupt()
  }

  private func retireScanRoot(_ root: IOSVaultStorageGate.Owner) {
    protectScanRetirement()
    guard root.belongs(to: storageGate), !storageGate.hasForeignOwner(root) else {
      root.block(); root.privateWork?.fault(); protectScanRetirement(); return
    }
    revokeQrKeepAwake()
    revokeUnifiedScan()
    signingRounds.interrupt()
    addressScans.interrupt()
  }

  func registerSigningRoundHiddenResult(_ value: [String: Any]) {
    if value["outcome"] as? String == "replay" {
      recordScanResponse(value)
    }
  }

  // MARK: - Flutter scan requests

  func handleScan(_ request: ScanCall) {
    let call = request.call
    let result = request.result
    switch call.method {
    case "startUnifiedScan":
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSFirstScanProbe.record("unifiedStartRequested", ["phase": "starting"])
      #endif
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments), let purpose = request.purpose else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified scan.")); return
      }
      guard !refuses(VAULT_ADMIT_START, result, "Unified scan is unavailable now.") else { return }
      guard accountDisplayIsSafe, cameraAuthorized else {
        let code = accountDisplayIsSafe ? "vault_camera_permission" : "vault_inactive"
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
      } else {
        switch unifiedScans.consumeSelected(request) {
        case .success(let value?):
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSFirstScanProbe.recordSelectedReply("selectedScanConsumed", value)
          #endif
          result(value)
        case .success(nil):
          result(Self.flutterError(code: "vault_cancelled", message: "Selected scan is no longer current."))
        case .failure(let failure):
          result(Self.flutterError(failure: failure, message: "Selected scan is no longer current."))
        }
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
      // An exact hidden receipt only releases capture resources. It does
      // not admit camera input, display a review or authorize approval.
      guard let command = IOSScanPresentationCommand.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid scan presentation.")); return
      }
      let ready = command.selection == "request"
        ? signingRounds.isPresentationReady(id: command.id, handle: command.handle)
        : lifecycleGate.ticketIfActive() != nil && accountDisplayIsSafe &&
          addressScans.isPresentationReady(id: command.id, handle: command.handle)
      guard (ready || unifiedScans.hasRetainedPresentationCleanup(command)),
            unifiedScans.acknowledgePresentation(command, onReleased: { [weak self] in
              self?.notifyPrivacyCoverMayBeRemovedIfSafe()
            }) else {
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
    case "startVaultAddressScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address scan.")); return
      }
      guard !refuses(VAULT_ADMIT_START, result, "Address scan is unavailable now.") else { return }
      guard accountDisplayIsSafe, cameraAuthorized else {
        let code = accountDisplayIsSafe ? "vault_camera_permission" : "vault_inactive"
        result(Self.flutterError(code: code, message: "Private camera is unavailable now.")); return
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
      let resuming = signingRounds.hasOwner && signingRounds.canStart(id: id)
      if let failure = admissionFailure(resuming ? VAULT_ADMIT_RESUME : VAULT_ADMIT_START) {
        result(Self.sharedSpendError(id: id, failure: failure)); return
      }
      guard accountDisplayIsSafe, cameraAuthorized else {
        let code = accountDisplayIsSafe ? "camera_permission" : "inactive"
        result(Self.sharedSpendError(id: id, code: code)); return
      }
      let root: IOSVaultStorageGate.Owner
      if let existing = signingRounds.reusableStorageOwner(id: id) { root = existing }
      else {
        do { root = try storageGate.reserveOwner() }
        catch { result(Self.sharedSpendError(id: id, code: "storage")); return }
      }
      guard signingRounds.bindRoundWorkIfNeeded(storageOwner: root) else {
        root.close()
        result(Self.sharedSpendError(id: id, code: "busy")); return
      }
      var begin = rustAdmission.transition { vault_custody_round_scan_begin() }
      defer { withUnsafeMutableBytes(of: &begin.scan) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      switch signingRounds.adopt(id: id, begin: begin, storageOwner: root) {
      case .failure(let failure):
        result(Self.sharedSpendError(id: id, failure: failure))
      case .success(let accepted):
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
          self.notifyPrivacyCoverMayBeRemovedIfSafe()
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
      if let ticket = signingRounds.operation?.storageOwner.privateWork?.ticket,
         cameraAdapter.lease(ownerTicket: ticket) != nil {
        result(Self.sharedSpendError(id: request.id, failure: .busy)); return
      }
      signingRounds.finish(id: request.id, reviewId: request.reviewId, binding: request.binding,
        admitted: admitScanApproval, refused: refuseScanApproval) { completion in
        switch completion {
        case .failure(let failure):
          result(Self.sharedSpendError(id: request.id, failure: failure,
            diagnostic: self.signingRounds.diagnostic(id: request.id)))
        case .success(let response):
          self.recordScanResponse(response)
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
      if let id = IOSSigningRoundRequest.id(call.arguments) {
        // A failed start may own native work without a published handle.
        signingRounds.terminate(id: id) { completion in
          switch completion {
          case .success(let value):
            self.completeUnifiedSelectedCleanup(.request, id: id) { closed in
              guard closed, !self.storageGate.hasCleanupFault else {
                result(Self.sharedSpendError(id: id, failure: .storage)); return
              }
              result(["version": 1, "id": id, "retained": false,
                      "status": value["status"] as? String == "absent" ? "absent" : "revoked"])
            }
          case .failure(let failure): result(Self.sharedSpendError(id: id, failure: failure))
          }
        }
        return
      }
      guard let request = IOSSigningRoundRequest.cancelScan(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing cancellation.")); return
      }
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
          } else {
            self.notifyPrivacyCoverMayBeRemovedIfSafe()
            deliver()
          }
        case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
        }
      }
    case "cancelSharedSpendReview":
      guard let request = IOSSigningRoundRequest.cancelReview(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid shared spend review cancellation.")); return
      }
      let alias = signingRounds.reviewScanAlias(id: request.id, reviewId: request.reviewId)
      signingRounds.cancelReview(id: request.id, reviewId: request.reviewId) { cancelled in
        switch cancelled {
        case .success(let value):
          if let alias, self.unifiedScans.ownsSelectedCapture(handle: alias),
             self.unifiedScans.hasSelectedCleanup(.request, id: request.id) {
            self.completeUnifiedSelectedCleanup(.request, id: request.id) { closed in
              if closed { result(value) }
              else { result(Self.sharedSpendError(id: request.id, failure: .storage)) }
            }
          } else {
            self.notifyPrivacyCoverMayBeRemovedIfSafe()
            result(value)
          }
        case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
        }
      }
    case "concealSharedSpendResponse":
      guard let request = IOSSigningRoundRequest.conceal(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response concealment.")); return
      }
      signingRounds.concealResponse(id: request.id, displayId: request.displayId) { hidden in
        switch hidden {
        case .success(let value): result(value)
        case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
        }
      }
    case "redisplaySharedSpendResponse":
      guard let id = IOSSigningRoundRequest.id(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response redisplay.")); return
      }
      signingRounds.redisplayResponse(id: id) { completion in
        switch completion {
        case .success(let value):
          self.recordScanResponse(value)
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
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

// The queued call lost its admission before it ran, so Rust never saw it.
extension VaultRoundPreparedResult { init(stale: Void) { self.init(); status = VaultStatusCode.viewingStale } }
extension VaultRoundCommitResult { init(stale: Void) { self.init(); status = VaultStatusCode.viewingStale } }
