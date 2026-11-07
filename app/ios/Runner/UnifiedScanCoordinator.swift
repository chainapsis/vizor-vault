import CoreFoundation
import Foundation

struct IOSUnifiedScanCommand: Equatable {
  enum Selection: String { case request, address }
  enum Purpose: String { case any, address }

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
  let purpose: Purpose?

  static func parse(method: String, arguments: Any?) -> IOSUnifiedScanCommand? {
    guard methods.contains(method), let source = arguments as? [String: Any],
          let id = identity(source["id"])
    else { return nil }
    if method == "startUnifiedScan" {
      guard Set(source.keys) == ["version", "id", "purpose"],
            strictInteger(source["version"]) == 2,
            let raw = source["purpose"] as? String,
            let purpose = Purpose(rawValue: raw) else { return nil }
      return IOSUnifiedScanCommand(
        method: method, id: id, handle: nil, generation: nil,
        selection: nil, selectedHandle: nil, purpose: purpose)
    }
    guard strictInteger(source["version"]) == 1 else { return nil }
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
        selection: nil, selectedHandle: nil, purpose: nil)
    }
    guard let raw = source["selection"] as? String,
          let selection = Selection(rawValue: raw),
          let selected = identity(source["selectedHandle"]), selected != handle
    else { return nil }
    return IOSUnifiedScanCommand(
      method: method, id: id, handle: handle, generation: generation,
      selection: selection, selectedHandle: selected, purpose: nil)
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
  typealias SpendNative = (
    VaultNativeToken, IOSUnifiedFrozenFrame,
    @escaping (VaultSpendScanResult?) -> Void
  ) -> Void
  typealias AdoptAddress = (
    String, VaultQrLifetimeLeaseResult, IOSQrLifetime,
    IOSVaultStorageGate.Owner, IOSUnifiedFrozenFrame, IOSUnifiedCaptureStop, IOSVaultNetwork,
    (String) -> Bool
  ) -> Result<[String: Any], IOSVaultFailure>
  typealias AdoptRound = (
    String, VaultRoundScanResult, IOSQrLifetime,
    IOSVaultStorageGate.Owner, String, IOSUnifiedCaptureStop?
  ) -> Result<(session: [String: Any], requestState: String), IOSVaultFailure>
  typealias AdoptSpend = (
    String, VaultSpendScanResult, IOSQrLifetime,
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
    let purpose: IOSUnifiedScanCommand.Purpose
    var phase: Phase = .scanning
    var selection: IOSUnifiedScanCommand.Selection?
    var requestType: UInt32?
    var frame: IOSUnifiedFrozenFrame?
    var stop: IOSUnifiedCaptureStop?
    var sourceAdmission: IOSCameraAdmission?
    var captureRecord: IOSCaptureCleanupRecord?
    var sourceConsumer: IOSCaptureConsumer?
    var selectedConsumer: IOSCaptureConsumer?
    var terminalSourceConsumer: IOSCaptureConsumer?
    var selectedHandle: String?
    var timer: DispatchWorkItem?
    var lastGuidance: (code: String, network: String?)?
    var pendingFailure: IOSVaultFailure?
    var cleanup: Result<Void, IOSVaultFailure>?
    var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []

    init(id: String, handle: VaultNativeToken, alias: String, generation: Int64,
         lifetime: IOSQrLifetime, storageOwner: IOSVaultStorageGate.Owner, network: IOSVaultNetwork,
         purpose: IOSUnifiedScanCommand.Purpose) {
      self.id = id; self.handle = handle; self.alias = alias
      self.generation = generation; self.lifetime = lifetime
      self.storageOwner = storageOwner; self.network = network
      self.purpose = purpose
    }
  }

  private struct SelectedCaptureBinding {
    let id: String
    let selection: IOSUnifiedScanCommand.Selection
    let consumer: IOSCaptureConsumer
    let record: IOSCaptureCleanupRecord
    let storageOwner: IOSVaultStorageGate.Owner
    /// Metadata-only release barrier. Camera work drains independently; the
    /// shared root remains reserved until the rendered-hidden acknowledgement
    /// releases the exact retained capture.
    let rootReleaseUse: IOSVaultStorageGate.Use
    var selectionAcknowledged: Bool
  }

  private final class SelectedCleanupFlight {
    let id: String
    let selection: IOSUnifiedScanCommand.Selection
    let record: IOSCaptureCleanupRecord
    var hiddenConsumer: IOSCaptureConsumer?
    var result: Bool?
    var waiters: [(Bool) -> Void] = []

    init(
      id: String,
      selection: IOSUnifiedScanCommand.Selection,
      record: IOSCaptureCleanupRecord
    ) {
      self.id = id
      self.selection = selection
      self.record = record
    }
  }

  private let now: () -> TimeInterval
  private let storageGate: IOSVaultStorageGate
  private let beginNative: () -> VaultQrLifetimeLeaseResult
  private let adoptAddressNative: AddressNative
  private let adoptRoundNative: RoundNative
  private let adoptSpendNative: SpendNative
  private let prepareRoundHandle: () -> String?
  private let cancelNeutral: (VaultNativeToken) -> UInt32
  private let classifyAddress: ([UInt8]) -> IOSAddressClassification?
  private let classifyRequestType: ([UInt8]) -> UInt32
  private let selectedNetwork: () -> IOSVaultNetwork
  private let registerCamera: (String) -> Bool
  private let clearCamera: (String) -> Void
  private let closeCamera: CloseCamera
  private let transferCamera: (IOSCameraAdmission, String) -> Bool
  private let captureRegistry: IOSCaptureCleanupRegistry
  private let releaseCaptureRoot: (IOSCaptureCleanupRecord) -> Bool
  private let adoptAddress: AdoptAddress
  private let adoptRound: AdoptRound
  private let adoptSpend: AdoptSpend
  private let cancelSelected: CancelSelected
  private let event: ([String: Any]) -> Void
  private let selectedStateChanged: ([String: Any]) -> Void
  private var operation: Operation?
  private var selectedMailbox: IOSSelectedScanMailbox?
  private var selectedCaptureBinding: SelectedCaptureBinding?
  private var selectedCleanupFlight: SelectedCleanupFlight?
  private var nextGeneration: Int64 = 0
  private(set) var hasCleanupFault = false

  init(
    now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    storageGate: IOSVaultStorageGate,
    beginNative: @escaping () -> VaultQrLifetimeLeaseResult,
    adoptAddressNative: @escaping AddressNative,
    adoptRoundNative: @escaping RoundNative,
    adoptSpendNative: @escaping SpendNative,
    prepareRoundHandle: @escaping () -> String? = { nil },
    cancelNeutral: @escaping (VaultNativeToken) -> UInt32,
    classifyAddress: @escaping ([UInt8]) -> IOSAddressClassification?,
    classifyRequestType: @escaping ([UInt8]) -> UInt32 = { bytes in
      bytes.withUnsafeBufferPointer { vault_ur_message_type($0.baseAddress, $0.count) }
    },
    selectedNetwork: @escaping () -> IOSVaultNetwork,
    registerCamera: @escaping (String) -> Bool,
    clearCamera: @escaping (String) -> Void,
    closeCamera: @escaping CloseCamera = { _, _ in false },
    transferCamera: @escaping (IOSCameraAdmission, String) -> Bool = { _, _ in false },
    captureRegistry: IOSCaptureCleanupRegistry = IOSCaptureCleanupRegistry(),
    releaseCaptureRoot: @escaping (IOSCaptureCleanupRecord) -> Bool = { _ in false },
    adoptAddress: @escaping AdoptAddress,
    adoptRound: @escaping AdoptRound,
    adoptSpend: @escaping AdoptSpend,
    cancelSelected: @escaping CancelSelected,
    selectedStateChanged: @escaping ([String: Any]) -> Void,
    event: @escaping ([String: Any]) -> Void
  ) {
    self.now = now; self.storageGate = storageGate; self.beginNative = beginNative
    self.adoptAddressNative = adoptAddressNative; self.adoptRoundNative = adoptRoundNative
    self.adoptSpendNative = adoptSpendNative; self.adoptSpend = adoptSpend
    self.prepareRoundHandle = prepareRoundHandle
    self.cancelNeutral = cancelNeutral; self.classifyAddress = classifyAddress
    self.classifyRequestType = classifyRequestType
    self.selectedNetwork = selectedNetwork
    self.registerCamera = registerCamera; self.clearCamera = clearCamera
    self.closeCamera = closeCamera
    self.transferCamera = transferCamera; self.adoptAddress = adoptAddress
    self.captureRegistry = captureRegistry; self.releaseCaptureRoot = releaseCaptureRoot
    self.adoptRound = adoptRound; self.cancelSelected = cancelSelected; self.event = event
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

  func captureSource(for admission: IOSCameraAdmission) -> IOSCaptureConsumer? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == admission.handle,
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
    return true
  }

  func captureInstallationFailed(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.phase == .scanning,
          current.alias == admission.handle,
          admission.purpose == .unified,
          current.captureRecord == nil else { return false }
    current.phase = .retiring
    current.timer?.cancel()
    current.storageOwner.block()
    hasCleanupFault = true
    _ = cancelNeutral(current.handle)
    current.cleanup = .failure(.storage)
    event(envelope(current, phase: "error", result: ["code": "storage"]))
    return true
  }

  func prepareTerminalAddressCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.phase == .frozen,
          current.selection == .address,
          current.sourceAdmission == nil,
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
    guard operation === current, current.phase == .transferring,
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
    guard operation === current, current.phase == .transferring,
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
      hasCleanupFault = true
      return true
    }
    if let binding = selectedCaptureBinding, binding.record === record {
      binding.storageOwner.block()
      hasCleanupFault = true
      return true
    }
    return false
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

  func start(id: String, purpose: IOSUnifiedScanCommand.Purpose) -> Result<[String: Any], IOSVaultFailure> {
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
      lifetime: lifetime, storageOwner: root, network: selectedNetwork(), purpose: purpose)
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
    let boundedAscii = !bytes.isEmpty && bytes.count <= IOSQrFrameValidator.maximumFragmentBytes &&
      bytes.allSatisfy { $0 < 128 }
    let messageType = boundedAscii ? classifyRequestType(bytes) : VAULT_UR_UNKNOWN.rawValue
    if messageType == VAULT_UR_UNSUPPORTED_PROTOCOL.rawValue {
      retireNeutral(current, failure: .unsupportedVersion)
      return .inactive
    }
    let requestTypes = [VAULT_UR_SIGN_REQUEST.rawValue, VAULT_UR_ROUND_REQUEST.rawValue,
                        VAULT_UR_BATCH_REQUEST.rawValue]
    let isRequest = boundedAscii && requestTypes.contains(messageType) && fragment == fragment.lowercased()
    if isRequest && current.purpose == .address {
      retireNeutral(current, failure: .unsupportedRequest,
        terminalCode: "scan_purpose_request_not_allowed")
      return .inactive
    }
    if boundedAscii && ((!requestTypes.contains(messageType) && messageType != VAULT_UR_UNKNOWN.rawValue) ||
                        (messageType == VAULT_UR_UNKNOWN.rawValue && fragment.hasPrefix("ur:"))) {
      retireNeutral(current, failure: .unsupportedRequest)
      return .inactive
    }
    var isAddress = false
    var classifiedInput = false
    if !isRequest, (1...4096).contains(bytes.count),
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
          let prefix = Array("zcash:".utf8)
          let paymentLink = bytes.count > prefix.count && bytes.starts(with: prefix) &&
            bytes.allSatisfy { (0x21...0x7e).contains($0) }
          let guidance = paymentLink ? "payment_link" : "unsupported_qr"
          guard publishGuidance((guidance, nil), on: current) else { return .inactive }
        default:
          retireNeutral(current, failure: .storage); return .inactive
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
      retireNeutral(current, failure: .storage); return .inactive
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
    guard let current = operation, current.phase == .frozen,
          admission.purpose == .unified, admission.handle == current.alias,
          let record = current.captureRecord,
          record.captureClosedAppDrained else { return false }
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
          admission.handle == current.alias,
          let record = current.captureRecord,
          record.sourceQuiescent else { return false }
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
          let record = current.captureRecord,
          let sourceConsumer = current.sourceConsumer,
          (selection == .request ? current.sourceAdmission != nil : current.stop != nil)
    else { completion(.failure(.cancelled)); return }
    if let failure = current.lifetime.failure(now: now()) {
      retireNeutral(current, failure: failure); completion(.failure(failure)); return
    }
    guard record.consumedFirstFragment(sourceConsumer) else {
      retireNeutral(current, failure: .storage)
      completion(.failure(.storage))
      return
    }
    current.phase = .transferring
    let receive: (SelectionSession) -> Void = { selected in
      guard self.operation === current, current.phase == .transferring else {
        self.cancelSelected(selected.selection, current.id, selected.selectedHandle) { _ in }
        return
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
                signingRound: current.requestType == VAULT_UR_ROUND_REQUEST.rawValue,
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
          current.id, result, current.lifetime, current.storageOwner, frame, stop,
          current.network, { self.bindAddressCapture($0, on: current) }) {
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
      if current.requestType == VAULT_UR_SIGN_REQUEST.rawValue ||
         current.requestType == VAULT_UR_BATCH_REQUEST.rawValue {
        var receivedResult = false
        adoptSpendNative(current.handle, frame) { result in
          guard !receivedResult else { return }
          receivedResult = true
          var handedOff = false
          let failSpend: (IOSVaultFailure) -> Void = { failure in
            if !handedOff, let result, Self.nonzero(result.handle),
               !Self.released(self.cancelNeutral(result.handle)) {
              self.hasCleanupFault = true
              current.storageOwner.block()
              fail(.storage)
            } else { fail(failure) }
          }
          guard self.operation === current, current.phase == .transferring,
                let result else {
            failSpend(self.operation === current ? .storage : .cancelled)
            return
          }
          if result.status != 0 && result.status != 4 {
            let canonical = !Self.nonzero(result.handle) && result.unique_fragments == 0 &&
              result.expected_fragments == 0
            failSpend(canonical ? Self.failure(result.status) : .native)
            return
          }
          let ready = result.status == 0
          guard let selectedHandle = Self.hex(result.handle),
                selectedHandle != current.alias,
                self.bindRequestCapture(selectedHandle, ready: ready, on: current) else {
            failSpend(.storage)
            return
          }
          let adopt: (IOSUnifiedCaptureStop?) -> Void = { stop in
            guard self.operation === current, current.phase == .transferring else {
              failSpend(.cancelled)
              return
            }
            switch self.adoptSpend(
              current.id, result, current.lifetime, current.storageOwner, stop) {
            case .failure(let failure): failSpend(failure)
            case .success(let selected):
              handedOff = true
              guard IOSUnifiedScanCommand.identity(selected.session["handle"]) == selectedHandle else {
                self.cancelSelected(.request, current.id, selectedHandle) { _ in }
                fail(.storage)
                return
              }
              receive(SelectionSession(
                selection: .request, selectedHandle: selectedHandle,
                session: selected.session, requestState: selected.requestState,
                progress: ["uniqueFragments": result.unique_fragments,
                           "expectedFragments": result.expected_fragments]))
            }
          }
          if ready {
            guard let admission = current.sourceAdmission,
                  self.closeCamera(admission, { stop in
                    guard let stop else { failSpend(.storage); return }
                    current.stop = stop
                    adopt(stop)
                  }) else {
              failSpend(.storage)
              return
            }
          } else { adopt(nil) }
        }
        return
      }
      guard current.requestType == VAULT_UR_ROUND_REQUEST.rawValue else {
        fail(.unsupportedRequest)
        return
      }
      adoptRoundNative(current.handle, frame) { result in
        guard self.operation === current, current.phase == .transferring,
              let result else {
          fail(self.operation === current ? .storage : .cancelled); return
        }
        if [UInt32(1), 3, 8, 11, 13, 19, 20, 21, 22, 23, 26].contains(result.status), !Self.nonzero(result.scan),
           result.unique_fragments == 0, result.expected_fragments == 0,
           result.lifetime_kind == 0, result.remaining_ms == 0,
           result.frame_state == 0 {
          fail(Self.failure(result.status))
          return
        }
        let ready = result.status == 0 && result.frame_state == 3
        guard let selectedHandle = self.prepareRoundHandle(),
              self.bindRequestCapture(selectedHandle, ready: ready, on: current) else {
          fail(.storage)
          return
        }
        let adopt: (IOSUnifiedCaptureStop?) -> Void = { stop in
          guard self.operation === current, current.phase == .transferring else {
            fail(.cancelled)
            return
          }
          switch self.adoptRound(
            current.id, result, current.lifetime, current.storageOwner,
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
    if let operation, operation.id == command.id, operation.phase == .passive {
      operation.timer?.cancel()
      operation.stop = nil
      self.operation = nil
    }
    if selection == .request, selectedMailbox?.id == command.id {
      selectedMailbox?.retire()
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
    guard let current = operation, current.phase == .passive else { return false }
    return current.id == id && current.selection == selection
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
                    "camera_permission", "network_mismatch", "resource_limit", "storage", "native",
                    "one_time_address_verification_disabled"]
      let code = result["code"] as? String
      _ = mailbox.publishFailure(code: code.map(stable.contains) == true ? code! : "native")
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
    if selection == .request, selectedMailbox?.id == id {
      selectedMailbox?.retire()
      completed = true
    }
    guard let current = operation, current.phase == .passive,
          current.id == id, current.selection == selection,
          current.captureRecord == nil else { return completed }
    current.timer?.cancel()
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
    guard let current = operation, current.phase == .passive,
          current.id == id, current.selection == selection,
          current.stop == nil, current.sourceAdmission != nil else { return }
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

  private func retireNeutral(
    _ current: Operation, failure: IOSVaultFailure, terminalCode: String? = nil
  ) {
    guard operation === current, current.phase != .retiring else { return }
    current.phase = .retiring; current.timer?.cancel(); current.frame?.close(); current.frame = nil
    let released = Self.released(cancelNeutral(current.handle))
    if failure == .storage || !released {
      hasCleanupFault = true
      current.storageOwner.block()
    }
    closeCapture(current, failure: failure) { capture in
      guard self.operation === current else { return }
      if case .failure = capture { self.hasCleanupFault = true; current.storageOwner.block() }
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : capture
      if failure != .cancelled {
        let code: String
        if let terminalCode {
          code = self.hasCleanupFault ? Self.errorCode(.storage) : terminalCode
        } else {
          code = Self.errorCode(failure)
        }
        self.event(self.envelope(current, phase: "error", result: ["code": code]))
      }
      self.finishCleanup(current)
    }
  }

  private func retireSelected(_ current: Operation, failure: IOSVaultFailure) {
    guard operation === current, current.phase != .retiring,
          current.selection != nil, current.selectedHandle != nil else {
      if current.phase == .retiring { return }
      hasCleanupFault = true; current.storageOwner.block(); return
    }
    current.phase = .retiring; current.timer?.cancel(); current.frame?.close(); current.frame = nil
    closeCapture(current, failure: failure) { capture in
      guard self.operation === current else { return }
      if case .failure = capture { self.hasCleanupFault = true; current.storageOwner.block() }
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : capture
      if failure != .cancelled {
        self.event(self.envelope(
          current, phase: "error", result: ["code": Self.errorCode(failure)]))
      }
      self.finishCleanup(current)
    }
  }

  private func closeCapture(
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
    case .completed(let result): completion(result)
    case nil: completion(.failure(.storage))
    }
  }

  private func finalizeCaptureHidden(_ current: Operation) -> Result<Void, IOSVaultFailure> {
    guard let record = current.captureRecord,
          let source = current.sourceConsumer else { return .success(()) }
    if record.hiddenAndRootReleased { return .success(()) }
    guard record.acknowledgeHidden(consumer: source),
          releaseCaptureRoot(record),
          record.markRootReleased(capture: record.identity),
          captureRegistry.retire(record) else { return .failure(.storage) }
    if let binding = selectedCaptureBinding, binding.record === record {
      binding.rootReleaseUse.close()
      selectedCaptureBinding = nil
    }
    if selectedMailbox?.id == current.id { selectedMailbox?.retire() }
    return .success(())
  }

  private func finishCleanup(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup,
          !current.cleanupWaiters.isEmpty else { return }
    let waiters = current.cleanupWaiters; current.cleanupWaiters.removeAll()
    guard case .success = cleanup else {
      waiters.forEach { $0(cleanup) }
      return
    }
    let finish: (Result<Void, IOSVaultFailure>) -> Void = { logical in
      guard self.operation === current else { return }
      if case .failure = logical {
        self.hasCleanupFault = true
        current.storageOwner.block()
        current.cleanup = .failure(.storage)
        waiters.forEach { $0(.failure(.storage)) }
        return
      }
      let hidden = self.finalizeCaptureHidden(current)
      if case .failure = hidden {
        self.hasCleanupFault = true
        current.storageOwner.block()
        current.cleanup = .failure(.storage)
        waiters.forEach { $0(.failure(.storage)) }
        return
      }
      current.storageOwner.close()
      self.operation = nil
      waiters.forEach { $0(.success(())) }
    }
    if let selection = current.selection, let selected = current.selectedHandle {
      cancelSelected(selection, current.id, selected, finish)
    } else {
      finish(.success(()))
    }
  }

  private func setPendingFailure(_ failure: IOSVaultFailure, on current: Operation) {
    if current.pendingFailure == .expired { return }
    current.pendingFailure = failure
  }

  /// A failed start never publishes the handle needed for the hidden-close
  /// acknowledgement, so release the completed local record immediately.
  private func discardUnpublished(_ current: Operation) {
    guard operation === current, current.cleanup != nil else { return }
    current.storageOwner.close()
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
    case 19: return .unsupportedAddress
    case 20: return .consensusBranchExpiry
    case 21: return .oneTimeAddressVerificationDisabled
    case 22: return .unsupportedRequest
    case 23: return .unsupportedVersion
    default: return IOSVaultFailure.requestRefusal(status) ?? .native
    }
  }
  private static func errorCode(_ failure: IOSVaultFailure) -> String {
    let code = failure.channelCode
    return code.hasPrefix("vault_") ? String(code.dropFirst(6)) : code
  }
}
