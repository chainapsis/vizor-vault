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
      frame: { [unowned self] response, index, metadata, owner, fence, diagnostics, completion in
        vault.withStorageOwner(owner) {
          vault.signingRoundFrame(response: response, index: index, metadata: metadata,
            fence: fence, diagnostics: diagnostics, completion: completion)
        }
      },
      clearCamera: { [unowned self] in clearSigningRoundCamera($0) },
      concealDisplay: { [unowned self] in concealScanResponse($0) },
      endKeepAwake: { [unowned self] in _ = requestKeepAwake.end(id: $0) },
      event: { [unowned self] in handleSigningRoundEvent($0) }),
      workEffects: privateWorkEffects, retireRoot: { [weak self] in self?.retireScanRoot($0) })
  }

  func makeAddressScans(addressWork: IOSPrivateWork, privateWorkEffects: IOSPrivateWorkEffects) -> IOSVaultAddressScan {
    IOSVaultAddressScan(coordinator: vault,
      foreground: { [unowned self] in self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe },
      cameraOccupied: { [unowned self] in self.cameraAdmissions.hasOwner },
      beginNative: { [unowned self] in self.rustAdmission.transition { vault_address_scan_begin() } },
      registerCamera: { [unowned self] handle in self.rustAdmission.transition { self.cameraAdmissions.beginScan(handle, purpose: .receiveAddress) } },
      clearCamera: { [unowned self] handle in
        let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }; close?()
      },
      cancelNative: { [unowned self] handle in self.rustAdmission.transition { vault_native_cancel_handle(handle) } },
      revoke: { [unowned self] id in
        self.sendScanEvent(.privacyRevoked, arguments: ["version": 1, "kind": "addressScan", "id": id])
      },
      protect: { NotificationCenter.default.post(name: NativeBridge.accountDisplayRevoked, object: nil) },
      work: addressWork, workEffects: privateWorkEffects)
  }

  func makeUnifiedScans(privateWorkEffects: IOSPrivateWorkEffects, captureCleanupRegistry: IOSCaptureCleanupRegistry) -> IOSUnifiedScanCoordinator {
    IOSUnifiedScanCoordinator(
      workEffects: privateWorkEffects, retireRoot: { [weak self] root in self?.retireScanRoot(root) },
      storageGate: storageGate,
      beginNative: { [unowned self] in
        self.rustAdmission.transition { vault_unified_scan_begin() }
      },
      adoptAddressNative: { [unowned self] token, frame, completion in
        let ticket = self.rustAdmission.ticket()
        self.rustQueue.async {
          let value = self.rustAdmission.dispatch(ticket) {
            frame.withBytes {
              vault_unified_scan_adopt_address(token, $0.baseAddress, $0.count)
            }
          } ?? nil
          DispatchQueue.main.async { completion(value ?? nil) }
        }
      },
      adoptRoundNative: { [unowned self] token, frame, completion in
        let ticket = self.rustAdmission.ticket()
        self.rustQueue.async {
          let value = self.rustAdmission.dispatch(ticket) {
            frame.withBytes {
              vault_unified_scan_adopt_round(token, $0.baseAddress, $0.count)
            }
          } ?? nil
          DispatchQueue.main.async {
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordUnifiedNativeAdoptionForE2E(token: token, result: value ?? nil)
            #endif
            completion(value ?? nil)
          }
        }
      },
      prepareRoundHandle: { [unowned self] in
        self.signingRounds.prepareUnifiedHandle()
      },
      cancelNeutral: { [unowned self] token in
        self.rustAdmission.transition { vault_native_cancel_handle(token) }
      },
      classifyAddress: { [unowned self] bytes in
        var owned = bytes
        defer { owned.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        return self.rustAdmission.transition {
          owned.withUnsafeBufferPointer {
            IOSAddressClassification.classify($0)
          }
        } ?? nil
      },
      selectedNetwork: { IOSVaultNetwork.selected },
      registerCamera: { [unowned self] handle in
        self.rustAdmission.transition {
          self.cameraAdmissions.beginScan(handle, purpose: .unified)
        }
      },
      clearCamera: { [unowned self] handle in
        let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }
        close?()
      },
      closeCamera: { [unowned self] admission, completion in
        self.closeUnifiedCamera(admission, completion: completion)
      },
      transferCamera: { [unowned self] admission, selected in
        self.cameraAdmissions.transfer(
          admission, to: selected, purpose: .requestReview) != nil
      },
      captureRegistry: captureCleanupRegistry,
      releaseCaptureRoot: { [unowned self] record in
        self.cameraAdmissions.releaseCapture(record.identity)
      },
      adoptAddress: { [unowned self] id, native, root, frame, stopped, network, bindCapture in
        self.addressScans.adoptUnified(
          id: id, native: native,
          storageOwner: root, candidate: frame, stopped: stopped, network: network,
          bindCapture: bindCapture)
      },
      adoptRound: { [unowned self] id, native, root, selectedHandle, stopped in
        let adopted = self.signingRounds.adoptUnified(
          id: id, result: native,
          storageOwner: root, selectedHandle: selectedHandle, stopped: stopped,
          registerCamera: { alias in
            self.rustAdmission.transition {
              self.cameraAdmissions.beginScan(alias, purpose: .requestReview)
            }
          },
          cameraStoppedNative: { token in
            self.rustAdmission.transition { vault_round_camera_stopped(token) }
          })
        guard case .success(let selected) = adopted else {
          return adopted.map { ($0.session, $0.requestState) }
        }
        guard self.signingRounds.activateKeepAwake(
          id: id, begin: { self.requestKeepAwake.begin(id: $0) }) else {
          self.signingRounds.terminate(id: id) { _ in }
          return .failure(.busy)
        }
        return .success((selected.session, selected.requestState))
      },
      cancelSelected: { [unowned self] selection, id, handle, userCancelled, completion in
        switch selection {
        case .address:
          _ = self.addressScans.cancel(id: id, userCancelled: userCancelled)
          self.addressScans.acknowledgeHidden(id: id) { result in
            completion(result.map { _ in () })
          }
        case .request:
          self.signingRounds.terminate(id: id) { result in
            completion(result.map { _ in () })
          }
        }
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

  private func handleSigningRoundEvent(_ event: [String: Any]) {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if IOSAppE2E.recordsSharedSpendEvents {
      IOSAppE2E.recordSharedSpendEvent(event)
    }
    #endif
    let id = event["id"] as? String
    unifiedScans.observeSelectedEvent(event, readyProgress: signingRounds.readyProgress) {
      id.map(self.unifiedScans.selectedCaptureClosed(id:)) == true
    }
    sendScanEvent(.sharedSpendEvent, arguments: event)
  }

  private func completeUnifiedSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String,
    completion: @escaping (Bool) -> Void
  ) {
    let hasUnifiedCleanup = unifiedScans.hasSelectedCleanup(selection, id: id)
    unifiedScans.beginSelectedCleanup(selection, id: id)
    scanPreviewPresentation.clearAndDrain(id: id) {
      guard hasUnifiedCleanup else { completion(true); return }
      self.unifiedScans.finishSelectedCaptureCleanup(selection, id: id) { closed in
        #if DEBUG
        self.testUnifiedSelectedCleanupObserver?(selection, id, closed)
        #endif
        completion(closed)
      }
    }
  }

  private func clearSigningRoundCamera(_ alias: String) {
    let selected = unifiedScans.ownsSelectedCapture(handle: alias)
    guard !selected, cameraAdmissions.ownedHandle == alias else {
      // The camera already stopped or has another owner. Review preparation may
      // be running, and waiting for it here would block the main thread and
      // the delayed-cleanup notice.
      rustAdmission.revoke()
      return
    }
    let close = rustAdmission.transition {
      IOSUnifiedSelectedCameraAdmission.clear(
        alias, ownsSelectedCapture: selected, registry: cameraAdmissions)
    }
    close?()
  }

  // MARK: - Camera admission and retirement

  var canRequestCameraPermission: Bool {
    precondition(Thread.isMainThread)
    return cameraAuthorized ? lifecycleGate.ticketIfActive() != nil : admissionFailure(VAULT_ADMIT_START) == nil
  }

  func requestCameraPermission(reply: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { reply(.failure(.inactive)); return }
    let status = cameraAuthorizationStatus
    if status == .authorized { reply(.success(true)); return }
    guard admissionFailure(VAULT_ADMIT_START) == nil else { reply(.failure(.busy)); return }
    do {
      try cameraPermission.request({ completed in
        switch status {
        case .authorized: completed(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video, completionHandler: completed)
        case .denied, .restricted: completed(false)
        @unknown default: completed(false)
        }
      }, waitForForegroundReturn: status == .notDetermined) { granted in
        guard self.lifecycleGate.ticketIfActive() != nil else { reply(.failure(.inactive)); return }
        if granted { reply(.success(true)); return }
        switch self.cameraAuthorizationStatus {
        case .denied, .restricted: reply(.success(false))
        default: reply(.failure(.unavailable))
        }
      }
    } catch { reply(.failure((error as? IOSVaultFailure) ?? .unavailable)) }
  }

  func cameraCanStart(_ handle: String) -> Bool {
    guard accountDisplayIsSafe, cameraAuthorized, admissionFailure(VAULT_ADMIT_CAMERA) == nil else { return false }
    if addressScans.hasOwner { return addressScans.allowsCamera(handle) }
    if unifiedScans.ownsHandle(handle) { return unifiedScans.allowsCamera(handle) }
    if signingRounds.ownsHandle(handle) { return signingRounds.allowsCamera(handle) }
    return true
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
      } else if let value = unifiedScans.consumeSelected(request) {
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSFirstScanProbe.recordSelectedReply("selectedScanConsumed", value)
        #endif
        result(value)
      } else {
        result(Self.flutterError(code: "vault_cancelled", message: "Selected scan is no longer current."))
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
            unifiedScans.acknowledgePresentation(command) else {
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
        result(Self.flutterError(code: "vault_unavailable", message: "Private camera is unavailable now.")); return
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
      var begin = rustAdmission.transition { vault_custody_round_scan_begin() }
      defer { withUnsafeMutableBytes(of: &begin.scan) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      switch signingRounds.adopt(id: id, begin: begin, storageOwner: root) {
      case .failure(let failure):
        result(Self.sharedSpendError(id: id, failure: failure))
      case .success(let accepted):
        guard rustAdmission.transition({ cameraAdmissions.beginScan(accepted.handle, purpose: .requestReview) }) else {
          signingRounds.cancelHandle(id: id, handle: accepted.handle)
          result(Self.sharedSpendError(id: id, code: "busy")); return
        }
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
      guard scanPreviewPresentation.isAbsent(id: request.id) else {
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
      guard let request = IOSSigningRoundRequest.cancelScan(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing cancellation.")); return
      }
      let currentScan = signingRounds.ownsScanCancellation(id: request.id, handle: request.handle)
      let ownsPresentation = scanPreviewPresentation.ownsRequestAssociation(
        id: request.id, selectedHandle: request.handle)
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
          } else if currentScan || ownsPresentation {
            self.scanPreviewPresentation.clearAndDrain(id: request.id, handle: request.handle, completion: deliver)
          } else { deliver() }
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
          } else if let alias {
            self.scanPreviewPresentation.clearAndDrain(id: request.id, handle: alias) { result(value) }
          } else { result(value) }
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
