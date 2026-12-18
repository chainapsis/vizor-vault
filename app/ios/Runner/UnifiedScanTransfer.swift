import CoreFoundation
import Foundation

// Capture, classify and hand off one neutral scan to an address or signing
// session. The coordinator retains the shared root and retirement policy.
extension IOSUnifiedScanCoordinator {
  struct TransferAccess { fileprivate init() {} }
  private var scan: TransferContext { transferContext(TransferAccess()) }

  func ownsHandle(_ alias: String) -> Bool { scan.operation?.alias == alias }
  func ownsSelected(_ selection: IOSUnifiedScanCommand.Selection) -> Bool {
    scan.operation?.phase == .passive && scan.operation?.selection == selection
  }
  func storageOwner(for alias: String) -> IOSVaultStorageGate.Owner? {
    guard let current = scan.operation, current.alias == alias,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func allowsCamera(_ alias: String) -> Bool {
    guard let current = scan.operation, current.alias == alias, current.phase == .scanning,
          current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return true
  }

  func captureSource(for admission: IOSCameraAdmission) -> IOSCaptureConsumer? {
    precondition(Thread.isMainThread)
    guard let current = scan.operation, current.alias == admission.handle,
          admission.purpose == .unified, current.phase == .scanning,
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
    guard let current = scan.operation,
          let source = captureSource(for: admission),
          current.captureRecord == nil,
          record.source == source,
          record.identity.token == admission.token,
          record.identity.viewId == admission.viewId,
          record.identity.generation == admission.generation,
          scan.captureRegistry.install(record) else { return false }
    current.captureRecord = record
    current.sourceConsumer = source
    return true
  }

  func captureInstallationFailed(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = scan.operation, current.phase == .scanning,
          current.alias == admission.handle,
          admission.purpose == .unified,
          current.captureRecord == nil else { return false }
    scan.keepAwake(current.id, false)
    current.phase = .retiring
    current.storageOwner.block()
    scan.markCleanupFault()
    _ = scan.cancelNeutral(current.handle)
    current.cleanup = .failure(.storage)
    scan.event(envelope(current, phase: "error", result: ["code": "storage"]))
    return true
  }

  func prepareTerminalAddressCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = scan.operation, current.phase == .frozen,
          current.selection == .address,
          current.sourceAdmission == nil,
          admission.purpose == .unified,
          admission.handle == current.alias,
          let record = current.captureRecord,
          let source = current.sourceConsumer else { return false }
    let terminal = IOSCaptureConsumer(
      id: source.id, handle: source.handle,
      purpose: .unifiedAddress, epoch: source.epoch)
    guard scan.captureRegistry.promoteTerminalSource(
      terminal, capture: record.identity) else { return false }
    current.terminalSourceConsumer = terminal
    return true
  }

  private func bindAddressCapture(
    _ selectedHandle: String,
    on current: Operation
  ) -> Bool {
    guard scan.operation === current, current.phase == .transferring,
          scan.selectedCaptureBinding == nil,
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
    guard scan.captureRegistry.bindTerminalSelection(
      source: terminal, selected: selected,
      capture: record.identity) else {
      rootReleaseUse.close()
      return false
    }
    current.selectedConsumer = selected
    scan.selectedCaptureBinding = SelectedCaptureBinding(
      id: current.id, selection: .address, consumer: selected,
      record: record, storageOwner: current.storageOwner,
      rootReleaseUse: rootReleaseUse,
      selectionAcknowledged: false)
    scan.selectedCleanupFlight = nil
    return true
  }

