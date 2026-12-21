import Foundation

extension NativeBridge {
  /// Thin S8d frame relay over Rust `vault_camera_frame`. Rust owns bounds,
  /// normalization, purpose-specific non-ASCII/oversize rules, duplicate
  /// suppression, epoch gating, fatal classification and the delivery claim.
  func submitScanFrame(
    cameraId: UInt64,
    consumerEpoch: UInt64,
    handle: String,
    fragment: String,
    completion: @escaping (Data, UInt64) -> Void
  ) {
    submitScanFrameBytes(
      cameraId: cameraId,
      consumerEpoch: consumerEpoch,
      handle: handle,
      fragment: Data(fragment.utf8),
      completion: completion
    )
  }

  func submitScanFrameBytes(
    cameraId: UInt64,
    consumerEpoch: UInt64,
    handle: String,
    fragment: Data,
    completion: @escaping (Data, UInt64) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard accountDisplayIsSafe, cameraAuthorized else {
      completion(IOSQrCameraResponse.error("camera_inactive"), 0); return
    }
    guard let root = cameraStorageOwner(handle), let frameUse = try? root.acquireUse() else {
      completion(IOSQrCameraResponse.error("camera_inactive"), 0); return
    }
    let admissionTicket = rustAdmission.ticket()
    rustQueue.async {
      var bytes = Array(fragment)
      defer { bytes.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) } }
      let frame: VaultCameraFrameResult? = self.rustAdmission.dispatch(admissionTicket) {
        guard frameUse.isCurrent else { return nil }
        return bytes.withUnsafeBufferPointer {
          vault_camera_frame(cameraId, consumerEpoch, $0.baseAddress, $0.count)
        }
      } ?? nil
      DispatchQueue.main.async {
        defer { frameUse.close() }
        guard let frame else {
          completion(IOSQrCameraResponse.error("camera_inactive"), 0); return
        }
        let claim = frame.claim
        self.cameraApplyResult(VaultLifecycleResult(
          status: frame.status, effects: frame.effects, dirty_owners: frame.dirty_owners, reply: frame.reply,
          flags: frame.flags, ticket: frame.ticket, wake_ms: frame.wake_ms))
        guard frame.status == 0 else {
          self.finishScanFrame(cameraId: cameraId, claim: claim, delivered: false)
          completion(IOSQrCameraResponse.error("camera_native"), 0)
          return
        }
        switch frame.outcome {
        case VAULT_CAMERA_FRAME_IGNORED, VAULT_CAMERA_FRAME_DUPLICATE, VAULT_CAMERA_FRAME_BUSY:
          completion(Data(), claim)
        case VAULT_CAMERA_FRAME_PAUSED:
          completion(IOSQrCameraResponse.unifiedPaused(handle: handle), claim)
        case VAULT_CAMERA_FRAME_UNSUPPORTED:
          completion(Self.jsonData(["ok": true, "handle": handle, "status": "unifiedUnsupported"]) ?? Data(), claim)
        case VAULT_CAMERA_FRAME_FATAL:
          switch frame.error {
          case VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT:
            _ = self.rejectSharedSpendCameraResource(cameraId: cameraId, handle: handle)
            completion(IOSQrCameraResponse.error("camera_resource_limit"), claim)
          case VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME:
            completion(IOSQrCameraResponse.error("camera_invalid_frame"), claim)
          default:
            completion(IOSQrCameraResponse.error("camera_native"), claim)
          }
        case VAULT_CAMERA_FRAME_PROGRESS, VAULT_CAMERA_FRAME_TERMINAL, VAULT_CAMERA_FRAME_ERROR:
          switch frame.purpose {
          case VAULT_CAMERA_PURPOSE_UNIFIED:
            let status = frame.outcome == VAULT_CAMERA_FRAME_TERMINAL
              ? "unifiedCandidate" : "unifiedUnsupported"
            completion(Self.jsonData(["ok": true, "handle": handle, "status": status]) ?? Data(), claim)
          case VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS:
            let status = frame.outcome == VAULT_CAMERA_FRAME_TERMINAL
              ? "addressAccepted" : "addressInvalid"
            completion(Self.jsonData(["ok": true, "handle": handle, "status": status]) ?? Data(), claim)
          case VAULT_CAMERA_PURPOSE_REQUEST_REVIEW:
            guard let value = self.signingRounds.acceptCameraFrame(frame, handle: handle),
                  let response = Self.jsonData(value),
                  IOSQrCameraResponse.classify(response) != .invalid else {
              completion(IOSQrCameraResponse.error("camera_native"), claim); return
            }
            completion(response, claim)
          default:
            completion(Data(), claim)
          }
        default:
          completion(IOSQrCameraResponse.error("camera_native"), claim)
        }
      }
    }
  }

  /// Acknowledges an exact nonzero S8d delivery claim once after emission.
  func finishScanFrame(cameraId: UInt64, claim: UInt64, delivered: Bool) {
    guard claim != 0 else { return }
    let status = vault_camera_frame_delivered(
      cameraId, claim,
      delivered ? VAULT_CAMERA_FRAME_DELIVERY_DELIVERED : VAULT_CAMERA_FRAME_DELIVERY_FAILED)
    checkCameraStatus(status, delivery: true)
  }

  /// Physical storage root paired with a camera scan handle.
  func cameraStorageOwner(_ handle: String) -> IOSVaultStorageGate.Owner? {
    unifiedScans.storageOwner(for: handle) ?? signingRounds.storageOwner(for: handle) ?? addressScans.storageOwner(for: handle)
  }

  /// Work ticket used by the Rust camera reservation for this scan view.
  func cameraWorkTicket(forHandle handle: String) -> UInt64? {
    if let ticket = addressScans.workTicket(forHandle: handle) { return ticket }
    if let ticket = unifiedScans.workTicket(forHandle: handle) { return ticket }
    if let ticket = signingRounds.workTicket(forHandle: handle) { return ticket }
    return nil
  }

  func cameraCanAdmitReservation(handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil,
          accountDisplayIsSafe, cameraAuthorized,
          admissionFailure(VAULT_ADMIT_CAMERA) == nil else { return false }
    return cameraStorageOwner(handle) != nil
  }

  /// Read-only presentation metadata. This grants no camera ingress or cleanup
  /// authority; Rust owns both.
  func isCameraPresentationCurrent(cameraId: UInt64, handle: String) -> Bool {
    precondition(Thread.isMainThread)
    return lifecycleGate.ticketIfActive() != nil && accountDisplayIsSafe &&
      cameraAdapter.isCurrent(cameraId) && cameraStorageOwner(handle)?.isCurrent == true
  }

  func cameraRefused(ownerTicket: UInt64, refusal: UInt32) {
    precondition(Thread.isMainThread)
    guard let lease = cameraAdapter.lease(ownerTicket: ownerTicket) else { return }
    let failure: IOSVaultFailure = refusal == 5 ? .expired : .unavailable
    switch lease.purpose {
    case VAULT_CAMERA_PURPOSE_UNIFIED:
      unifiedScans.cameraFailed(ownerTicket: ownerTicket, failure: failure)
    case VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS:
      addressScans.cancelHandle(lease.handle)
    default:
      if let id = signingRounds.id(for: lease.handle) {
        signingRounds.cancelHandle(id: id, handle: lease.handle)
      }
    }
  }

  func rejectSharedSpendCameraResource(cameraId: UInt64, handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let lease = cameraAdapter.lease, lease.cameraId == cameraId,
          lease.isRequestReview, lifecycleGate.ticketIfActive() != nil,
          signingRounds.ownsHandle(handle), let id = signingRounds.id(for: handle) else {
      return false
    }
    signingRounds.cancelHandle(id: id, handle: handle)
    return true
  }
}

