import AVFoundation
import Flutter
import Foundation
import UIKit

// The bridge keeps the lazy instances and their existing lifetime. These factories
// wire the same storage owner, Rust queue and camera registry into every scan path.
extension NativeBridge {
  func makePreparedRoundHandoff() -> IOSSigningRoundCoordinator.PreparedHandoff {
    IOSSigningRoundCoordinator.PreparedHandoff(
      prepare: { [unowned self] hidden, completion in
        let ticket = self.rustAdmission.ticket()
        let handle = IOSNativeHandle(hidden)
        self.rustQueue.async {
          defer { handle.close() }
          let result = self.rustAdmission.dispatch(ticket) {
            IOSNativeHandle(vault_round_prepare_hidden(handle.value))
          }
          DispatchQueue.main.async {
            defer { result?.close() }
            if let result {
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundHiddenAcknowledgement(status: result.value.status, outcome: result.value.outcome)
              #endif
              completion(result.value)
            }
            else {
              var failure = VaultRoundPreparedResult(); failure.status = 6
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundHiddenAcknowledgement(status: failure.status, outcome: failure.outcome)
              #endif
              completion(failure)
            }
          }
        }
      },
      review: { [unowned self] prepared, deadline, owner, completion in
        let expected = IOSPreparedRoundSnapshot(
          binding: withUnsafeBytes(of: prepared.review_binding) { Array($0) },
          byteCount: Int(prepared.review_bytes))
        self.vault.withStorageOwner(owner) {
          self.vault.reviewSigningRound(token: prepared.candidate, deadline: deadline,
            completion: completion, prepared: expected)
        }
      },
      commit: { [unowned self] candidate, binding, deadline, owner, completion in
        let ticket = self.rustAdmission.ticket()
        let lifecycle = self.lifecycleGate.ticketIfActive()
        let handle = IOSNativeHandle(candidate)
        self.rustQueue.async {
          defer { handle.close() }
          let result = self.rustAdmission.dispatch(ticket) { () -> IOSNativeHandle<VaultRoundCommitResult>? in
            guard let lifecycle, self.lifecycleGate.isCurrent(lifecycle) else { return nil }
            guard owner.isCurrent, IOSMonotonicClock.now() < deadline else {
              var failure = VaultRoundCommitResult(); failure.status = 6
              return IOSNativeHandle(failure)
            }
            return binding.withUnsafeBufferPointer {
              IOSNativeHandle(vault_round_commit_prepared(handle.value, $0.baseAddress, $0.count))
            }
          }
          DispatchQueue.main.async {
            guard let dispatched = result else {
              var failure = VaultRoundCommitResult(); failure.status = 6
              completion(failure); return
            }
            defer { dispatched?.close() }
            completion(dispatched?.value)
          }
        }
      },
      state: { [unowned self] candidate, deadline, completion in
        let handle = IOSNativeHandle(candidate)
        self.settleRound({ admission, _ -> IOSNativeHandle<VaultRoundCommitResult>? in
          var receipt = admission.withPolicyBarrier { vault_round_prepared_state(handle.value) }
          defer { withUnsafeMutableBytes(of: &receipt) { IOSSharedSpendBytes.erase($0) } }
          let waiting = receipt.status == VaultStatusCode.pending && IOSMonotonicClock.now() < deadline
          return waiting ? nil : IOSNativeHandle(receipt)
        }) { handle.close(); defer { $0.close() }; completion($0.value) }
      },
      abort: { [unowned self] candidate, completion in
        let handle = IOSNativeHandle(candidate)
        self.settleRound({ admission, first -> VaultRoundAbortResult? in
          let result = first ? admission.transition { vault_round_abort_prepared(handle.value) }
            : admission.withPolicyBarrier { vault_round_abort_prepared(handle.value) }
          return result.status == VaultStatusCode.pending ? nil : result
        }) { handle.close(); completion($0) }
      },
      retire: { [unowned self] candidate, previous, completion in
        let handles = ([candidate] + (previous.map { [$0] } ?? [])).map { IOSNativeHandle($0) }
        var settled = 0, entered = -1
        self.settleRound({ admission, _ -> UInt32? in
          while settled < handles.count {
            let handle = handles[settled], first = entered != settled
            entered = settled
            let status = first ? admission.transition { vault_round_terminal_cancel(handle.value) }
              : admission.withPolicyBarrier { vault_round_terminal_cancel(handle.value) }
            if status == VaultStatusCode.pending { return nil }
            guard VaultNativeStatusTable.releasedStatuses.contains(status) else { return status }
            settled += 1
          }
          return 0
        }) { handles.forEach { $0.close() }; completion($0) }
      }
    )
  }