  private func bindRequestCapture(
    _ selectedHandle: String,
    ready: Bool,
    on current: Operation
  ) -> Bool {
    guard scan.operation === current, current.phase == .transferring,
          scan.selectedCaptureBinding == nil,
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
      bound = scan.captureRegistry.bindTerminalSelection(
        source: source, selected: selected,
        capture: record.identity)
    } else {
      bound = record.select(selected).map {
        scan.captureRegistry.bindSelected(selected, transfer: $0)
      } ?? false
    }
    guard bound else {
      rootReleaseUse.close()
      return false
    }
    current.selectedConsumer = selected
    scan.selectedCaptureBinding = SelectedCaptureBinding(
      id: current.id, selection: .request, consumer: selected,
      record: record, storageOwner: current.storageOwner,
      rootReleaseUse: rootReleaseUse,
      selectionAcknowledged: false)
    scan.selectedCleanupFlight = nil
    return true
  }

  func captureCleanupFailed(_ record: IOSCaptureCleanupRecord) -> Bool {
    precondition(Thread.isMainThread)
    if let current = scan.operation, current.captureRecord === record {
      current.storageOwner.block()
      scan.markCleanupFault()
      return true
    }
    if let binding = scan.selectedCaptureBinding, binding.record === record {
      binding.storageOwner.block()
      scan.markCleanupFault()
      return true
    }
    return false
  }

  func canPauseCamera(_ alias: String) -> Bool {
    guard let current = scan.operation, current.alias == alias, current.phase == .scanning,
          current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return true
  }

  func start(id: String, purpose: IOSUnifiedScanCommand.Purpose) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard IOSUnifiedScanCommand.identity(id) != nil else { return .failure(.invalidInput) }
    guard !hasCleanupFault, scan.operation == nil else { return .failure(.busy) }
    let root: IOSVaultStorageGate.Owner
    do { root = try scan.storageGate.reserveOwner() }
    catch { return .failure((error as? IOSVaultFailure) ?? .storage) }
    guard scan.workEffects.bind(VAULT_WORK_UNIFIED_SCAN, root: root,
      protect: { [weak self, weak root] in
        self?.scan.markCleanupFault()
        if let root { root.block(); self?.scan.retireRoot(root) }
      },
      retire: { [weak self, weak root] _ in if let root { self?.scan.retireRoot(root) } }) != nil else {
      root.close(); return .failure(.busy)
    }
    var begin = scan.beginNative()
    defer { withUnsafeMutableBytes(of: &begin) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let nonzero = Self.nonzero(begin.lease)
    guard begin.status == 0, nonzero else {
      let failure = VaultNativeStatusTable.vaultBeginRejectionFailure(begin.status)
      if nonzero { _ = scan.cancelNeutral(begin.lease) }
      if nonzero || failure == nil { scan.markCleanupFault(); root.block() }
      root.close()
      return .failure(hasCleanupFault ? .storage : (failure ?? .storage))
    }
    guard let alias = IOSUnifiedScanCommand.identity(scan.makeAlias()) else {
      if !Self.released(scan.cancelNeutral(begin.lease)) { scan.markCleanupFault(); root.block() }
      root.close(); return .failure(hasCleanupFault ? .storage : .native)
    }
    scan.nextGeneration = scan.nextGeneration == Int64.max ? 1 : scan.nextGeneration + 1
    let current = Operation(
      id: id, handle: begin.lease, alias: alias, generation: scan.nextGeneration,
      storageOwner: root, network: scan.selectedNetwork(), purpose: purpose)
    scan.operation = current
    guard scan.registerCamera(alias) else {
      scan.retireNeutral(current, failure: .native)
      discardUnpublished(current)
      return .failure(hasCleanupFault ? .storage : .native)
    }

    return .success([
      "version": 1, "id": id, "handle": alias, "generation": scan.nextGeneration,
      "phase": "scanning",
    ])
  }

  func receive(handle: String, fragment: String) -> IntakeResult {
    precondition(Thread.isMainThread)
    guard let current = scan.operation, current.alias == handle, current.phase == .scanning,
          current.storageOwner.isCurrent else { return .inactive }

    let bytes = Array(fragment.utf8)
    let boundedAscii = !bytes.isEmpty && bytes.count <= IOSQrFrameValidator.maximumFragmentBytes &&
      bytes.allSatisfy { $0 < 128 }
    let messageType = boundedAscii ? scan.classifyRequestType(bytes) : VAULT_UR_UNKNOWN.rawValue
    let header = boundedAscii ? fragment.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first?.lowercased() : nil
    if boundedAscii && (header == "ur:vv-sign-request" || header == "ur:vv-batch-request" ||
      messageType == VAULT_UR_SIGN_REQUEST.rawValue || messageType == VAULT_UR_BATCH_REQUEST.rawValue) {
      scan.retireNeutral(current, failure: .unsupportedRequest, terminalCode: "unsupported_qr")
      return .inactive
    }
    if messageType == VAULT_UR_UNSUPPORTED_PROTOCOL.rawValue {
      scan.retireNeutral(current, failure: .unsupportedVersion)
      return .inactive
    }
    let requestTypes = [VAULT_UR_ROUND_REQUEST.rawValue]
    let isRequest = boundedAscii && requestTypes.contains(messageType) && fragment == fragment.lowercased()
    if isRequest && current.purpose == .address {
      scan.retireNeutral(current, failure: .unsupportedRequest,
        terminalCode: "scan_purpose_request_not_allowed")
      return .inactive
    }
    if boundedAscii && ((!requestTypes.contains(messageType) && messageType != VAULT_UR_UNKNOWN.rawValue) ||
                        (messageType == VAULT_UR_UNKNOWN.rawValue && fragment.hasPrefix("ur:"))) {
      scan.retireNeutral(current, failure: .unsupportedRequest)
      return .inactive
    }
    var isAddress = false
    var classifiedInput = false
    if !isRequest, (1...4096).contains(bytes.count),
       bytes.allSatisfy({ $0 <= 0x7f }) {
      classifiedInput = true
      guard let classified = scan.classifyAddress(bytes) else {
        scan.retireNeutral(current, failure: .storage); return .inactive
      }
      guard classified.accepts(candidateLength: bytes.count) else {
        scan.retireNeutral(current, failure: .storage); return .inactive
      }
      if classified.status != 0 {
        if classified.terminalFailure != nil {
          scan.retireNeutral(current, failure: VaultNativeStatusTable.unifiedFailure(classified.status))
          return .inactive
        }
      } else {
        switch classified.category {
        case 1: isAddress = true
        case 2:
          guard publishGuidance(
            sizeGuidance(detected: classified.detectedNetwork, selected: current.network),
            on: current) else { return .inactive }
        case 3:
          guard publishGuidance(("address_malformed", nil), on: current) else { return .inactive }
        case 4:
          let prefix = Array("zcash:".utf8)
          let paymentLink = bytes.count > prefix.count && bytes.starts(with: prefix) &&
            bytes.allSatisfy { (0x21...0x7e).contains($0) }
          let guidance = paymentLink ? "payment_link" : "unsupported_qr"
          guard publishGuidance((guidance, nil), on: current) else { return .inactive }
        default:
          scan.retireNeutral(current, failure: .storage); return .inactive
        }
      }
    }
    guard isRequest || isAddress else {
      if !classifiedInput && bytes.count <= 4096 && bytes.contains(where: { !(0x21...0x7e).contains($0) }) {
        guard publishGuidance(("unsupported_qr", nil), on: current) else { return .inactive }
      }
      return .unsupported
    }
    guard !isAddress || bytes.count <= 512 else {
      scan.retireNeutral(current, failure: .storage); return .inactive
    }
    current.lastGuidance = nil
    current.selection = isRequest ? .request : .address
    current.requestType = isRequest ? messageType : nil
    current.frame = IOSUnifiedFrozenFrame(bytes)
    current.phase = .frozen
    return .candidate
  }

  func cameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = scan.operation, current.phase == .frozen,
          admission.purpose == .unified, admission.handle == current.alias,
          let record = current.captureRecord,
          record.captureClosedAppDrained else { return false }
    current.stop = IOSUnifiedCaptureStop(handle: current.alias, admission: admission)
    current.phase = .awaitingHidden

    scan.event(envelope(current, phase: "candidate", result: [:]))
    return true
  }

  func candidateRequiresTerminalClose(_ admission: IOSCameraAdmission) -> Bool {
    guard let current = scan.operation, current.phase == .frozen,
          current.selection == .address,
          admission.purpose == .unified,
          admission.handle == current.alias else { return false }
    return true
  }

  func cameraFenced(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = scan.operation, current.phase == .frozen,
          current.selection == .request,
          admission.purpose == .unified,
          admission.handle == current.alias,
          let record = current.captureRecord,
          record.sourceQuiescent else { return false }
    current.sourceAdmission = admission
    current.phase = .awaitingHidden

    scan.event(envelope(current, phase: "candidate", result: [:]))
    return true
  }

  func acknowledgeHidden(
    _ command: IOSUnifiedScanCommand,
    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let current = scan.matches(command), current.phase == .awaitingHidden,
          let selection = current.selection, let frame = current.frame,
          let record = current.captureRecord,
          let sourceConsumer = current.sourceConsumer,
          (selection == .request ? current.sourceAdmission != nil : current.stop != nil)
    else { completion(.failure(.cancelled)); return }

    guard record.consumedFirstFragment(sourceConsumer) else {
      scan.retireNeutral(current, failure: .storage)
      completion(.failure(.storage))
      return
    }
    current.phase = .transferring
    let receive: (SelectionSession) -> Void = { selected in
      guard self.scan.operation === current, current.phase == .transferring else {
        self.scan.cancelSelected(selected.selection, current.id, selected.selectedHandle, false) { _ in }
        return
      }
      let sessionKeys: Set<String> = selected.selection == .address
        ? ["version", "id", "handle"]
        : ["version", "id", "handle", "phase", "replacementCandidate", "signingRound"]
      guard Set(selected.session.keys) == sessionKeys,
        selected.session["version"] as? Int == 1,
        selected.session["id"] as? String == current.id,
        selected.session["handle"] as? String == selected.selectedHandle else {
        self.scan.cancelSelected(selected.selection, current.id, selected.selectedHandle, false) { _ in }
        self.scan.retireNeutral(current, failure: .storage)
        completion(.failure(.storage)); return
      }
      current.frame?.close(); current.frame = nil
      current.selectedHandle = selected.selectedHandle
      current.phase = .passive
      if let failure = current.pendingFailure {
        self.scan.retireSelected(current, failure: failure)
        completion(.failure(failure)); return
      }
      var reply: [String: Any] = [
        "version": 1, "id": current.id, "handle": current.alias,
        "generation": current.generation, "selection": selection.rawValue,
        "session": selected.session,
      ]
      if let state = selected.requestState { reply["requestState"] = state }
      if let progress = selected.progress { reply["progress"] = progress }
      if selected.selection == .request {
        guard self.scan.selectedMailbox == nil || self.scan.selectedMailbox?.isRetired == true,
              let progress = selected.progress,
              let unique = progress["uniqueFragments"],
              let expected = progress["expectedFragments"],
              let mailbox = IOSSelectedScanMailbox(
                id: current.id, handle: selected.selectedHandle,
                generation: current.generation,
                signingRound: current.requestType == VAULT_UR_ROUND_REQUEST.rawValue,
                progress: .init(unique: unique, expected: expected),
                changed: self.scan.selectedStateChanged) else {
          self.scan.cancelSelected(selection, current.id, selected.selectedHandle, false) { _ in }
          self.scan.retireNeutral(current, failure: .storage)
          completion(.failure(.storage)); return
        }
        self.scan.selectedMailbox = mailbox
        if selected.requestState == "scanReady",
           !mailbox.publishReady(
             .init(unique: unique, expected: expected), captureClosed: { current.stop != nil }) {
          self.scan.cancelSelected(selection, current.id, selected.selectedHandle, false) { _ in }
          self.scan.retireNeutral(current, failure: .storage)
          completion(.failure(.storage)); return
        }
      }
      completion(.success(reply))
    }
    let fail: (IOSVaultFailure) -> Void = { failure in
      guard self.scan.operation === current else { completion(.failure(.cancelled)); return }
      current.frame?.close(); current.frame = nil
      self.scan.retireNeutral(current, failure: failure)
      completion(.failure(failure))
    }
    switch selection {
    case .address:
      scan.adoptAddressNative(current.handle, current.storageOwner.privateWork?.ticket ?? 0, frame) { status in
        guard self.scan.operation === current, current.phase == .transferring,
              let status, let stop = current.stop else {
          fail(self.scan.operation === current ? .storage : .cancelled); return
        }
        switch self.scan.adoptAddress(
          current.id, status, current.storageOwner, stop, { self.bindAddressCapture($0, on: current) }) {
        case .failure(let failure): fail(failure)
        case .success(let session):
          guard let selected = IOSUnifiedScanCommand.identity(session["handle"]) else {
            fail(.storage); return
          }
          receive(SelectionSession(
            selection: .address, selectedHandle: selected, session: session, requestState: nil, progress: nil))
        }
      }
    case .request:
      guard current.requestType == VAULT_UR_ROUND_REQUEST.rawValue else {
        fail(.unsupportedRequest)
        return
      }
      scan.adoptRoundNative(current.handle, frame) { result in
        guard self.scan.operation === current, current.phase == .transferring,
              let result else {
          fail(self.scan.operation === current ? .storage : .cancelled); return
        }
        // A canonical failure never owns a scan or selected capture. Leave
        // nonzero tokens to the exact cancellation path in adoptUnified.
        if !Self.nonzero(result.scan) {
          guard VaultNativeStatusTable.unifiedPacketStatuses.contains(result.status),
                result.status != 0, result.unique_fragments == 0,
                result.expected_fragments == 0, result.frame_state == 0 else {
            self.scan.markCleanupFault(); current.storageOwner.block()
            fail(.storage)
            return
          }
          let failure = VaultNativeStatusTable.unifiedFailure(result.status)
          if failure == .storage { self.scan.markCleanupFault(); current.storageOwner.block() }
          fail(failure)
          return
        }
        let ready = result.status == 0 && result.frame_state == 3
        guard let selectedHandle = self.scan.prepareRoundHandle(),
              self.bindRequestCapture(selectedHandle, ready: ready, on: current) else {
          fail(.storage)
          return
        }
        let adopt: (IOSUnifiedCaptureStop?) -> Void = { stop in
          guard self.scan.operation === current, current.phase == .transferring else {
            fail(.cancelled)
            return
          }
          switch self.scan.adoptRound(
            current.id, result, current.storageOwner,
            selectedHandle, stop) {
          case .failure(let failure): fail(failure)
          case .success(let selected):
            guard let handle = IOSUnifiedScanCommand.identity(selected.session["handle"]) else {
              fail(.storage); return
            }
            receive(SelectionSession(
              selection: .request, selectedHandle: handle,
              session: selected.session, requestState: selected.requestState,
              progress: ["uniqueFragments": result.unique_fragments,
                         "expectedFragments": result.expected_fragments]))
          }
        }
        if ready {
          guard let admission = current.sourceAdmission,
                self.scan.closeCamera(admission, { stop in
                  guard let stop else { fail(.storage); return }
                  current.stop = stop
                  adopt(stop)
                }) else {
            fail(.storage)
            return
          }
        } else {
          adopt(nil)
        }
      }
    }
  }

  func acknowledgeSelection(_ command: IOSUnifiedScanCommand) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = scan.matches(command), current.phase == .passive,
          let selectedHandle = command.selectedHandle,
          current.selection == command.selection,
          current.selectedHandle == selectedHandle,
          let selectedConsumer = current.selectedConsumer,
          var binding = scan.selectedCaptureBinding,
          binding.id == current.id,
          binding.selection == command.selection,
          binding.consumer == selectedConsumer,
          binding.record === current.captureRecord else { return .failure(.cancelled) }
    let acknowledged: Bool
    if command.selection == .request, current.stop == nil {
      guard let admission = current.sourceAdmission else { return .failure(.storage) }
      acknowledged = scan.captureRegistry.acknowledgeSelection(
        selectedConsumer, capture: binding.record.identity) { _ in
        self.scan.transferCamera(admission, selectedHandle)
      }
    } else {
      acknowledged = scan.captureRegistry.acknowledgeSelection(
        selectedConsumer, capture: binding.record.identity)
    }
    guard acknowledged else { return .failure(.storage) }
    binding.selectionAcknowledged = true
    scan.selectedCaptureBinding = binding
    current.stop = nil
    current.sourceAdmission = nil
    scan.operation = nil
    return .success([
      "version": 1, "id": current.id, "handle": current.alias,
      "generation": current.generation, "status": "adopted",
    ])
  }

  func readSelected(_ command: IOSSelectedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    if let value = scan.selectedMailbox?.read(command) { return value }
    return ["version": 1, "id": command.id, "handle": command.handle, "status": "absent"]
  }

  func consumeSelected(_ command: IOSSelectedScanCommand) -> [String: Any]? {
    precondition(Thread.isMainThread)
    return scan.selectedMailbox?.consume(command)
  }

  func acknowledgePresentation(_ command: IOSScanPresentationCommand) -> Bool {
    precondition(Thread.isMainThread)
    guard let selection = IOSUnifiedScanCommand.Selection(rawValue: command.selection),
          let binding = scan.selectedCaptureBinding,
          binding.id == command.id,
          binding.selection == selection,
          binding.consumer.handle == command.handle,
          let record = scan.captureRegistry.selectedRecord(
            binding.consumer, capture: binding.record.identity),
          record === binding.record else { return false }
    let hiddenConsumer: IOSCaptureConsumer
    if let flight = scan.selectedCleanupFlight,
       flight.id == binding.id, flight.selection == binding.selection,
       flight.record === record, flight.result == true,
       let retainedConsumer = flight.hiddenConsumer {
      hiddenConsumer = retainedConsumer
    } else {
      guard binding.selectionAcknowledged else { return false }
      hiddenConsumer = binding.consumer
    }
    guard record.acknowledgeHidden(consumer: hiddenConsumer),
          scan.releaseCaptureRoot(record),
          record.markRootReleased(capture: record.identity),
          scan.captureRegistry.retire(record) else {
      _ = captureCleanupFailed(record)
      return false
    }
    binding.rootReleaseUse.close()
    scan.selectedCaptureBinding = nil
    scan.selectedCleanupFlight = nil
    if let active = scan.operation, active.id == command.id, active.phase == .passive {
      active.stop = nil
      self.scan.operation = nil
    }
    if selection == .request, scan.selectedMailbox?.id == command.id {
      scan.selectedMailbox?.retire()
    }
    return true
  }

  func hasRetainedPresentationCleanup(_ command: IOSScanPresentationCommand) -> Bool {
    precondition(Thread.isMainThread)
    guard let selection = IOSUnifiedScanCommand.Selection(rawValue: command.selection),
          let binding = scan.selectedCaptureBinding,
          binding.id == command.id,
          binding.selection == selection,
          binding.consumer.handle == command.handle,
          let flight = scan.selectedCleanupFlight,
          flight.id == binding.id, flight.selection == binding.selection,
          flight.record === binding.record,
          flight.result == true, flight.hiddenConsumer != nil else { return false }
    return true
  }

  func selectedCaptureClosed(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let binding = scan.selectedCaptureBinding, binding.id == id else { return false }
    return binding.record.captureClosedAppDrained
  }

  func selectedCaptureClosed(handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let binding = scan.selectedCaptureBinding,
          binding.consumer.handle == handle else { return false }
    return binding.record.captureClosedAppDrained
  }

  func ownsSelectedCapture(handle: String) -> Bool {
    precondition(Thread.isMainThread)
    return scan.selectedCaptureBinding?.consumer.handle == handle
  }

  func hasSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String
  ) -> Bool {
    precondition(Thread.isMainThread)
    if let binding = scan.selectedCaptureBinding {
      return binding.id == id && binding.selection == selection
    }
    guard let current = scan.operation, current.phase == .passive else { return false }
    return current.id == id && current.selection == selection
  }

  func observeSelectedEvent(_ value: [String: Any],
                            readyProgress: (String, String) -> IOSSelectedScanMailbox.Progress?,
                            captureClosed: () -> Bool) {
    precondition(Thread.isMainThread)
    guard value["version"] as? Int == 1, value["kind"] as? String == "sharedSpend",
          let id = value["id"] as? String, let phase = value["phase"] as? String,
          let result = value["result"] as? [String: Any],
          let mailbox = scan.selectedMailbox, mailbox.id == id else { return }
    switch phase {
    case "scanProgress":
      guard Set(result.keys) == ["uniqueFragments", "expectedFragments"],
            let unique = Self.strictUInt32(result["uniqueFragments"]),
            let expected = Self.strictUInt32(result["expectedFragments"]) else {
        _ = mailbox.publishFailure(code: "native"); return
      }
      if !mailbox.publishProgress(.init(unique: unique, expected: expected)) {
        _ = mailbox.publishFailure(code: "native")
      }
    case "scanReady":
      guard result["handle"] as? String == mailbox.handle else { return }
      guard let final = readyProgress(id, mailbox.handle),
            mailbox.publishReady(final, captureClosed: captureClosed) else {
        _ = mailbox.publishFailure(code: "native"); return
      }
    case "error":
      if Set(result.keys) == ["nativeStatus"],
         let status = Self.strictUInt32(result["nativeStatus"]),
         VaultNativeStatusTable.unifiedFailure(status).nativeStatus != nil {
        _ = mailbox.publishFailure(code: "native", nativeStatus: status)
        return
      }
      let local = ["inactive", "busy", "cancelled", "expired", "denied", "unavailable",
                   "camera_permission", "storage", "native"]
      let code = result["code"] as? String ?? "native"
      let known = local.contains(code) || VaultNativeStatusTable.unifiedRefusalCauses.contains(code)
      _ = mailbox.publishFailure(code: known ? code : "native")
    case "revoked": _ = mailbox.publishFailure(code: "cancelled", revoked: true)
    default: break
    }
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
    if selection == .request, scan.selectedMailbox?.id == id {
      scan.selectedMailbox?.retire()
      completed = true
    }
    guard let current = scan.operation, current.phase == .passive,
          current.id == id, current.selection == selection,
          current.captureRecord == nil else { return completed }
    current.stop = nil
    scan.operation = nil
    return true
  }

  func beginSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String
  ) {
    precondition(Thread.isMainThread)
    if let binding = scan.selectedCaptureBinding,
       binding.id == id, binding.selection == selection {
      binding.record.closeAndJoin(consumer: binding.consumer) { _ in }
      return
    }
    guard let current = scan.operation, current.phase == .passive,
          current.id == id, current.selection == selection,
          current.stop == nil, current.sourceAdmission != nil else { return }
    scan.clearCamera(current.alias)
    current.sourceAdmission = nil
  }

  func finishSelectedCaptureCleanup(
    _ selection: IOSUnifiedScanCommand.Selection,
    id: String,
    completion: @escaping (Bool) -> Void
  ) {
    precondition(Thread.isMainThread)
    if let flight = scan.selectedCleanupFlight,
       flight.id == id, flight.selection == selection {
      if let result = flight.result { completion(result) }
      else { flight.waiters.append(completion) }
      return
    }
    guard let binding = scan.selectedCaptureBinding,
          binding.id == id, binding.selection == selection else {
      completion(selectedCleanupCompleted(selection, id: id))
      return
    }
    let flight = SelectedCleanupFlight(
      id: id, selection: selection, record: binding.record)
    flight.waiters.append(completion)
    scan.selectedCleanupFlight = flight
    let finish: (Bool) -> Void = { [weak self, weak flight] result in
      guard let self, let flight,
            self.scan.selectedCleanupFlight === flight else { return }
      flight.result = result
      let waiters = flight.waiters
      flight.waiters.removeAll()
      waiters.forEach { $0(result) }
    }
    let hiddenConsumer: IOSCaptureConsumer
    if binding.selectionAcknowledged {
      hiddenConsumer = binding.consumer
    } else {
      guard let resolution = scan.captureRegistry.sourceCancellation(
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
              self.scan.selectedCleanupFlight === flight,
              let current = self.scan.selectedCaptureBinding,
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

  /// A failed start never publishes the handle needed for the hidden-close
  /// acknowledgement, so release the completed local record immediately.
  private func discardUnpublished(_ current: Operation) {
    guard scan.operation === current, current.cleanup != nil else { return }
    current.storageOwner.close()
    scan.operation = nil
  }

  private static func strictUInt32(_ value: Any?) -> UInt32? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number),
          number.int64Value >= 0, number.int64Value <= Int64(UInt32.max) else { return nil }
    return UInt32(number.int64Value)
  }



  private func sizeGuidance(
    detected: UInt32, selected: IOSVaultNetwork
  ) -> (String, String?) {
    if detected == 3 { return ("address_too_long_unavailable_network", "regtest") }
    let name = detected == 1 ? "mainnet" : "testnet"
    return detected == selected.rawValue
      ? ("address_too_long", name)
      : ("address_too_long_wrong_network", name)
  }

  @discardableResult
  private func publishGuidance(
    _ value: (String, String?), on current: Operation
  ) -> Bool {
    guard scan.operation === current, current.phase == .scanning,
          current.storageOwner.isCurrent, scan.selectedNetwork() == current.network else {
      scan.retireNeutral(current, failure: .storage)
      return false
    }
    if current.lastGuidance?.code == value.0 && current.lastGuidance?.network == value.1 { return true }
    current.lastGuidance = (value.0, value.1)
    scan.event(envelope(current, phase: "unsupported", result: [
      "code": value.0, "detectedNetwork": value.1 ?? NSNull(),
    ]))
    return true
  }

  private static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }

}
