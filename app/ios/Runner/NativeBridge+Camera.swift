import Foundation

extension NativeBridge {
  func submitScanFrame(
    admission: IOSCameraAdmission,
    fragment: String,
    completion: @escaping (Data) -> Void
  ) {
    precondition(Thread.isMainThread)
    let handle = admission.handle
    guard let root = cameraStorageOwner(handle), let frameUse = try? root.acquireUse() else {
      completion(IOSQrCameraResponse.error("camera_inactive")); return
    }
    if unifiedScans.ownsHandle(handle) {
      defer { frameUse.close() }
      guard cameraAdmissions.isActive(admission), cameraCanStart(handle),
            admission.purpose == .unified else {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let status: String
      switch unifiedScans.receive(handle: handle, fragment: fragment) {
      case .unsupported: status = "unifiedUnsupported"
      case .candidate: status = "unifiedCandidate"
      case .inactive:
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      completion(Self.jsonData(["ok": true, "handle": handle, "status": status])!)
      return
    }
    if admission.purpose == .receiveAddress {
      defer { frameUse.close() }
      guard cameraAdmissions.isActive(admission), cameraCanStart(handle) else {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let accepted = addressScans.acceptCandidate(handle, text: fragment) { self.cameraAdmissions.complete(admission) }
      if !accepted, !cameraAdmissions.isActive(admission) {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      completion(Self.jsonData(["ok": true, "handle": handle, "status": accepted ? "addressAccepted" : "addressInvalid"])!)
      return
    }
    if signingRounds.ownsHandle(handle) {
      guard IOSQrFrameValidator.isValidFragment(fragment),
            cameraAdmissions.isActive(admission), cameraCanStart(handle),
            let ticket = lifecycleGate.ticketIfActive(),
            let token = signingRounds.token(for: handle) else {
        frameUse.close(); completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let bytes = Array(fragment.utf8)
      let admissionTicket = rustAdmission.ticket()
      let scanHandle = IOSNativeHandle(token)
      rustQueue.async {
        let reply: IOSNativeHandle<VaultRoundScanResult>? = self.rustAdmission.dispatch(admissionTicket) {
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.cameraAdmissions.isActive(admission) else { return nil }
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
          let retained = frameUse.isCurrent && self.rustAdmission.isCurrent(admissionTicket) &&
            self.cameraAdmissions.isActive(admission)
          if retained, reply == nil, !self.lifecycleGate.isCurrent(ticket),
             self.signingRounds.canPauseCamera(handle) {
            completion(IOSQrCameraResponse.error("camera_inactive")); return
          }
          guard retained, let reply, let value = self.signingRounds.acceptFrame(reply.value, handle: handle),
                let response = Self.jsonData(value),
                IOSQrCameraResponse.classify(response) != .invalid else {
            self.releaseCamera(admission)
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

  func reserveCamera(viewId: Int64, handle: String) -> IOSCameraAdmission? {
    precondition(Thread.isMainThread)
    guard cameraCanStart(handle) else { return nil }
    return cameraAdmissions.reserve(viewId: viewId, handle: handle)
  }

  private func cameraStorageOwner(_ handle: String) -> IOSVaultStorageGate.Owner? {
    unifiedScans.storageOwner(for: handle) ?? signingRounds.storageOwner(for: handle) ?? addressScans.storageOwner(for: handle)
  }

  func acquireCameraUse(_ admission: IOSCameraAdmission) -> IOSVaultStorageGate.Use? {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission), cameraCanStart(admission.handle),
          let root = cameraStorageOwner(admission.handle) else { return nil }
    return try? root.acquireUse()
  }

  func attachCamera(
    _ admission: IOSCameraAdmission,
    close: @escaping () -> Void,
    prepareTransfer: ((IOSCameraAdmission) -> (() -> Bool)?)? = nil,
    transferPreflight: ((IOSCameraAdmission) -> Bool)? = nil,
    transferred: ((IOSCameraAdmission) -> Void)? = nil,
    terminalClose: ((@escaping (Bool) -> Void) -> Void)? = nil,
    releaseCaptureRoot: ((IOSStableCaptureIdentity) -> Bool)? = nil
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraCanStart(admission.handle) else { return false }
    return cameraAdmissions.attach(
      admission, close: close, prepareTransfer: prepareTransfer,
      transferPreflight: transferPreflight,
      transferred: transferred,
      terminalClose: terminalClose,
      releaseCaptureRoot: releaseCaptureRoot)
  }

  func unifiedCaptureSource(_ admission: IOSCameraAdmission) -> IOSCaptureConsumer? {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return nil }
    return unifiedScans.captureSource(for: admission)
  }

  func installUnifiedCapture(
    _ record: IOSCaptureCleanupRecord,
    admission: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.installCapture(record, admission: admission)
  }

  @discardableResult
  func failUnifiedCaptureInstallation(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.quarantine(admission) else { return false }
    return unifiedScans.captureInstallationFailed(admission)
  }

  @discardableResult
  func quarantineUnifiedCapture(_ admission: IOSCameraAdmission) -> Bool {
    return cameraAdmissions.quarantine(admission)
  }

  @discardableResult
  func reportUnifiedCaptureCleanupFailure(
    _ record: IOSCaptureCleanupRecord
  ) -> Bool {
    precondition(Thread.isMainThread)
    return unifiedScans.captureCleanupFailed(record)
  }

  func prepareUnifiedAddressCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.prepareTerminalAddressCapture(admission)
  }

  func closeUnifiedCamera(
    _ admission: IOSCameraAdmission,
    completion: @escaping (IOSUnifiedCaptureStop?) -> Void
  ) -> Bool {
    precondition(Thread.isMainThread)
    return cameraAdmissions.closeUnified(admission) { stopped in
      guard stopped else {
        completion(nil)
        return
      }
      completion(IOSUnifiedCaptureStop(handle: admission.handle, admission: admission))
    }
  }

  func canStartCamera(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return cameraAdmissions.isActive(admission) && cameraCanStart(admission.handle)
  }

  /// Read-only presentation metadata. This never grants camera ingress/work,
  /// authentication, ownership, acceptance, hidden receipts or cleanup authority.
  func isCameraPresentationCurrent(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return lifecycleGate.ticketIfActive() != nil && accountDisplayIsSafe &&
      cameraAdmissions.isActive(admission) && cameraStorageOwner(admission.handle)?.isCurrent == true
  }

  func canAcceptTransferredCamera(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission,
    paused: Bool = false
  ) -> Bool {
    precondition(Thread.isMainThread)
    return source.purpose == .unified && selected.purpose == .requestReview &&
      source.token == selected.token && source.viewId == selected.viewId &&
      source.generation == selected.generation && source.handle != selected.handle &&
      cameraAdmissions.isActive(source) && canTransferSigningCamera(selected, paused: paused)
  }

  // Transfer of a paused camera changes ownership only. It cannot authorize
  // starting a session or delivering a frame under the cover.
  func canTransferSigningCamera(_ selected: IOSCameraAdmission, paused: Bool) -> Bool {
    if paused && !lifecycleGate.foregroundActive {
      return selected.purpose == .requestReview && signingRounds.canPauseCamera(selected.handle)
    }
    return cameraCanStart(selected.handle)
  }

  /// A frame refused by transient inactivity keeps a retained unified or
  /// multi-frame signing capture paused instead of ending it.
  func shouldRetainPausedCamera(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    switch admission.purpose {
    case .unified: return unifiedScans.canPauseCamera(admission.handle)
    case .requestReview: return signingRounds.canPauseCamera(admission.handle)
    case .receiveAddress: return false
    }
  }

  func confirmAddressCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return admission.purpose == .receiveAddress && addressScans.cameraStopped(admission.handle)
  }

  func confirmSharedSpendCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    if admission.purpose == .requestReview, signingRounds.ownsHandle(admission.handle),
       let token = signingRounds.token(for: admission.handle) {
      var native = rustAdmission.transition { vault_round_camera_stopped(token) }
      defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
      return signingRounds.cameraStopped(handle: admission.handle, result: native) {
        if self.unifiedScans.selectedCaptureClosed(handle: admission.handle) {
          return true
        }
        return self.cameraAdmissions.complete(admission)
      }
    }
    return false
  }

  func registerScanPreviewCameraWork(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    let id = admission.purpose == .unified ? unifiedScans.currentId : signingRounds.id(for: admission.handle)
    // This handoff belongs to unified intake and its selected signing route.
    guard let id else { return true }
    return scanPreviewPresentation.registerCameraWork(id: id, admission: admission)
  }

  func scanPreviewCameraClosing(_ admission: IOSCameraAdmission) {
    scanPreviewPresentation.cameraClosing(admission)
  }

  func retainScanPreviewCameraForSelection(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.retainCameraWorkForSelection(admission)
  }

  func unifiedCandidateRequiresTerminalClose(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.candidateRequiresTerminalClose(admission)
  }

  func confirmUnifiedCameraFenced(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.cameraFenced(admission)
  }

  func scanPreviewCameraTransferred(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.transferCameraWork(source, to: selected)
  }

  func canTransferScanPreviewCamera(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.canTransferCameraWork(source, to: selected)
  }

  func scanPreviewCameraDrained(_ admission: IOSCameraAdmission) {
    scanPreviewPresentation.cameraDrained(admission)
    notifyPrivacyCoverMayBeRemovedIfSafe()
  }

  func confirmUnifiedCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return unifiedScans.cameraStopped(admission)
  }

  @discardableResult
  func rejectSharedSpendCameraResource(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    if admission.purpose == .requestReview, cameraAdmissions.isActive(admission),
       lifecycleGate.ticketIfActive() != nil, signingRounds.ownsHandle(admission.handle),
       let id = signingRounds.id(for: admission.handle) {
      signingRounds.cancelHandle(id: id, handle: admission.handle)
      return true
    }
    return false
  }

  func releaseCamera(_ admission: IOSCameraAdmission) {
    precondition(Thread.isMainThread)
    let selected = unifiedScans.ownsSelectedCapture(handle: admission.handle)
    guard IOSUnifiedSelectedCameraAdmission.release(
      admission, ownsSelectedCapture: selected, registry: cameraAdmissions
    ) else { return }
    if unifiedScans.ownsHandle(admission.handle) {
      unifiedScans.cancelHandle(admission.handle)
    } else if signingRounds.ownsHandle(admission.handle) {
      if let id = signingRounds.id(for: admission.handle) {
        signingRounds.cancelHandle(id: id, handle: admission.handle)
      }
    } else if addressScans.ownsHandle(admission.handle) { addressScans.cancelHandle(admission.handle) }
  }

  @discardableResult
  func cancelUnifiedCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard admission.purpose == .unified,
          cameraAdmissions.isActive(admission),
          unifiedScans.ownsHandle(admission.handle) else { return false }
    unifiedScans.cancelHandle(admission.handle)
    return true
  }

  @discardableResult
  func cancelUnifiedSelectedCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard admission.purpose == .requestReview,
          cameraAdmissions.isActive(admission),
          unifiedScans.ownsSelectedCapture(handle: admission.handle),
          let id = signingRounds.id(for: admission.handle) else { return false }
    signingRounds.cancelHandle(id: id, handle: admission.handle)
    return true
  }
}