  func makeSigningRounds(privateWorkEffects: IOSPrivateWorkEffects) -> IOSSigningRoundCoordinator {
    IOSSigningRoundCoordinator(
      workEffects: privateWorkEffects, retireRoot: { [weak self] root in self?.retireScanRoot(root) },
      foreground: { [unowned self] in
        self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe
      },
      acknowledge: { [unowned self] hidden, completion in
        let ticket = self.rustAdmission.ticket()
        let handle = IOSNativeHandle(hidden)
        self.rustQueue.async {
          let reply = self.rustAdmission.dispatch(ticket) {
            var native = vault_round_acknowledge_hidden(handle.value)
            defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
            return IOSNativeHandle(native)
          }
          handle.close()
          DispatchQueue.main.async {
            if let reply {
              defer { reply.close() }
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundHiddenAcknowledgement(
                status: reply.value.status, outcome: reply.value.outcome)
              #endif
              completion(reply.value)
            }
            else {
              var failure = VaultRoundHiddenAcknowledgeResult()
              failure.status = 6
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundHiddenAcknowledgement(
                status: failure.status, outcome: failure.outcome)
              #endif
              completion(failure)
            }
          }
        }
      },
      review: { [unowned self] token, deadline, owner, completion in
        self.vault.withStorageOwner(owner) {
          self.vault.reviewSigningRound(token: token, deadline: deadline, completion: completion)
        }
      },
      finish: { [unowned self] review, binding, owner, diagnostics, admitted, completion in
        self.vault.withStorageOwner(owner) {
          self.vault.finishSigningRound(
            review: review, binding: binding,
            admitted: admitted, diagnostics: diagnostics, completion: completion)
        }
      },
      redisplay: { [unowned self] response, deadline, owner, diagnostics, completion in
        self.vault.withStorageOwner(owner) {
          self.vault.redisplaySigningRound(
            response: response, deadline: deadline,
            diagnostics: diagnostics, completion: completion)
        }
      },
      frame: { [unowned self] response, index, metadata, owner, fence, diagnostics, completion in
        self.vault.withStorageOwner(owner) {
          self.vault.signingRoundFrame(response: response, index: index, metadata: metadata,
            fence: fence,
            diagnostics: diagnostics, completion: completion)
        }
      },
      cancelIntake: { [unowned self] scan in
        #if DEBUG
        if let testSigningRoundCancelIntake { return testSigningRoundCancelIntake(scan) }
        #endif
        return self.rustAdmission.transition { vault_round_cancel_intake(scan) }
      },
      drainIntake: { [unowned self] scan, completion in
        let handle = IOSNativeHandle(scan)
        self.settleRound({ admission, first -> UInt32? in
          let status = first ? admission.transition { vault_round_cancel_intake(handle.value) }
            : admission.withPolicyBarrier { vault_round_cancel_intake(handle.value) }
          return status == VaultStatusCode.pending ? nil : status
        }) { handle.close(); completion($0) }
      },
      concealRequest: { [unowned self] token in
        self.rustAdmission.transition { vault_round_conceal_request(token) }
      },
      terminalCancel: { [unowned self] token in
        self.rustAdmission.transition { vault_round_terminal_cancel(token) }
      },
      cancelProtected: { [unowned self] completion in
        self.vault.cancel { cleanup in
          if case .success = cleanup { completion(true) } else { completion(false) }
        }
      },
      clearCamera: { [unowned self] alias in
        self.clearSigningRoundCamera(alias)
      },
      concealDisplay: { [unowned self] displayId in
        self.concealScanResponse(displayId)
      },
      endKeepAwake: { [unowned self] id in _ = self.requestKeepAwake.end(id: id) },
      event: { [unowned self] event in
        self.handleSigningRoundEvent(event)
      }, preparedHandoff: preparedRoundHandoff
    )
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

  /// The first step enters the admission as a transition, which invalidates
  /// queued calls once. Repeats only serialize with other native work.
  private func settleRound<Value>(
    _ step: @escaping (_ admission: IOSRustAdmission, _ first: Bool) -> Value?,
    completion: @escaping (Value) -> Void
  ) {
    let admission = rustAdmission
    var first = true
    IOSNativeSettlement.wait(on: rustQueue, step: {
      defer { first = false }
      return step(admission, first)
    }, completion: completion)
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
    guard lifecycleGate.ticketIfActive() != nil else { return false }
    return cameraAuthorized || (!custodyUnavailable && !cameraAdmissions.hasOwner)
  }

  func requestCameraPermission(reply: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { reply(.failure(.inactive)); return }
    let status = cameraAuthorizationStatus
    if status == .authorized { reply(.success(true)); return }
    guard !custodyUnavailable, !cameraAdmissions.hasOwner else { reply(.failure(.busy)); return }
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
    guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized, !vault.isBusy,
          !vault.hasCleanupFault, !scanAdmissionUnavailable, !hasAccountReveal else { return false }
    guard !addressScans.hasCleanupFault else { return false }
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
      guard !vault.hasCleanupFault,
            !signingRounds.hasCleanupFault,
            !addressScans.hasCleanupFault, !unifiedScans.hasCleanupFault,
            !scanAdmissionFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Unified scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        let code = lifecycleGate.ticketIfActive() == nil || !accountDisplayIsSafe
          ? "vault_inactive" : "vault_camera_permission"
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
      guard !vault.hasCleanupFault, !addressScans.hasCleanupFault, !scanAdmissionFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Address scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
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
      guard !vault.hasCleanupFault, !signingRounds.hasCleanupFault,
            !addressScans.hasCleanupFault, !scanAdmissionFault else {
        result(Self.sharedSpendError(id: id, code: "storage")); return
      }
      let resuming = signingRounds.canStart(id: id)
      let otherCustodyUnavailable = vault.isBusy || storageGate.removalPending ||
        cameraPermission.isPending || scanAdmissionUnavailable || hasAccountReveal ||
        addressScans.hasOwner || addressScans.hasCleanupFault
      guard !otherCustodyUnavailable, !cameraAdmissions.hasOwner,
            (!signingRounds.hasOwner || resuming) else {
        result(Self.sharedSpendError(id: id, code: "busy")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        let code = lifecycleGate.ticketIfActive() == nil || !accountDisplayIsSafe
          ? "inactive" : "camera_permission"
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
      var protectedAdmitted = false
      var approvalRefused = false
      signingRounds.finish(id: request.id, reviewId: request.reviewId, binding: request.binding,
        admitted: {
          protectedAdmitted = true
          self.admitScanApproval()
        }, refused: {
          approvalRefused = true
          self.refuseScanApproval()
        }) { completion in
        switch completion {
        case .failure(let failure):
          if failure == .expired, !protectedAdmitted, !approvalRefused {
            result(Self.flutterError(code: "vault_expired", message: "Approval timed out. Slide to sign again."))
          } else {
            result(Self.sharedSpendError(id: request.id, failure: failure,
              diagnostic: self.signingRounds.diagnostic(id: request.id)))
          }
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
      switch signingRounds.concealResponse(id: request.id, displayId: request.displayId) {
      case .success(let value): result(value)
      case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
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
