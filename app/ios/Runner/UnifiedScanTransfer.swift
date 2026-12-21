import CoreFoundation
import Foundation

// OS alias and preview adaptation for one unified scan. Rust decides every
// classification, mailbox, selection and retirement transition; native reads
// snapshot/refusal/actions, relays explicit frame replies and camera facts.
extension IOSUnifiedScanCoordinator {
  func ownsHandle(_ alias: String) -> Bool { operation?.alias == alias }
  func workTicket(forHandle alias: String) -> UInt64? {
    guard let current = operation, current.alias == alias else { return nil }
    return current.ticket
  }

  func ownsSelected(_ selection: IOSUnifiedScanCommand.Selection) -> Bool {
    guard let current = operation, current.selection == selection else { return false }
    let phase = snapshot(current.ticket).phase
    return phase == VAULT_UNIFIED_PHASE_HANDOFF || phase == VAULT_UNIFIED_PHASE_PASSIVE
  }

  func storageOwner(for alias: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.alias == alias,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }

  func start(id: String, purpose: IOSUnifiedScanCommand.Purpose) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard IOSUnifiedScanCommand.identity(id) != nil else { return .failure(.invalidInput) }
    guard !hasCleanupFault, operation == nil else { return .failure(.busy) }
    guard foreground() else { return .failure(.inactive) }
    guard let alias = IOSUnifiedScanCommand.identity(makeAlias()) else { return .failure(.native) }
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { return .failure((error as? IOSVaultFailure) ?? .storage) }
    guard let registration = workEffects.bind(VAULT_WORK_UNIFIED_SCAN, root: root,
      protect: { [weak self, weak root] in
        self?.markCleanupFault()
        if let root { root.block(); self?.retireRoot(root) }
      },
      retire: { [weak self, weak root] _ in if let root { self?.retireRoot(root) } }) else {
      root.close(); return .failure(.busy)
    }
    if nextGeneration == Int64.max {
      markCleanupFault(); root.close(); return .failure(.storage)
    }
    nextGeneration += 1
    let current = Operation(id: id, alias: alias, generation: nextGeneration,
      ticket: registration.ticket, storageOwner: root)
    selectedRequest = nil; operation = current
    let started = sendEvent(VAULT_LIFECYCLE_UNIFIED_SCAN_START, current,
                            extra: purpose == .address ? VAULT_FACT_ADDRESS_ONLY : 0)
    if started.status != 0 {
      operation = nil; root.close()
      return .failure(VaultNativeStatusTable.vaultBeginRejectionFailure(started.status)
        ?? VaultNativeStatusTable.unifiedFailure(started.status))
    }
    guard operation === current else { return .failure(.busy) }
    // Rust registered the camera slot internally during flow start; keep-awake
    // now follows the flow start reply rather than a retired register effect.
    keepAwake(current.id, true)
    return .success(["version": 1, "id": id, "handle": alias, "generation": current.generation, "phase": "scanning"])
  }

  /// Explicit Rust frame reply decides acceptance; effect bits and a later
  /// live snapshot never re-decide whether this call won.
  func receive(handle: String, fragment: String) -> IntakeResult {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == handle,
          current.storageOwner.isCurrent else { return .inactive }
    var bytes = Array(fragment.utf8)
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let result = applyFragment(current.ticket, bytes)
    guard result.status == 0 else { return .inactive }
    switch result.reply {
    case VAULT_CAMERA_FRAME_IGNORED: return .inactive
    case VAULT_CAMERA_FRAME_PAUSED: return .paused
    case VAULT_CAMERA_FRAME_PROGRESS: return .unsupported
    case VAULT_CAMERA_FRAME_TERMINAL:
      let state = snapshot(current.ticket)
      return state.kind == VAULT_UNIFIED_KIND_REQUEST || state.kind == VAULT_UNIFIED_KIND_ADDRESS
        ? .candidate : .inactive
    default: return .inactive
    }
  }

  /// Handles Dart's `adoptUnifiedScan` command: transfers the Rust-owned
  /// candidate into the selected address or round owner.
  func acknowledgeHidden(
    _ command: IOSUnifiedScanCommand,
    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let current = matches(command) else { completion(.failure(.cancelled)); return }
    guard !current.adoptRunning else { completion(.failure(.busy)); return }
    let state = snapshot(current.ticket)
    guard state.phase == VAULT_UNIFIED_PHASE_CANDIDATE else { completion(.failure(.cancelled)); return }
    let selection: IOSUnifiedScanCommand.Selection
    switch state.kind {
    case VAULT_UNIFIED_KIND_ADDRESS: selection = .address
    case VAULT_UNIFIED_KIND_REQUEST: selection = .request
    default: completion(.failure(.storage)); return
    }
    current.selection = selection
    current.adoptRunning = true
    current.adoptCompletion = completion
    if selection == .address {
      adoptAddressNative(current.ticket) { [weak self] status in
        self?.onMain { self?.finishAddressAdopt(current, status) }
      }
    } else {
      adoptRoundNative(current.ticket) { [weak self] result in
        self?.onMain { self?.finishRoundAdopt(current, result) }
      }
    }
  }

  private func reportWorkFailure(_ current: Operation, _ status: UInt32,
                                 reportStatus: Bool) {
    if reportStatus {
      let failure = VaultNativeStatusTable.unifiedFailure(status)
      if failure == .storage { markCleanupFault(current) }
      if snapshot(current.ticket).phase < VAULT_UNIFIED_PHASE_CLOSING {
        _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED, current, fault: failure == .storage)
      }
    } else {
      markCleanupFault(current)
      if snapshot(current.ticket).phase < VAULT_UNIFIED_PHASE_CLOSING {
        _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED, current, fault: true)
      }
    }
  }

  private func finishAdopt(_ current: Operation, _ failure: IOSVaultFailure,
                           flowFailure: Bool = false) {
    current.adoptRunning = false
    let completion = current.adoptCompletion
    current.adoptCompletion = nil
    if operation === current, flowFailure {
      if failure == .storage { markCleanupFault(current) }
      if snapshot(current.ticket).phase < VAULT_UNIFIED_PHASE_CLOSING {
        _ = applyFlowFailure(current, failure)
      }
    }
    completion?(.failure(failure))
  }

  private func finishAddressAdopt(_ current: Operation, _ status: UInt32?) {
    guard operation === current, current.adoptRunning else {
      finishAdopt(current, .cancelled); return
    }
    guard let status else { finishAdopt(current, .cancelled, flowFailure: true); return }
    if status != 0 {
      let failure = VaultNativeStatusTable.unifiedFailure(status)
      reportWorkFailure(current, status, reportStatus: true)
      finishAdopt(current, failure); return
    }
    guard snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING else {
      finishAdopt(current, .cancelled, flowFailure: true); return
    }
    switch adoptAddress(current.id, 0, current.storageOwner, { _ in
          // Address selection has no live camera ingress to bind.
          true
        }) {
    case .failure(let failure): finishAdopt(current, failure, flowFailure: true)
    case .success(let session):
      guard let selected = IOSUnifiedScanCommand.identity(session["handle"]),
            selected != current.alias else {
        finishAdopt(current, .storage, flowFailure: true); return
      }
      finishAdoptSelection(current, selection: .address, selectedHandle: selected, session: session)
    }
  }

  private func discardRoundScan(_ result: VaultRoundScanResult) {
    guard Self.nonzero(result.scan) else { return }
    _ = vault_round_cancel_intake(result.scan)
  }

  private func finishRoundAdopt(_ current: Operation, _ result: VaultRoundScanResult?) {
    guard operation === current, current.adoptRunning else {
      if let result { discardRoundScan(result) }
      finishAdopt(current, .cancelled); return
    }
    guard let result else { finishAdopt(current, .cancelled, flowFailure: true); return }
    if !Self.nonzero(result.scan) {
      let valid = VaultNativeStatusTable.unifiedPacketStatuses.contains(result.status) &&
        result.status != 0 && result.unique_fragments == 0 &&
        result.expected_fragments == 0 && result.frame_state == 0
      if valid {
        let failure = VaultNativeStatusTable.unifiedFailure(result.status)
        reportWorkFailure(current, result.status, reportStatus: true)
        finishAdopt(current, failure)
      } else {
        reportWorkFailure(current, 0, reportStatus: false)
        finishAdopt(current, .storage)
      }
      return
    }
    let ready = result.status == 0 && result.frame_state == 3
    let partial = result.status == VaultStatusCode.pending &&
      (result.frame_state == 1 || result.frame_state == 2)
    guard ready || partial else {
      if snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING {
        reportWorkFailure(current, 0, reportStatus: false); finishAdopt(current, .storage)
      } else { discardRoundScan(result); finishAdopt(current, .cancelled) }
      return
    }
    guard snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING else {
      discardRoundScan(result); finishAdopt(current, .cancelled); return
    }
    guard let selectedHandle = prepareRoundHandle() else {
      discardRoundScan(result)
      reportWorkFailure(current, 0, reportStatus: false); finishAdopt(current, .storage); return
    }
    var adoptedSession: [String: Any]?
    func adoptNow() -> Bool {
      switch adoptRound(current.id, result, current.storageOwner, selectedHandle) {
      case .failure(let failure):
        discardRoundScan(result)
        finishAdopt(current, failure, flowFailure: true); return false
      case .success(let selected):
        guard let handle = IOSUnifiedScanCommand.identity(selected.session["handle"]),
              handle == selectedHandle else {
          discardRoundScan(result)
          finishAdopt(current, .storage, flowFailure: true); return false
        }
        adoptedSession = selected.session
        return true
      }
    }
    if !ready {
      guard adoptNow(), let session = adoptedSession else { return }
      finishAdoptSelection(current, selection: .request, selectedHandle: selectedHandle,
        session: session)
      return
    }
    // Single-part ready adoption: adopt the round first so its scan binds to
    // this camera, then stop the physical capture and report event 64. Rust
    // moves the round AwaitingCameraStop -> AwaitingHiddenAcknowledgement in
    // that same call; the selected request mailbox becomes ready from event 64.
    guard adoptNow() else { return }
    closeCameraForTerminalFrame(current.ticket) { [weak self] ok in
      guard let self else { return }
      self.onMain {
        guard self.operation === current, current.adoptRunning else { return }
        guard ok else {
          self.discardRoundScan(result)
          self.finishAdopt(current, .storage, flowFailure: true); return
        }
        guard self.verifyRoundAwaitingHidden(selectedHandle, false) else {
          self.discardRoundScan(result)
          self.finishAdopt(current, .storage, flowFailure: true); return
        }
        guard let session = adoptedSession else {
          self.finishAdopt(current, .cancelled); return
        }
        self.finishAdoptSelection(current, selection: .request,
          selectedHandle: selectedHandle, session: session)
      }
    }
  }

  private func validSession(_ current: Operation, _ session: [String: Any],
                            selection: IOSUnifiedScanCommand.Selection) -> Bool {
    let keys: Set<String> = selection == .address
      ? ["version", "id", "handle"]
      : ["version", "id", "handle", "phase", "replacementCandidate", "signingRound"]
    return Set(session.keys) == keys && session["version"] as? Int == 1 &&
      session["id"] as? String == current.id &&
      (selection == .address || (session["phase"] as? String == "scanning" &&
        session["replacementCandidate"] as? Bool == false && session["signingRound"] as? Bool == true))
  }

  private func finishAdoptSelection(
    _ current: Operation, selection: IOSUnifiedScanCommand.Selection,
    selectedHandle: String, session: [String: Any]
  ) {
    guard operation === current, current.adoptRunning else { return }
    guard validSession(current, session, selection: selection) else {
      current.selectedHandle = selectedHandle
      finishAdopt(current, .storage, flowFailure: true); return
    }
    current.selectedHandle = selectedHandle
    selectedPresentation = SelectedPresentationInfo(
      id: current.id, handle: selectedHandle, selection: selection, ticket: current.ticket)
    if selection == .request {
      selectedRequest = SelectedRequestInfo(ticket: current.ticket, id: current.id,
        handle: selectedHandle)
    }
    current.adoptRunning = false
    let selectedResult = sendEvent(VAULT_LIFECYCLE_UNIFIED_SELECTED, current)
    // The reply, not a second phase query, decides whether a pending close won.
    guard selectedResult.status == 0,
          selectedResult.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE == 0 else {
      let failure = current.pendingFailure ?? .cancelled
      let completion = current.adoptCompletion
      current.adoptCompletion = nil
      if snapshot(current.ticket).phase < VAULT_UNIFIED_PHASE_CLOSING { _ = applyFlowFailure(current, failure) }
      completion?(.failure(failure)); return
    }
    let completion = current.adoptCompletion
    current.adoptCompletion = nil
    let post = snapshot(current.ticket)
    var reply: [String: Any] = [
      "version": 1, "id": current.id, "handle": current.alias,
      "generation": current.generation, "selection": selection.rawValue, "session": session,
    ]
    if selection == .request {
      reply["requestState"] = post.flags & VAULT_FLOW_FLAG_MAILBOX_READY != 0
        ? "scanReady" : "scanning"
      reply["progress"] = [
        "uniqueFragments": post.unique_fragments, "expectedFragments": post.expected_fragments,
      ]
    }
    completion?(.success(reply))
  }

  func acknowledgeSelection(_ command: IOSUnifiedScanCommand) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, let current = matches(command), !current.adoptRunning,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_HANDOFF,
          let selectedHandle = command.selectedHandle, let selection = command.selection,
          current.selection == selection, current.selectedHandle == selectedHandle else {
      return .failure(.cancelled)
    }
    guard sendEvent(VAULT_LIFECYCLE_UNIFIED_SELECTION_SEEN, current).status == 0 else {
      return .failure(.storage)
    }
    openCameraIngress(current.ticket)
    // The selected request owns its own wake grant, even while scanning.
    keepAwake(current.id, false)
    selectedPresentation = SelectedPresentationInfo(
      id: current.id, handle: selectedHandle, selection: selection, ticket: current.ticket)
    current.selectedHandle = nil
    operation = nil
    return .success(["version": 1, "id": current.id, "handle": current.alias,
                     "generation": current.generation, "status": "adopted"])
  }

  func acknowledgePresentation(
    _ command: IOSScanPresentationCommand, onReleased: @escaping () -> Void
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard let selection = IOSUnifiedScanCommand.Selection(rawValue: command.selection),
          let info = selectedPresentation, info.id == command.id,
          info.selection == selection, info.handle == command.handle else { return false }
    // Flutter has now hidden the exact selected preview. A cancellation before
    // selection ACK still owns the unified flow. Finish it before releasing
    // the camera, whose last storage use can end the shared Rust ticket.
    let current = operation.flatMap { $0.ticket == info.ticket && $0.id == info.id ? $0 : nil }
    let phase = current.map { snapshot($0.ticket).phase }
    let cancelling = phase == VAULT_UNIFIED_PHASE_CLOSING || phase == VAULT_UNIFIED_PHASE_DRAINED
    if let current, cancelling {
      current.hidden = true
      guard sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, current).status == 0 else {
        markCleanupFault(current)
        return false
      }
      // finalizeClosed owns mailbox retirement and storage release, including
      // when the selected owner reports its last effect after this receipt.
    } else {
      if selection == .request { _ = retireSelectedMailbox(command.id) }
      if let current, operation === current { operation = nil }
    }
    reportCameraHidden(info.ticket)
    selectedPresentation = nil
    retainedPresentationCleanup = false
    if let current, cancelling, operation === current, !hasCleanupFault {
      current.cleanupWaiters.append { result in
        if case .success = result { onReleased() }
      }
    } else if !hasCleanupFault { onReleased() }
    return !hasCleanupFault
  }

  func hasRetainedPresentationCleanup(_ command: IOSScanPresentationCommand) -> Bool {
    precondition(Thread.isMainThread)
    guard let selection = IOSUnifiedScanCommand.Selection(rawValue: command.selection),
          let info = selectedPresentation, info.id == command.id,
          info.selection == selection, info.handle == command.handle else { return false }
    return retainedPresentationCleanup || hasCleanupFault
  }

  func ownsSelectedCapture(handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let info = selectedPresentation, info.handle == handle else { return false }
    return info.selection == .request
  }

  func hasSelectedCleanup(_ selection: IOSUnifiedScanCommand.Selection, id: String) -> Bool {
    precondition(Thread.isMainThread)
    if let info = selectedPresentation {
      return info.id == id && info.selection == selection
    }
    if let current = operation, current.id == id, current.selection == selection {
      let phase = snapshot(current.ticket).phase
      return phase == VAULT_UNIFIED_PHASE_HANDOFF || phase == VAULT_UNIFIED_PHASE_PASSIVE
    }
    return false
  }

  func beginSelectedCleanup(_ selection: IOSUnifiedScanCommand.Selection, id: String) {
    precondition(Thread.isMainThread)
    if let current = operation, current.id == id, current.selection == selection {
      let phase = snapshot(current.ticket).phase
      if phase == VAULT_UNIFIED_PHASE_HANDOFF || phase == VAULT_UNIFIED_PHASE_PASSIVE {
        guard sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCEL, current,
                        deliberate: foreground() && !hasCleanupFault && !storageGate.hasCleanupFault).status == 0 else {
          markCleanupFault(current)
          return
        }
      }
    }
  }

  func finishSelectedCaptureCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String,
    completion: @escaping (Bool) -> Void
  ) {
    precondition(Thread.isMainThread)
    if let info = selectedPresentation, info.id == id, info.selection == selection {
      retainedPresentationCleanup = true
    }
    completion(!hasCleanupFault)
  }
}
