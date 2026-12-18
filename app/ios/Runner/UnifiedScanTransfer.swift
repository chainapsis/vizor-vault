import CoreFoundation
import Foundation

// OS capture, alias and preview adaptation for one unified scan. Rust decides
// every classification, mailbox, selection and retirement transition.
extension IOSUnifiedScanCoordinator {
  func ownsHandle(_ alias: String) -> Bool {
    operation?.alias == alias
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

  func allowsCamera(_ alias: String) -> Bool {
    guard let current = operation, current.alias == alias,
          current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_SCANNING
  }

  func captureSource(for admission: IOSCameraAdmission) -> IOSCaptureConsumer? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == admission.handle,
          admission.purpose == .unified,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_SCANNING,
          current.generation > 0 else { return nil }
    return IOSCaptureConsumer(
      id: current.id,
      handle: current.alias,
      purpose: .unifiedRequestCandidate,
      epoch: UInt64(current.generation))
  }

  func installCapture(
    _ record: IOSCaptureCleanupRecord,
    admission: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation,
          let source = captureSource(for: admission),
          current.captureRecord == nil,
          record.source == source,
          record.identity.token == admission.token,
          record.identity.viewId == admission.viewId,
          record.identity.generation == admission.generation,
          captureRegistry.install(record) else { return false }
    current.captureRecord = record
    current.sourceConsumer = source
    current.sourceAdmission = admission
    return true
  }

  func captureInstallationFailed(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_SCANNING,
          current.alias == admission.handle,
          admission.purpose == .unified,
          current.captureRecord == nil else { return false }
    keepAwake(current.id, false)
    markCleanupFault(current)
    _ = applyReport(current.ticket, VAULT_FLOW_REPORT_FLOW_FAILURE,
                    VAULT_FLOW_CODE_STORAGE, VaultStatusCode.internalError)
    return true
  }

