import Foundation

extension NativeBridge {
  /// Thin frame relay for the S8d scan paths. Rust's explicit frame reply is
  /// authoritative for this call; a later live snapshot read never replaces it.
  func submitScanFrame(
    cameraId: UInt64,
    handle: String,
    fragment: String,
    completion: @escaping (Data) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard accountDisplayIsSafe, cameraAuthorized else {
      completion(IOSQrCameraResponse.error("camera_inactive")); return
    }
    guard let root = cameraStorageOwner(handle), let frameUse = try? root.acquireUse() else {
      completion(IOSQrCameraResponse.error("camera_inactive")); return
    }
    if unifiedScans.ownsHandle(handle) {
      defer { frameUse.close() }
      switch unifiedScans.receive(handle: handle, fragment: fragment) {
      case .paused:
        completion(IOSQrCameraResponse.unifiedPaused(handle: handle)); return
      case .inactive:
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      case .unsupported:
        completion(Self.jsonData(["ok": true, "handle": handle, "status": "unifiedUnsupported"])!)
        return
      case .candidate:
        completion(Self.jsonData(["ok": true, "handle": handle, "status": "unifiedCandidate"])!)
        return
      }
    }
    if addressScans.ownsHandle(handle) {
      defer { frameUse.close() }
      switch addressScans.acceptCandidate(handle, text: fragment) {
      case .accepted:
        completion(Self.jsonData(["ok": true, "handle": handle, "status": "addressAccepted"])!)
      case .invalid:
        completion(Self.jsonData(["ok": true, "handle": handle, "status": "addressInvalid"])!)
      case .inactive:
        completion(IOSQrCameraResponse.error("camera_inactive"))
      }
      return
    }
    if signingRounds.ownsHandle(handle) {
      guard IOSQrFrameValidator.isValidFragment(fragment),
            let ticket = lifecycleGate.ticketIfActive(),
            let token = signingRounds.token(for: handle) else {
        frameUse.close(); completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let bytes = Array(fragment.utf8)
      let admissionTicket = rustAdmission.ticket()
      let scanHandle = IOSNativeHandle(token)
      rustQueue.async {
        let reply: IOSNativeHandle<VaultRoundScanResult>? = self.rustAdmission.dispatch(admissionTicket) {
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket) else { return nil }
          var scan = bytes.withUnsafeBufferPointer {
            vault_round_scan_frame(scanHandle.value, $0.baseAddress, $0.count)
          }
          defer { withUnsafeMutableBytes(of: &scan) { IOSSharedSpendBytes.erase($0) } }
          return IOSNativeHandle(scan)
        } ?? nil
        scanHandle.close()
        DispatchQueue.main.async {
          defer { reply?.close(); frameUse.close() }
          // A frame already consumed by Rust must advance this exact scanner
          // even under cover. A skipped dispatch can be scanned again.
          let retained = frameUse.isCurrent && self.rustAdmission.isCurrent(admissionTicket)
          if retained, reply == nil, !self.lifecycleGate.isCurrent(ticket),
             self.signingRounds.canPauseCamera(handle) {
            completion(IOSQrCameraResponse.unifiedPaused(handle: handle)); return
          }
          guard retained, let reply else {
            completion(IOSQrCameraResponse.error("camera_inactive")); return
          }
          if reply.value.frame_reply == VAULT_CAMERA_FRAME_PAUSED {
            completion(IOSQrCameraResponse.unifiedPaused(handle: handle)); return
          }
          if reply.value.frame_reply == VAULT_CAMERA_FRAME_IGNORED {
            completion(IOSQrCameraResponse.error("camera_inactive")); return
          }
          guard let value = self.signingRounds.acceptFrame(reply.value, handle: handle),
                let response = Self.jsonData(value),
                IOSQrCameraResponse.classify(response) != .invalid else {
            completion(IOSQrCameraResponse.error("camera_native")); return
          }
          completion(response)
        }
      }
      return
    }
    frameUse.close()
    completion(IOSQrCameraResponse.error("camera_inactive"))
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
