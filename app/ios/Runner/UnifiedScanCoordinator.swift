import CoreFoundation
import Foundation

struct IOSUnifiedScanCommand: Equatable {
  enum Selection: String { case request, address }

  static let methods: Set<String> = [
    "startUnifiedScan",
    "adoptUnifiedScan",
    "acknowledgeUnifiedScanSelection",
    "cancelUnifiedScan",
    "acknowledgeUnifiedScanCancelledHidden",
  ]

  let method: String
  let id: String
  let handle: String?
  let generation: Int64?
  let selection: Selection?
  let selectedHandle: String?

  static func parse(method: String, arguments: Any?) -> IOSUnifiedScanCommand? {
    guard methods.contains(method), let source = arguments as? [String: Any],
          strictInteger(source["version"]) == 1,
          let id = identity(source["id"])
    else { return nil }
    if method == "startUnifiedScan" {
      guard Set(source.keys) == ["version", "id"] else { return nil }
      return IOSUnifiedScanCommand(
        method: method, id: id, handle: nil, generation: nil,
        selection: nil, selectedHandle: nil)
    }
    let selectionMethod = method == "acknowledgeUnifiedScanSelection"
    var expected: Set<String> = ["version", "id", "handle", "generation"]
    if selectionMethod { expected.formUnion(["selection", "selectedHandle"]) }
    guard Set(source.keys) == expected,
          let handle = identity(source["handle"]),
          let generation = strictInteger(source["generation"]), generation > 0
    else { return nil }
    if !selectionMethod {
      return IOSUnifiedScanCommand(
        method: method, id: id, handle: handle, generation: generation,
        selection: nil, selectedHandle: nil)
    }
    guard let raw = source["selection"] as? String,
          let selection = Selection(rawValue: raw),
          let selected = identity(source["selectedHandle"]), selected != handle
    else { return nil }
    return IOSUnifiedScanCommand(
      method: method, id: id, handle: handle, generation: generation,
      selection: selection, selectedHandle: selected)
  }

  static func identity(_ value: Any?) -> String? {
    guard let value = value as? String, IOSQrFrameValidator.isValidHandle(value),
          value.contains(where: { $0 != "0" }) else { return nil }
    return value
  }

  private static func strictInteger(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(number) else { return nil }
    return number.int64Value
  }
}

final class IOSUnifiedFrozenFrame {
  private let lock = NSLock()
  private var bytes: [UInt8]

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard !bytes.isEmpty else { return nil }
    return bytes.withUnsafeBufferPointer(body)
  }

  func copy() -> [UInt8]? { withBytes(Array.init) }

  func close() {
    lock.lock()
    bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    bytes.removeAll(keepingCapacity: false)
    lock.unlock()
  }

  deinit { close() }
}

/// Owns one neutral native scan through exact transfer or verified cleanup.
/// Selected address/signing coordinators receive the same storage root.
final class IOSUnifiedScanCoordinator {
  enum IntakeResult: Equatable { case unsupported, candidate, inactive }
  struct SelectionSession {
    let selection: IOSUnifiedScanCommand.Selection
    let selectedHandle: String
    let session: [String: Any]
    let requestState: String?
    let progress: [String: UInt32]?
  }