  func prepareTerminalAddressCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    let state = operation.map { snapshot($0.ticket) }
    guard let current = operation,
          state?.phase == VAULT_UNIFIED_PHASE_STOPPING,
          state?.kind == VAULT_UNIFIED_KIND_ADDRESS,
          current.sourceAdmission == admission,
          admission.purpose == .unified,
          admission.handle == current.alias,
          let record = current.captureRecord,
          let source = current.sourceConsumer else { return false }
    let terminal = IOSCaptureConsumer(
      id: source.id, handle: source.handle,
      purpose: .unifiedAddress, epoch: source.epoch)
    guard captureRegistry.promoteTerminalSource(
      terminal, capture: record.identity) else { return false }
    current.terminalSourceConsumer = terminal
    return true
  }

  private func bindAddressCapture(
    _ selectedHandle: String,
    on current: Operation
  ) -> Bool {
    guard operation === current,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING,
          selectedCaptureBinding == nil,
          let record = current.captureRecord,
          let source = current.sourceConsumer,
          let terminal = current.terminalSourceConsumer,
          source.epoch < UInt64.max else { return false }
    let selected = IOSCaptureConsumer(
      id: current.id, handle: selectedHandle,
      purpose: .receiveAddress, epoch: source.epoch + 1)
    let rootReleaseUse: IOSVaultStorageGate.Use
    do { rootReleaseUse = try current.storageOwner.acquireUse() }
    catch { return false }
    guard captureRegistry.bindTerminalSelection(
      source: terminal, selected: selected,
      capture: record.identity) else {
      rootReleaseUse.close()
      return false
    }
    current.selectedConsumer = selected
    selectedCaptureBinding = SelectedCaptureBinding(
      id: current.id, selection: .address, consumer: selected,
      record: record, storageOwner: current.storageOwner,
      rootReleaseUse: rootReleaseUse,
      selectionAcknowledged: false)
    selectedCleanupFlight = nil
    return true
  }

  private func bindRequestCapture(
    _ selectedHandle: String,
    ready: Bool,
    on current: Operation
  ) -> Bool {
    guard operation === current,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING,
          selectedCaptureBinding == nil,
          let record = current.captureRecord,
          let source = current.sourceConsumer,
          source.epoch < UInt64.max else { return false }
    let selected = IOSCaptureConsumer(
      id: current.id, handle: selectedHandle,
      purpose: .requestReview, epoch: source.epoch + 1)
    let rootReleaseUse: IOSVaultStorageGate.Use
    do { rootReleaseUse = try current.storageOwner.acquireUse() }
    catch { return false }
    let bound: Bool
    if ready {
      bound = captureRegistry.bindTerminalSelection(
        source: source, selected: selected,
        capture: record.identity)
    } else {
      bound = record.select(selected).map {
        captureRegistry.bindSelected(selected, transfer: $0)
      } ?? false
    }
    guard bound else {
      rootReleaseUse.close()
      return false
    }
    current.selectedConsumer = selected
    selectedCaptureBinding = SelectedCaptureBinding(
      id: current.id, selection: .request, consumer: selected,
      record: record, storageOwner: current.storageOwner,
      rootReleaseUse: rootReleaseUse,
      selectionAcknowledged: false)
    selectedCleanupFlight = nil
    return true
  }

  func captureCleanupFailed(_ record: IOSCaptureCleanupRecord) -> Bool {
    precondition(Thread.isMainThread)
    if let current = operation, current.captureRecord === record {
      current.storageOwner.block()
      markCleanupFault()
      return true
    }
    if let binding = selectedCaptureBinding, binding.record === record {
      binding.storageOwner.block()
      markCleanupFault()
      return true
    }
    return false
  }

  func canPauseCamera(_ alias: String) -> Bool {
    guard let current = operation, current.alias == alias,
          current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_SCANNING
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
      markCleanupFault()
      root.close()
      return .failure(.storage)
    }
    nextGeneration += 1
    let current = Operation(
      id: id, alias: alias, generation: nextGeneration,
      ticket: registration.ticket, work: registration, storageOwner: root)
    selectedRequest = nil
    operation = current
    let facts: UInt32 = purpose == .address ? VAULT_FACT_ADDRESS_ONLY : 0
    let started = sendEvent(VAULT_LIFECYCLE_UNIFIED_SCAN_START, current, extra: facts)
    if started.status != 0 {
      operation = nil
      root.close()
      return .failure(Self.startFailure(started.status))
    }
    if current.cameraRegistrationFailed {
      current.unpublished = true
      _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED, current)
      return .failure(.busy)
    }
    guard operation === current else { return .failure(.busy) }
    return .success([
      "version": 1, "id": id, "handle": alias, "generation": current.generation,
      "phase": "scanning",
    ])
  }

  func receive(handle: String, fragment: String) -> IntakeResult {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == handle,
          current.storageOwner.isCurrent else { return .inactive }
    guard snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_SCANNING else { return .inactive }
    var bytes = Array(fragment.utf8)
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let result = applyFragment(current.ticket, bytes)
    guard result.status == 0 else { return .inactive }
    if result.effects & (VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE
      | VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_CLOSE) != 0 {
      return .candidate
    }
    // The Rust reply decides whether this frame kept scanning or closed the
    // flow; never read the live phase after the call.
    return result.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE == 0
      ? .unsupported : .inactive
  }

  func cameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, admission.purpose == .unified,
          admission.handle == current.alias,
          current.sourceAdmission == admission else { return false }
    let state = snapshot(current.ticket)
    guard state.phase == VAULT_UNIFIED_PHASE_STOPPING,
          state.kind == VAULT_UNIFIED_KIND_ADDRESS,
          current.terminalSourceConsumer != nil,
          let record = current.captureRecord,
          record.captureClosedAppDrained else { return false }
    current.stop = IOSUnifiedCaptureStop(handle: current.alias, admission: admission)
    let result = sendEvent(VAULT_LIFECYCLE_UNIFIED_CAMERA_CLOSED, current)
    return result.status == 0
      && result.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE == 0
      && result.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_CHANGED != 0
  }

  func candidateRequiresTerminalClose(_ admission: IOSCameraAdmission) -> Bool {
    guard let current = operation, admission.purpose == .unified,
          admission.handle == current.alias,
          current.sourceAdmission == admission,
          current.captureRecord != nil else { return false }
    let state = snapshot(current.ticket)
    return state.phase == VAULT_UNIFIED_PHASE_STOPPING && state.kind == VAULT_UNIFIED_KIND_ADDRESS
  }

  func cameraFenced(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, admission.purpose == .unified,
          admission.handle == current.alias,
          current.sourceAdmission == admission,
          let record = current.captureRecord,
          record.sourceQuiescent else { return false }
    let state = snapshot(current.ticket)
    guard state.phase == VAULT_UNIFIED_PHASE_STOPPING,
          state.kind == VAULT_UNIFIED_KIND_REQUEST else { return false }
    let result = sendEvent(VAULT_LIFECYCLE_UNIFIED_CAMERA_QUIET, current)
    return result.status == 0
      && result.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE == 0
      && result.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_CHANGED != 0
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
    guard let record = current.captureRecord,
          let source = current.sourceConsumer,
          record.consumedFirstFragment(source) else {
      markCleanupFault(current)
      _ = applyReport(current.ticket, VAULT_FLOW_REPORT_FLOW_FAILURE,
                      VAULT_FLOW_CODE_STORAGE, VaultStatusCode.internalError)
      completion(.failure(.storage))
      return
    }
    current.selection = selection
    current.adoptRunning = true
    current.adoptCompletion = completion
    switch selection {
    case .address:
      guard current.stop != nil, record.captureClosedAppDrained else {
        completeAdoptFailure(current, .storage)
        return
      }
      adoptAddressNative(current.ticket) { [weak self] status in
        self?.onMain { self?.finishAddressAdopt(current, status) }
      }
    case .request:
      adoptRoundNative(current.ticket) { [weak self] result in
        self?.onMain { self?.finishRoundAdopt(current, result) }
      }
    }
  }

  private func finishAddressAdopt(_ current: Operation, _ status: UInt32?) {
    guard operation === current, current.adoptRunning else { return }
    guard let status else {
      completeAdoptFailure(current, .storage)
      return
    }
    if status != 0 {
      let failure = VaultNativeStatusTable.unifiedFailure(status)
      reportAdoptStatusFailure(current, status: status, fault: failure == .storage)
      completeAdoptAfterReport(current, failure)
      return
    }
    guard snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING else {
      completeAdoptFailure(current, .cancelled)
      return
    }
    guard let stop = current.stop, let record = current.captureRecord,
          record.captureClosedAppDrained else {
      completeAdoptFailure(current, .storage)
      return
    }
    switch adoptAddress(current.id, 0, current.storageOwner, stop,
                        { self.bindAddressCapture($0, on: current) }) {
    case .failure(let failure):
      completeAdoptFailure(current, failure)
    case .success(let session):
      guard let selected = IOSUnifiedScanCommand.identity(session["handle"]),
            selected != current.alias else {
        completeAdoptFailure(current, .storage)
        return
      }
      finishAdoptSelection(current, selection: .address, selectedHandle: selected,
        session: session, readyCaptureClosed: false)
    }
  }

  private func finishRoundAdopt(_ current: Operation, _ result: VaultRoundScanResult?) {
    guard operation === current, current.adoptRunning else { return }
    guard let result else {
      completeAdoptFailure(current, .storage)
      return
    }
    if !Self.nonzero(result.scan) {
      guard VaultNativeStatusTable.unifiedPacketStatuses.contains(result.status),
            result.status != 0, result.unique_fragments == 0,
            result.expected_fragments == 0, result.frame_state == 0 else {
        markCleanupFault(current)
        _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED, current, fault: true)
        completeAdoptAfterReport(current, .storage)
        return
      }
      let failure = VaultNativeStatusTable.unifiedFailure(result.status)
      reportAdoptStatusFailure(current, status: result.status, fault: failure == .storage)
      completeAdoptAfterReport(current, failure)
      return
    }
    let ready = result.status == 0 && result.frame_state == 3
    let partial = result.status == VaultStatusCode.pending
      && (result.frame_state == 1 || result.frame_state == 2)
    guard ready || partial,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING else {
      if snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING {
        markCleanupFault(current)
        _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED, current, fault: true)
        completeAdoptAfterReport(current, .storage)
      } else {
        completeAdoptAfterReport(current, .cancelled)
      }
      return
    }
    guard let selectedHandle = prepareRoundHandle(),
          let record = current.captureRecord,
          bindRequestCapture(selectedHandle, ready: ready, on: current) else {
      markCleanupFault(current)
      _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED, current, fault: true)
      completeAdoptAfterReport(current, .storage)
      return
    }
    let adopt: (IOSUnifiedCaptureStop?) -> Void = { [weak self] stop in
      guard let self, self.operation === current, current.adoptRunning else { return }
      guard self.snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING else {
        self.completeAdoptAfterReport(current, .cancelled)
        return
      }
      switch self.adoptRound(current.id, result, current.storageOwner, selectedHandle, stop) {
      case .failure(let failure):
        self.completeAdoptFailure(current, failure)
      case .success(let selected):
        guard let handle = IOSUnifiedScanCommand.identity(selected.session["handle"]),
              handle == selectedHandle else {
          self.completeAdoptFailure(current, .storage)
          return
        }
        let closed = !ready || record.captureClosedAppDrained
        if ready, !closed {
          self.completeAdoptFailure(current, .storage)
          return
        }
        self.finishAdoptSelection(current, selection: .request, selectedHandle: handle,
          session: selected.session, readyCaptureClosed: ready && closed)
      }
    }
    if ready {
      guard let admission = current.sourceAdmission,
            closeCamera(admission, { [weak self] stop in
              self?.onMain {
                guard let self else { return }
                guard self.operation === current, current.adoptRunning,
                      self.snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING else {
                  self.completeAdoptAfterReport(current, .cancelled)
                  return
                }
                guard let stop else {
                  self.completeAdoptFailure(current, .storage)
                  return
                }
                current.stop = stop
                adopt(stop)
              }
            }) else {
        completeAdoptFailure(current, .storage)
        return
      }
    } else {
      current.stop = nil
      adopt(nil)
    }
  }

  private func finishAdoptSelection(
    _ current: Operation,
    selection: IOSUnifiedScanCommand.Selection,
    selectedHandle: String,
    session: [String: Any],
    readyCaptureClosed: Bool
  ) {
    guard operation === current, current.adoptRunning else { return }
    guard snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING else {
      completeAdoptAfterReport(current, .cancelled)
      return
    }
    let sessionKeys: Set<String> = selection == .address
      ? ["version", "id", "handle"]
      : ["version", "id", "handle", "phase", "replacementCandidate", "signingRound"]
    guard Set(session.keys) == sessionKeys,
          session["version"] as? Int == 1,
          session["id"] as? String == current.id,
          session["handle"] as? String == selectedHandle,
          selection == .address || (session["phase"] as? String == "scanning"
            && session["replacementCandidate"] as? Bool == false
            && session["signingRound"] as? Bool == true) else {
      current.selectedHandle = selectedHandle
      completeAdoptFailure(current, .storage)
      return
    }
    current.selectedHandle = selectedHandle
    if selection == .request,
       let record = current.captureRecord, !record.captureClosedAppDrained {
      if current.stop != nil || readyCaptureClosed {
        completeAdoptFailure(current, .storage)
        return
      }
    }
    let before = snapshot(current.ticket)
    if selection == .request {
      selectedRequest = SelectedRequestInfo(
        ticket: current.ticket, id: current.id, handle: selectedHandle,
        retired: false, lastHintedRevision: before.revision,
        unique: before.unique_fragments, expected: before.expected_fragments)
    }
    current.adoptRunning = false
    let facts: UInt32 = selection == .request && readyCaptureClosed
      ? VAULT_FACT_CAPTURE_CLOSED : 0
    let selectedResult = sendEvent(VAULT_LIFECYCLE_UNIFIED_SELECTED, current, extra: facts)
    let post = snapshot(current.ticket)
    // A pending cancel or retirement closes the flow inside this reply and
    // includes the retire effect. The reply, not a second phase query, decides.
    guard selectedResult.status == 0,
          selectedResult.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE == 0 else {
      let failure = current.pendingFailure?.failure ?? .cancelled
      let completion = current.adoptCompletion
      current.adoptCompletion = nil
      if post.phase < VAULT_UNIFIED_PHASE_CLOSING {
        _ = applyFlowFailure(current, failure)
      }
      completion?(.failure(failure))
      return
    }
    let completion = current.adoptCompletion
    current.adoptCompletion = nil
    var reply: [String: Any] = [
      "version": 1, "id": current.id, "handle": current.alias,
      "generation": current.generation, "selection": selection.rawValue,
      "session": session,
    ]
    if selection == .request {
      reply["requestState"] = post.flags & VAULT_FLOW_FLAG_MAILBOX_READY != 0
        ? "scanReady" : "scanning"
      reply["progress"] = [
        "uniqueFragments": post.unique_fragments,
        "expectedFragments": post.expected_fragments,
      ]
    }
    completion?(.success(reply))
  }

  private func reportAdoptStatusFailure(_ current: Operation, status: UInt32, fault: Bool) {
    guard operation === current else { return }
    if fault { markCleanupFault(current) }
    let state = snapshot(current.ticket)
    if state.phase < VAULT_UNIFIED_PHASE_CLOSING {
      _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED, current, fault: fault)
    }
  }

  private func completeAdoptAfterReport(_ current: Operation, _ failure: IOSVaultFailure) {
    guard operation === current else { return }
    current.adoptRunning = false
    let completion = current.adoptCompletion
    current.adoptCompletion = nil
    completion?(.failure(failure))
  }

  private func completeAdoptFailure(_ current: Operation, _ failure: IOSVaultFailure) {
    guard operation === current else { return }
    current.adoptRunning = false
    let completion = current.adoptCompletion
    current.adoptCompletion = nil
    if failure == .storage { markCleanupFault(current) }
    let state = snapshot(current.ticket)
    if state.phase < VAULT_UNIFIED_PHASE_CLOSING {
      _ = applyFlowFailure(current, failure)
    }
    completion?(.failure(failure))
  }

  func acknowledgeSelection(_ command: IOSUnifiedScanCommand) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault,
          let current = matches(command),
          !current.adoptRunning,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_HANDOFF,
          let selectedHandle = command.selectedHandle,
          current.selection == command.selection,
          current.selectedHandle == selectedHandle,
          let selectedConsumer = current.selectedConsumer,
          var binding = selectedCaptureBinding,
          binding.id == current.id,
          binding.selection == command.selection,
          binding.consumer == selectedConsumer,
          binding.record === current.captureRecord else { return .failure(.cancelled) }
    let acknowledged: Bool
    if command.selection == .request, current.stop == nil {
      guard let admission = current.sourceAdmission else { return .failure(.storage) }
      acknowledged = captureRegistry.acknowledgeSelection(
        selectedConsumer, capture: binding.record.identity) { _ in
        self.transferCamera(admission, selectedHandle)
      }
    } else {
      acknowledged = captureRegistry.acknowledgeSelection(
        selectedConsumer, capture: binding.record.identity)
    }
    guard acknowledged else { return .failure(.storage) }
    binding.selectionAcknowledged = true
    selectedCaptureBinding = binding
    let seen = sendEvent(VAULT_LIFECYCLE_UNIFIED_SELECTION_SEEN, current)
    guard seen.status == 0 else { return .failure(.storage) }
    let state = snapshot(current.ticket)
    if command.selection == .address || state.flags & VAULT_FLOW_FLAG_MAILBOX_READY != 0 {
      keepAwake(current.id, false)
    }
    if var request = selectedRequest, request.id == current.id {
      request.lastHintedRevision = max(request.lastHintedRevision, state.revision)
      request.unique = state.unique_fragments
      request.expected = state.expected_fragments
      selectedRequest = request
    }
    current.stop = nil
    current.sourceAdmission = nil
    operation = nil
    lastClosed = (current.id, current.alias, current.generation)
    return .success([
      "version": 1, "id": current.id, "handle": current.alias,
      "generation": current.generation, "status": "adopted",
    ])
  }

  func acknowledgePresentation(_ command: IOSScanPresentationCommand) -> Bool {
    precondition(Thread.isMainThread)
    guard let selection = IOSUnifiedScanCommand.Selection(rawValue: command.selection),
          let binding = selectedCaptureBinding,
          binding.id == command.id,
          binding.selection == selection,
          binding.consumer.handle == command.handle,
          let record = captureRegistry.selectedRecord(
            binding.consumer, capture: binding.record.identity),
          record === binding.record else { return false }
    let hiddenConsumer: IOSCaptureConsumer
    if let flight = selectedCleanupFlight,
       flight.id == binding.id, flight.selection == binding.selection,
       flight.record === record, flight.result == true,
       let retainedConsumer = flight.hiddenConsumer {
      hiddenConsumer = retainedConsumer
    } else {
      guard binding.selectionAcknowledged else { return false }
      hiddenConsumer = binding.consumer
    }
    guard record.acknowledgeHidden(consumer: hiddenConsumer),
          releaseCaptureRoot(record),
          record.markRootReleased(capture: record.identity),
          captureRegistry.retire(record) else {
      _ = captureCleanupFailed(record)
      return false
    }
    binding.rootReleaseUse.close()
    selectedCaptureBinding = nil
    selectedCleanupFlight = nil
    if let active = operation, active.id == command.id {
      active.stop = nil
      active.sourceAdmission = nil
      operation = nil
    }
    if selection == .request {
      _ = retireSelectedMailbox(command.id)
    }
    return true
  }

  func hasRetainedPresentationCleanup(_ command: IOSScanPresentationCommand) -> Bool {
    precondition(Thread.isMainThread)
    guard let selection = IOSUnifiedScanCommand.Selection(rawValue: command.selection),
          let binding = selectedCaptureBinding,
          binding.id == command.id,
          binding.selection == selection,
          binding.consumer.handle == command.handle,
          let flight = selectedCleanupFlight,
          flight.id == binding.id, flight.selection == binding.selection,
          flight.record === binding.record,
          flight.result == true, flight.hiddenConsumer != nil else { return false }
    return true
  }

  func selectedCaptureClosed(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let binding = selectedCaptureBinding, binding.id == id else { return false }
    return binding.record.captureClosedAppDrained
  }

  func selectedCaptureClosed(handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let binding = selectedCaptureBinding,
          binding.consumer.handle == handle else { return false }
    return binding.record.captureClosedAppDrained
  }

  func ownsSelectedCapture(handle: String) -> Bool {
    precondition(Thread.isMainThread)
    return selectedCaptureBinding?.consumer.handle == handle
  }

  func hasSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String
  ) -> Bool {
    precondition(Thread.isMainThread)
    if let binding = selectedCaptureBinding {
      return binding.id == id && binding.selection == selection
    }
    guard let current = operation, current.id == id, current.selection == selection else { return false }
    let phase = snapshot(current.ticket).phase
    return phase == VAULT_UNIFIED_PHASE_HANDOFF || phase == VAULT_UNIFIED_PHASE_PASSIVE
  }

  /// When no unified capture record remains, the selected controller's
  /// ordinary terminal cleanup is also proof that a passive handoff can no
  /// longer be acknowledged. Retained records use the separate rendered-hidden
  /// presentation acknowledgement before releasing their shared root.
  @discardableResult
  func selectedCleanupCompleted(
    _ selection: IOSUnifiedScanCommand.Selection, id: String
  ) -> Bool {
    precondition(Thread.isMainThread)
    var completed = false
    if selection == .request, selectedRequest?.id == id {
      completed = retireSelectedMailbox(id)
    }
    guard let current = operation, current.id == id,
          current.selection == selection,
          current.captureRecord == nil else { return completed }
    let phase = snapshot(current.ticket).phase
    guard phase == VAULT_UNIFIED_PHASE_HANDOFF || phase == VAULT_UNIFIED_PHASE_PASSIVE else {
      return completed
    }
    current.stop = nil
    operation = nil
    return true
  }

  func beginSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String
  ) {
    precondition(Thread.isMainThread)
    if let binding = selectedCaptureBinding,
       binding.id == id, binding.selection == selection {
      binding.record.closeAndJoin(consumer: binding.consumer) { _ in }
      return
    }
    guard let current = operation, current.id == id,
          current.selection == selection, current.stop == nil,
          current.sourceAdmission != nil else { return }
    let phase = snapshot(current.ticket).phase
    guard phase == VAULT_UNIFIED_PHASE_HANDOFF || phase == VAULT_UNIFIED_PHASE_PASSIVE else { return }
    clearCamera(current.alias)
    current.sourceAdmission = nil
  }

  func finishSelectedCaptureCleanup(
    _ selection: IOSUnifiedScanCommand.Selection,
    id: String,
    completion: @escaping (Bool) -> Void
  ) {
    precondition(Thread.isMainThread)
    if let flight = selectedCleanupFlight,
       flight.id == id, flight.selection == selection {
      if let result = flight.result { completion(result) }
      else { flight.waiters.append(completion) }
      return
    }
    guard let binding = selectedCaptureBinding,
          binding.id == id, binding.selection == selection else {
      completion(selectedCleanupCompleted(selection, id: id))
      return
    }
    let flight = SelectedCleanupFlight(
      id: id, selection: selection, record: binding.record)
    flight.waiters.append(completion)
    selectedCleanupFlight = flight
    let finish: (Bool) -> Void = { [weak self, weak flight] result in
      guard let self, let flight,
            self.selectedCleanupFlight === flight else { return }
      flight.result = result
      let waiters = flight.waiters
      flight.waiters.removeAll()
      waiters.forEach { $0(result) }
    }
    let hiddenConsumer: IOSCaptureConsumer
    if binding.selectionAcknowledged {
      hiddenConsumer = binding.consumer
    } else {
      guard let resolution = captureRegistry.sourceCancellation(
        binding.record.source, capture: binding.record.identity,
        failure: Self.errorCode(.cancelled)) else {
        _ = captureCleanupFailed(binding.record)
        finish(false)
        return
      }
      switch resolution {
      case .record(let record):
        guard record === binding.record else {
          _ = captureCleanupFailed(binding.record)
          finish(false)
          return
        }
      case .completed(let result):
        guard (try? result.get()) != nil else {
          _ = captureCleanupFailed(binding.record)
          finish(false)
          return
        }
      }
      hiddenConsumer = binding.record.source
    }
    flight.hiddenConsumer = hiddenConsumer
    binding.record.closeAndJoin(consumer: hiddenConsumer) { [weak self] result in
      DispatchQueue.main.async {
        guard let self else { finish(false); return }
        guard (try? result.get()) != nil,
              self.selectedCleanupFlight === flight,
              let current = self.selectedCaptureBinding,
              current.id == id, current.selection == selection,
              current.record === binding.record else {
          _ = self.captureCleanupFailed(binding.record)
          finish(false)
          return
        }
        finish(true)
      }
    }
  }

  func closeCaptureForRetire(
    _ current: Operation,
    failure: IOSVaultFailure,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    guard let record = current.captureRecord,
          let source = current.sourceConsumer else {
      clearCamera(current.alias)
      completion(.success(()))
      return
    }
    let resolution = captureRegistry.sourceCancellation(
      source, capture: record.identity, failure: Self.errorCode(failure))
    switch resolution {
    case .record(let retained):
      guard retained === record else { completion(.failure(.storage)); return }
      retained.closeAndJoin(consumer: source, completion: completion)
    case .completed(let result):
      completion(result)
    case nil:
      completion(.failure(.storage))
    }
  }

  static func startFailure(_ status: UInt32) -> IOSVaultFailure {
    VaultNativeStatusTable.vaultBeginRejectionFailure(status)
      ?? VaultNativeStatusTable.unifiedFailure(status)
  }
}