// MARK: - Camera lifecycle relay from the process adapter

extension NativeBridge {
  func cameraDidReportCaptureClosed(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    _ = addressScans.cameraCaptureClosed(ownerTicket: ownerTicket)
    unifiedScans.cameraClosed(ownerTicket: ownerTicket)
    // A ready unified adoption is still in TRANSFERRING and reports its own
    // result scanReady in the adopt reply; only later round frames publish here.
    if !unifiedScans.isTransferring(ownerTicket: ownerTicket) {
      _ = signingRounds.cameraCaptureClosed(ownerTicket: ownerTicket)
    }
  }

  func cameraDidReportFenced(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    unifiedScans.cameraQuiet(ownerTicket: ownerTicket)
  }

  func cameraDidReleaseHost(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    notifyPrivacyCoverMayBeRemovedIfSafe()
  }

  func cameraDidObserveCleanupFault(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    if unifiedScans.operation?.ticket == ownerTicket { unifiedScans.markCleanupFault() }
    if let root = cameraStorageOwnerByTicket(ownerTicket) { root.block() }
    if let root = cameraStorageOwnerByTicket(ownerTicket) { retireScanRootForCleanup(root) }
  }

  private func cameraStorageOwnerByTicket(_ ticket: UInt64) -> IOSVaultStorageGate.Owner? {
    if let root = unifiedScans.operation?.storageOwner, unifiedScans.operation?.ticket == ticket { return root }
    if let root = signingRounds.operation?.storageOwner,
       root.privateWork?.ticket == ticket { return root }
    if let root = addressScans.ownerRoot(forTicket: ticket) { return root }
    return nil
  }

  private func retireScanRootForCleanup(_ root: IOSVaultStorageGate.Owner) {
    revokeQrKeepAwake()
    revokeUnifiedScan()
    signingRounds.interrupt()
    addressScans.interrupt()
  }
}