  typealias AddressNative = (
    VaultNativeToken, IOSUnifiedFrozenFrame,
    @escaping (VaultQrLifetimeLeaseResult?) -> Void
  ) -> Void
  typealias RoundNative = (
    VaultNativeToken, IOSUnifiedFrozenFrame,
    @escaping (VaultRoundScanResult?) -> Void
  ) -> Void
  typealias AdoptAddress = (
    String, VaultQrLifetimeLeaseResult, IOSQrLifetime,
    IOSVaultStorageGate.Owner, IOSUnifiedFrozenFrame, IOSUnifiedCaptureStop, IOSVaultNetwork
  ) -> Result<[String: Any], IOSVaultFailure>
  typealias AdoptRound = (
    String, VaultRoundScanResult, IOSQrLifetime,
    IOSVaultStorageGate.Owner, IOSUnifiedCaptureStop?
  ) -> Result<(session: [String: Any], requestState: String), IOSVaultFailure>
  typealias CancelSelected = (
    IOSUnifiedScanCommand.Selection, String, String,
    @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Void
  typealias CloseCamera = (
    IOSCameraAdmission, @escaping (IOSUnifiedCaptureStop?) -> Void
  ) -> Bool

  private enum Phase { case scanning, frozen, awaitingHidden, transferring, passive, retiring }
  private final class Operation {
    let id: String
    let handle: VaultNativeToken
    let alias: String
    let generation: Int64
    let lifetime: IOSQrLifetime
    let storageOwner: IOSVaultStorageGate.Owner
    let network: IOSVaultNetwork
    var phase: Phase = .scanning
    var selection: IOSUnifiedScanCommand.Selection?
    var frame: IOSUnifiedFrozenFrame?
    var stop: IOSUnifiedCaptureStop?
    var sourceAdmission: IOSCameraAdmission?
    var selectedHandle: String?
    var timer: DispatchWorkItem?
    var lastGuidance: (code: String, network: String?)?
    var pendingFailure: IOSVaultFailure?
    var cleanup: Result<Void, IOSVaultFailure>?
    var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []

    init(id: String, handle: VaultNativeToken, alias: String, generation: Int64,
         lifetime: IOSQrLifetime, storageOwner: IOSVaultStorageGate.Owner, network: IOSVaultNetwork) {
      self.id = id; self.handle = handle; self.alias = alias
      self.generation = generation; self.lifetime = lifetime
      self.storageOwner = storageOwner; self.network = network
    }
  }

  private let now: () -> TimeInterval
  private let storageGate: IOSVaultStorageGate
  private let beginNative: () -> VaultQrLifetimeLeaseResult
  private let adoptAddressNative: AddressNative
  private let adoptRoundNative: RoundNative
  private let cancelNeutral: (VaultNativeToken) -> UInt32
  private let classifyAddress: ([UInt8]) -> IOSAddressClassification?
  private let selectedNetwork: () -> IOSVaultNetwork
  private let registerCamera: (String) -> Bool
  private let clearCamera: (String) -> Void
  private let completeCamera: (IOSCameraAdmission) -> Bool
  private let closeCamera: CloseCamera
  private let transferCamera: (IOSCameraAdmission, String) -> Bool
  private let adoptAddress: AdoptAddress
  private let adoptRound: AdoptRound
  private let cancelSelected: CancelSelected
  private let associatePresentation: (String, String, String, String) -> Bool
  private let retirePresentation: (String, @escaping () -> Void) -> Void
  private let presentationAbsent: (String) -> Bool
  private let event: ([String: Any]) -> Void
  private let selectedStateChanged: ([String: Any]) -> Void
  private var operation: Operation?
  private var selectedMailbox: IOSSelectedScanMailbox?
  private var nextGeneration: Int64 = 0
  private(set) var hasCleanupFault = false

  init(
    now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    storageGate: IOSVaultStorageGate,
    beginNative: @escaping () -> VaultQrLifetimeLeaseResult,
    adoptAddressNative: @escaping AddressNative,
    adoptRoundNative: @escaping RoundNative,
    cancelNeutral: @escaping (VaultNativeToken) -> UInt32,
    classifyAddress: @escaping ([UInt8]) -> IOSAddressClassification?,
    selectedNetwork: @escaping () -> IOSVaultNetwork,
    registerCamera: @escaping (String) -> Bool,
    clearCamera: @escaping (String) -> Void,
    completeCamera: @escaping (IOSCameraAdmission) -> Bool,
    closeCamera: @escaping CloseCamera = { _, _ in false },
    transferCamera: @escaping (IOSCameraAdmission, String) -> Bool = { _, _ in false },
    adoptAddress: @escaping AdoptAddress,
    adoptRound: @escaping AdoptRound,
    cancelSelected: @escaping CancelSelected,
    associatePresentation: @escaping (String, String, String, String) -> Bool,
    retirePresentation: @escaping (String, @escaping () -> Void) -> Void,
    presentationAbsent: @escaping (String) -> Bool,
    selectedStateChanged: @escaping ([String: Any]) -> Void,
    event: @escaping ([String: Any]) -> Void
  ) {
    self.now = now; self.storageGate = storageGate; self.beginNative = beginNative
    self.adoptAddressNative = adoptAddressNative; self.adoptRoundNative = adoptRoundNative
    self.cancelNeutral = cancelNeutral; self.classifyAddress = classifyAddress
    self.selectedNetwork = selectedNetwork
    self.registerCamera = registerCamera; self.clearCamera = clearCamera
    self.completeCamera = completeCamera; self.closeCamera = closeCamera
    self.transferCamera = transferCamera; self.adoptAddress = adoptAddress
    self.adoptRound = adoptRound; self.cancelSelected = cancelSelected; self.event = event
    self.associatePresentation = associatePresentation
    self.retirePresentation = retirePresentation; self.presentationAbsent = presentationAbsent
    self.selectedStateChanged = selectedStateChanged
  }

  var hasOwner: Bool { operation != nil }
  var currentId: String? { operation?.id }
  var hasPrivatePresentation: Bool { operation != nil }
  var requiresPrivacyCover: Bool { hasCleanupFault || operation?.phase == .retiring }
  func ownsHandle(_ alias: String) -> Bool { operation?.alias == alias }
  func ownsSelected(_ selection: IOSUnifiedScanCommand.Selection) -> Bool {
    operation?.phase == .passive && operation?.selection == selection
  }
  func storageOwner(for alias: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.alias == alias,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func allowsCamera(_ alias: String) -> Bool {
    guard let current = operation, current.alias == alias, current.phase == .scanning,
          current.storageOwner.isCurrent,
          current.lifetime.failure(now: now()) == nil else { return false }
    return true
  }

  func canPauseCamera(_ alias: String) -> Bool {
    guard let current = operation, current.alias == alias, current.phase == .scanning,
          current.storageOwner.isCurrent,
          current.lifetime.failure(now: now()) == nil else { return false }
    return true
  }

  func previewFailed(_ alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == alias else { return }
    if current.phase == .passive { retireSelected(current, failure: .unavailable) }
    else if current.phase == .transferring { setPendingFailure(.unavailable, on: current) }
    else if current.phase != .retiring { retireNeutral(current, failure: .unavailable) }
  }

  func cancelHandle(_ alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == alias else { return }
    if current.phase == .passive { retireSelected(current, failure: .cancelled) }
    else if current.phase == .transferring { setPendingFailure(.cancelled, on: current) }
    else if current.phase != .retiring { retireNeutral(current, failure: .cancelled) }
  }

  func start(id: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard IOSUnifiedScanCommand.identity(id) != nil else { return .failure(.invalidInput) }
    guard !hasCleanupFault, operation == nil else { return .failure(.busy) }
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { return .failure((error as? IOSVaultFailure) ?? .storage) }
    var begin = beginNative()
    defer { withUnsafeMutableBytes(of: &begin) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let nonzero = Self.nonzero(begin.lease)
    guard begin.status == 0, nonzero,
          let lifetime = IOSQrLifetime.capture(
            kind: begin.lifetime_kind, remainingMs: begin.remaining_ms, now: now()) else {
      if nonzero, !Self.released(cancelNeutral(begin.lease)) { hasCleanupFault = true; root.block() }
      root.close()
      return .failure(hasCleanupFault ? .storage : Self.failure(begin.status))
    }
    guard let alias = Self.hex(begin.lease) else {
      if !Self.released(cancelNeutral(begin.lease)) { hasCleanupFault = true; root.block() }
      root.close(); return .failure(hasCleanupFault ? .storage : .native)
    }
    nextGeneration = nextGeneration == Int64.max ? 1 : nextGeneration + 1
    let current = Operation(
      id: id, handle: begin.lease, alias: alias, generation: nextGeneration,
      lifetime: lifetime, storageOwner: root, network: selectedNetwork())
    operation = current
    scheduleExpiry(current)
    guard registerCamera(alias) else {
      retireNeutral(current, failure: .native)
      discardUnpublished(current)
      return .failure(hasCleanupFault ? .storage : .native)
    }
    guard let channelLifetime = lifetime.channelValue(now: now()) else {
      retireNeutral(current, failure: .expired)
      discardUnpublished(current)
      return .failure(.expired)
    }
    return .success([
      "version": 1, "id": id, "handle": alias, "generation": nextGeneration,
      "phase": "scanning", "lifetime": channelLifetime,
    ])
  }

  func receive(handle: String, fragment: String) -> IntakeResult {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == handle, current.phase == .scanning,
          current.storageOwner.isCurrent else { return .inactive }
    if current.lifetime.failure(now: now()) != nil {
      retireNeutral(current, failure: .expired); return .inactive
    }
    let bytes = Array(fragment.utf8)
    let isRound = !bytes.isEmpty && bytes.count <= IOSQrFrameValidator.maximumFragmentBytes &&
      bytes.allSatisfy { $0 < 128 } && fragment.hasPrefix("ur:bytes/") && fragment == fragment.lowercased()
    var isAddress = false
    var classifiedInput = false
    if !isRound, (1...4096).contains(bytes.count),
       bytes.allSatisfy({ $0 <= 0x7f }) {
      classifiedInput = true
      guard let classified = classifyAddress(bytes) else {
        retireNeutral(current, failure: .storage); return .inactive
      }
      guard classified.accepts(candidateLength: bytes.count) else {
        retireNeutral(current, failure: .storage); return .inactive
      }
      if classified.status != 0 {
        if classified.status != 1 {
          retireNeutral(current, failure: classified.status == 13 ? .unavailable : .native)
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
          guard publishGuidance(("unsupported_qr", nil), on: current) else { return .inactive }
        default:
          retireNeutral(current, failure: .storage); return .inactive
        }
      }
    }
    guard isRound || isAddress else {
      if !classifiedInput && bytes.count <= 4096 && bytes.contains(where: { !(0x21...0x7e).contains($0) }) {
        guard publishGuidance(("unsupported_qr", nil), on: current) else { return .inactive }
      }
      return .unsupported
    }
    guard !isAddress || bytes.count <= 512 else {
      retireNeutral(current, failure: .storage); return .inactive
    }
    current.lastGuidance = nil
    current.selection = isRound ? .request : .address
    current.frame = IOSUnifiedFrozenFrame(bytes)
    current.phase = .frozen
    return .candidate
  }

  func cameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.phase == .frozen,
          admission.purpose == .unified, admission.handle == current.alias,
          completeCamera(admission) else { return false }
    current.stop = IOSUnifiedCaptureStop(handle: current.alias, admission: admission)
    current.phase = .awaitingHidden
    guard let lifetime = current.lifetime.channelValue(now: now()) else {
      retireNeutral(current, failure: .expired); return false
    }
    event(envelope(current, phase: "candidate", result: ["lifetime": lifetime]))
    return true
  }

  func candidateRequiresTerminalClose(_ admission: IOSCameraAdmission) -> Bool {
    guard let current = operation, current.phase == .frozen,
          current.selection == .address,
          admission.purpose == .unified,
          admission.handle == current.alias else { return false }
    return true
  }

  func cameraFenced(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.phase == .frozen,
          current.selection == .request,
          admission.purpose == .unified,
          admission.handle == current.alias else { return false }
    current.sourceAdmission = admission
    current.phase = .awaitingHidden
    guard let lifetime = current.lifetime.channelValue(now: now()) else {
      retireNeutral(current, failure: .expired)
      return false
    }
    event(envelope(current, phase: "candidate", result: ["lifetime": lifetime]))
    return true
  }

  func acknowledgeHidden(
    _ command: IOSUnifiedScanCommand,
    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let current = matches(command), current.phase == .awaitingHidden,
          let selection = current.selection, let frame = current.frame,
          (selection == .request ? current.sourceAdmission != nil : current.stop != nil)
    else { completion(.failure(.cancelled)); return }
    if let failure = current.lifetime.failure(now: now()) {
      retireNeutral(current, failure: failure); completion(.failure(failure)); return
    }
    current.phase = .transferring
    let receive: (SelectionSession) -> Void = { selected in
      guard self.operation === current, current.phase == .transferring else {
        self.cancelSelected(selected.selection, current.id, selected.selectedHandle) { _ in }
        return
      }
      let terminalCapture = selected.selection == .address || selected.requestState == "scanReady"
      if terminalCapture && !self.associatePresentation(
        current.id, current.alias, selected.selectedHandle, selection.rawValue
      ) {
          self.cancelSelected(selection, current.id, selected.selectedHandle) { _ in }
          self.retireNeutral(current, failure: .storage)
          completion(.failure(.storage)); return
      }
      current.frame?.close(); current.frame = nil
      current.selectedHandle = selected.selectedHandle
      current.phase = .passive
      if let failure = current.pendingFailure {
        self.retireSelected(current, failure: failure)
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
        guard self.selectedMailbox == nil || self.selectedMailbox?.isRetired == true,
              let progress = selected.progress,
              let unique = progress["uniqueFragments"],
              let expected = progress["expectedFragments"],
              let lifetime = Self.wireLifetime(selected.session["lifetime"], now: self.now()),
              let mailbox = IOSSelectedScanMailbox(
                id: current.id, handle: selected.selectedHandle,
                generation: current.generation, lifetime: lifetime,
                progress: .init(unique: unique, expected: expected), now: self.now,
                changed: self.selectedStateChanged) else {
          self.cancelSelected(selection, current.id, selected.selectedHandle) { _ in }
          self.retireNeutral(current, failure: .storage)
          completion(.failure(.storage)); return
        }
        self.selectedMailbox = mailbox
        if selected.requestState == "scanReady",
           !mailbox.publishReady(
             .init(unique: unique, expected: expected), captureClosed: { current.stop != nil }) {
          self.cancelSelected(selection, current.id, selected.selectedHandle) { _ in }
          self.retireNeutral(current, failure: .storage)
          completion(.failure(.storage)); return
        }
      }
      completion(.success(reply))
    }
    let fail: (IOSVaultFailure) -> Void = { failure in
      guard self.operation === current else { completion(.failure(.cancelled)); return }
      current.frame?.close(); current.frame = nil
      self.retireNeutral(current, failure: failure)
      completion(.failure(failure))
    }
    switch selection {
    case .address:
      adoptAddressNative(current.handle, frame) { result in
        guard self.operation === current, current.phase == .transferring,
              let result, let stop = current.stop else {
          fail(self.operation === current ? .storage : .cancelled); return
        }
        switch self.adoptAddress(
          current.id, result, current.lifetime, current.storageOwner, frame, stop, current.network) {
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
      adoptRoundNative(current.handle, frame) { result in
        guard self.operation === current, current.phase == .transferring,
              let result else {
          fail(self.operation === current ? .storage : .cancelled); return
        }
        let adopt: (IOSUnifiedCaptureStop?) -> Void = { stop in
          guard self.operation === current, current.phase == .transferring else {
            fail(.cancelled)
            return
          }
          switch self.adoptRound(
            current.id, result, current.lifetime, current.storageOwner, stop) {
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
        if result.status == 0, result.frame_state == 3 {
          guard let admission = current.sourceAdmission,
                self.closeCamera(admission, { stop in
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
    guard let current = matches(command), current.phase == .passive,
          let selectedHandle = command.selectedHandle,
          current.selection == command.selection,
          current.selectedHandle == selectedHandle else { return .failure(.cancelled) }
    if command.selection == .request, current.stop == nil {
      guard let admission = current.sourceAdmission,
            transferCamera(admission, selectedHandle) else {
        return .failure(.storage)
      }
    }
    current.timer?.cancel(); current.stop = nil
    current.sourceAdmission = nil
    operation = nil
    return .success([
      "version": 1, "id": current.id, "handle": current.alias,
      "generation": current.generation, "status": "adopted",
    ])
  }

  func readSelected(_ command: IOSSelectedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    if let value = selectedMailbox?.read(command) { return value }
    return ["version": 1, "id": command.id, "handle": command.handle, "status": "absent"]
  }

  func consumeSelected(_ command: IOSSelectedScanCommand) -> [String: Any]? {
    precondition(Thread.isMainThread)
    return selectedMailbox?.consume(command)
  }

  func observeSelectedEvent(_ value: [String: Any], captureClosed: () -> Bool) {
    precondition(Thread.isMainThread)
    guard value["version"] as? Int == 1, value["kind"] as? String == "sharedSpend",
          let id = value["id"] as? String, let phase = value["phase"] as? String,
          let result = value["result"] as? [String: Any],
          let mailbox = selectedMailbox, mailbox.id == id else { return }
    switch phase {
    case "scanProgress":
      guard let unique = Self.strictUInt32(result["uniqueFragments"]),
            let expected = Self.strictUInt32(result["expectedFragments"]),
            let lifetime = Self.wireLifetime(result["lifetime"], now: now()) else {
        _ = mailbox.publishFailure(code: "native"); return
      }
      if !mailbox.publishProgress(.init(unique: unique, expected: expected), lifetime: lifetime) {
        _ = mailbox.publishFailure(code: "native")
      }
    case "scanReady":
      guard let unique = Self.strictUInt32(result["uniqueFragments"] ?? mailbox.currentProgress.unique),
            let expected = Self.strictUInt32(result["expectedFragments"] ?? mailbox.currentProgress.expected),
            mailbox.publishReady(.init(unique: unique, expected: expected), captureClosed: captureClosed) else {
        _ = mailbox.publishFailure(code: "native"); return
      }
    case "error":
      let stable = ["inactive", "busy", "cancelled", "expired", "denied", "unavailable",
                    "camera_permission", "network_mismatch", "resource_limit", "storage", "native"]
      let code = result["code"] as? String
      _ = mailbox.publishFailure(code: code.map(stable.contains) == true ? code! : "native")
    case "revoked": _ = mailbox.publishFailure(code: "cancelled", revoked: true)
    default: break
    }
  }

  /// The selected controller's ordinary terminal cleanup is also proof that a
  /// passive handoff can no longer be acknowledged. This closes only the exact
  /// wrapper; the selected controller already released the shared storage root.
  @discardableResult
  func selectedCleanupCompleted(
    _ selection: IOSUnifiedScanCommand.Selection, id: String
  ) -> Bool {
    precondition(Thread.isMainThread)
    var completed = false
    if selection == .request, selectedMailbox?.id == id {
      selectedMailbox?.retire()
      completed = true
    }
    guard let current = operation, current.phase == .passive,
          current.id == id, current.selection == selection,
          presentationAbsent(id) else { return completed }
    current.timer?.cancel()
    current.stop = nil
    operation = nil
    return true
  }

  func beginSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String
  ) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.phase == .passive,
          current.id == id, current.selection == selection,
          current.stop == nil, current.sourceAdmission != nil else { return }
    clearCamera(current.alias)
    current.sourceAdmission = nil
  }

  func cancel(_ command: IOSUnifiedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    guard let current = matches(command) else {
      return closeReply(command, status: "absent")
    }
    if current.phase == .transferring {
      setPendingFailure(.cancelled, on: current)
    } else if current.phase == .passive {
      retireSelected(current, failure: .cancelled)
    } else if current.phase != .retiring {
      retireNeutral(current, failure: .cancelled)
    }
    return closeReply(command, status: "revoked")
  }

  func acknowledgeCancelledHidden(
    _ command: IOSUnifiedScanCommand,
    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let current = matches(command) else {
      if hasCleanupFault { completion(.failure(.storage)) }
      else { completion(.success(closeReply(command, status: "closed"))) }
      return
    }
    current.cleanupWaiters.append { cleanup in
      completion(cleanup.map { self.closeReply(command, status: "closed") })
    }
    finishCleanup(current)
  }

  /// Transient inactive keeps the exact owner and original deadline.
  func didBecomeInactive() { precondition(Thread.isMainThread) }

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    if current.phase == .transferring { setPendingFailure(.cancelled, on: current) }
    else if current.phase == .passive { retireSelected(current, failure: .cancelled) }
    else if current.phase != .retiring { retireNeutral(current, failure: .cancelled) }
  }

  private func retireNeutral(_ current: Operation, failure: IOSVaultFailure) {
    guard operation === current, current.phase != .retiring else { return }
    current.phase = .retiring; current.timer?.cancel(); current.frame?.close(); current.frame = nil
    clearCamera(current.alias)
    let released = Self.released(cancelNeutral(current.handle))
    if failure == .storage || !released {
      hasCleanupFault = true
      current.storageOwner.block()
    }
    retirePresentation(current.id) {
      guard self.operation === current else { return }
      if !self.presentationAbsent(current.id) {
        self.hasCleanupFault = true; current.storageOwner.block()
      }
      current.storageOwner.close()
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
      if failure != .cancelled {
        self.event(self.envelope(current, phase: "error", result: ["code": Self.errorCode(failure)]))
      }
      self.finishCleanup(current)
    }
  }

  private func retireSelected(_ current: Operation, failure: IOSVaultFailure) {
    guard operation === current, current.phase != .retiring,
          let selection = current.selection, let selected = current.selectedHandle else {
      if current.phase == .retiring { return }
      hasCleanupFault = true; current.storageOwner.block(); return
    }
    current.phase = .retiring; current.timer?.cancel(); current.frame?.close(); current.frame = nil
    if current.stop == nil, current.sourceAdmission != nil {
      clearCamera(current.alias)
      current.sourceAdmission = nil
    }
    retirePresentation(current.id) {
      guard self.operation === current else { return }
      if !self.presentationAbsent(current.id) {
        self.hasCleanupFault = true; current.storageOwner.block()
      }
      self.cancelSelected(selection, current.id, selected) { cleanup in
        guard self.operation === current else { return }
        if case .failure = cleanup { self.hasCleanupFault = true; current.storageOwner.block() }
        current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
        if failure != .cancelled {
          self.event(self.envelope(
            current, phase: "error", result: ["code": Self.errorCode(failure)]))
        }
        self.finishCleanup(current)
      }
    }
  }

  private func finishCleanup(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup,
          !current.cleanupWaiters.isEmpty else { return }
    operation = nil
    let waiters = current.cleanupWaiters; current.cleanupWaiters.removeAll()
    waiters.forEach { $0(cleanup) }
  }

  private func setPendingFailure(_ failure: IOSVaultFailure, on current: Operation) {
    if current.pendingFailure == .expired { return }
    current.pendingFailure = failure
  }

  /// A failed start never publishes the handle needed for the hidden-close
  /// acknowledgement, so release the completed local record immediately.
  private func discardUnpublished(_ current: Operation) {
    guard operation === current, current.cleanup != nil else { return }
    operation = nil
  }

  private func matches(_ command: IOSUnifiedScanCommand) -> Operation? {
    guard let current = operation, command.id == current.id,
          command.handle == current.alias, command.generation == current.generation else { return nil }
    return current
  }

  private static func strictUInt32(_ value: Any?) -> UInt32? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number),
          number.int64Value >= 0, number.int64Value <= Int64(UInt32.max) else { return nil }
    return UInt32(number.int64Value)
  }

  private static func wireLifetime(_ value: Any?, now: TimeInterval) -> IOSQrLifetime? {
    guard let map = value as? [String: Any], let kind = map["kind"] as? String else { return nil }
    if kind == "untimed", Set(map.keys) == ["kind"] { return .untimed }
    guard kind == "timed", Set(map.keys) == ["kind", "remainingMs"],
          let remaining = strictUInt32(map["remainingMs"]) else { return nil }
    return IOSQrLifetime.capture(kind: IOSQrLifetime.timedTag, remainingMs: remaining, now: now)
  }

  private func scheduleExpiry(_ current: Operation) {
    guard case .timed(let deadline) = current.lifetime else { return }
    let timer = DispatchWorkItem { [weak self, weak current] in
      guard let self, let current, self.operation === current else { return }
      if current.phase == .passive { self.retireSelected(current, failure: .expired) }
      else if current.phase == .transferring { self.setPendingFailure(.expired, on: current) }
      else { self.retireNeutral(current, failure: .expired) }
    }
    current.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now()), execute: timer)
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
    guard operation === current, current.phase == .scanning,
          current.storageOwner.isCurrent, selectedNetwork() == current.network else {
      retireNeutral(current, failure: .storage)
      return false
    }
    if current.lastGuidance?.code == value.0 && current.lastGuidance?.network == value.1 { return true }
    current.lastGuidance = (value.0, value.1)
    event(envelope(current, phase: "unsupported", result: [
      "code": value.0, "detectedNetwork": value.1 ?? NSNull(),
    ]))
    return true
  }

  private func envelope(
    _ current: Operation, phase: String, result: [String: Any]
  ) -> [String: Any] {
    [
      "version": 1, "id": current.id, "handle": current.alias,
      "generation": current.generation, "phase": phase, "result": result,
    ]
  }

  private func closeReply(_ command: IOSUnifiedScanCommand, status: String) -> [String: Any] {
    [
      "version": 1, "id": command.id, "handle": command.handle!,
      "generation": command.generation!, "status": status,
    ]
  }

  private static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }
  private static func hex(_ token: VaultNativeToken) -> String? {
    guard nonzero(token) else { return nil }
    return withUnsafeBytes(of: token) { $0.map { String(format: "%02x", $0) }.joined() }
  }
  private static func released(_ status: UInt32) -> Bool { [UInt32(0), 2, 5].contains(status) }
  private static func failure(_ status: UInt32) -> IOSVaultFailure {
    switch status {
    case 4: return .busy
    case 5: return .expired
    case 7, 14, 15: return .unavailable
    case 9: return .storage
    case 11: return .networkMismatch
    case 13: return .resourceLimit
    default: return .native
    }
  }
  private static func errorCode(_ failure: IOSVaultFailure) -> String {
    let code = failure.channelCode
    return code.hasPrefix("vault_") ? String(code.dropFirst(6)) : code
  }
}
