import CoreFoundation
import Foundation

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
    @escaping (VaultNativeLeaseResult?) -> Void
  ) -> Void
  typealias RoundNative = (
    VaultNativeToken, IOSUnifiedFrozenFrame,
    @escaping (VaultRoundScanResult?) -> Void
  ) -> Void
  typealias AdoptAddress = (
    String, VaultNativeLeaseResult,
    IOSVaultStorageGate.Owner, IOSUnifiedFrozenFrame, IOSUnifiedCaptureStop, IOSVaultNetwork,
    (String) -> Bool
  ) -> Result<[String: Any], IOSVaultFailure>
  typealias AdoptRound = (
    String, VaultRoundScanResult,
    IOSVaultStorageGate.Owner, String, IOSUnifiedCaptureStop?
  ) -> Result<(session: [String: Any], requestState: String), IOSVaultFailure>
  /// The Bool marks a deliberate cancelUnifiedScan; the selected owner still
  /// requalifies it against its own lifecycle and failure state.
  typealias CancelSelected = (
    IOSUnifiedScanCommand.Selection, String, String, Bool,
    @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Void
  typealias CloseCamera = (
    IOSCameraAdmission, @escaping (IOSUnifiedCaptureStop?) -> Void
  ) -> Bool

  enum Phase { case scanning, frozen, awaitingHidden, transferring, passive, retiring }
  final class Operation {
    let id: String
    let handle: VaultNativeToken
    let alias: String
    let generation: Int64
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
    var lastGuidance: (code: String, network: String?)?
    var pendingFailure: IOSVaultFailure?
    var userCancelled = false
    var cleanup: Result<Void, IOSVaultFailure>?
    var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []

    init(id: String, handle: VaultNativeToken, alias: String, generation: Int64,
         storageOwner: IOSVaultStorageGate.Owner, network: IOSVaultNetwork,
         purpose: IOSUnifiedScanCommand.Purpose) {
      self.id = id; self.handle = handle; self.alias = alias
      self.generation = generation
      self.storageOwner = storageOwner; self.network = network
      self.purpose = purpose
    }
  }

  struct SelectedCaptureBinding {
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

  final class SelectedCleanupFlight {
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

  private let storageGate: IOSVaultStorageGate
  private let beginNative: () -> VaultNativeLeaseResult
  private let makeAlias: () -> String?
  private let adoptAddressNative: AddressNative
  private let adoptRoundNative: RoundNative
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
  private let cancelSelected: CancelSelected
  private let event: ([String: Any]) -> Void
  private let selectedStateChanged: ([String: Any]) -> Void
  private let keepAwake: (String, Bool) -> Void
  private let workEffects: IOSPrivateWorkEffects
  private let retireRoot: (IOSVaultStorageGate.Owner) -> Void
  private var operation: Operation? {
    didSet {
      guard oldValue?.id != operation?.id else { return }
      if let id = oldValue?.id { keepAwake(id, false) }
      if let id = operation?.id { keepAwake(id, true) }
    }
  }
  private var selectedMailbox: IOSSelectedScanMailbox?
  private var selectedCaptureBinding: SelectedCaptureBinding?
  private var selectedCleanupFlight: SelectedCleanupFlight?
  private var nextGeneration: Int64 = 0
  private(set) var hasCleanupFault = false

  init(
    workEffects: IOSPrivateWorkEffects,
    retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void,
    storageGate: IOSVaultStorageGate,
    beginNative: @escaping () -> VaultNativeLeaseResult,
    adoptAddressNative: @escaping AddressNative,
    adoptRoundNative: @escaping RoundNative,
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
    cancelSelected: @escaping CancelSelected,
    selectedStateChanged: @escaping ([String: Any]) -> Void,
    event: @escaping ([String: Any]) -> Void,
    keepAwake: @escaping (String, Bool) -> Void = { _, _ in },
    makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias
  ) {
    self.storageGate = storageGate; self.beginNative = beginNative
    self.adoptAddressNative = adoptAddressNative; self.adoptRoundNative = adoptRoundNative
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
    self.keepAwake = keepAwake
    self.makeAlias = makeAlias
    self.workEffects = workEffects; self.retireRoot = retireRoot
  }

  // A short-lived view of the same coordinator. Only the transfer extension
  // can construct the access value. Writes still run the operation observer.
  struct TransferContext {
    fileprivate let owner: IOSUnifiedScanCoordinator
    func markCleanupFault() { owner.hasCleanupFault = true }
    func matches(_ command: IOSUnifiedScanCommand) -> Operation? { owner.matches(command) }
    func retireNeutral(_ current: Operation, failure: IOSVaultFailure, terminalCode: String? = nil) {
      owner.retireNeutral(current, failure: failure, terminalCode: terminalCode)
    }
    func retireSelected(_ current: Operation, failure: IOSVaultFailure) {
      owner.retireSelected(current, failure: failure)
    }
    var operation: Operation? {
      get { owner.operation }
      nonmutating set { owner.operation = newValue }
    }
    var selectedMailbox: IOSSelectedScanMailbox? {
      get { owner.selectedMailbox }
      nonmutating set { owner.selectedMailbox = newValue }
    }
    var selectedCaptureBinding: SelectedCaptureBinding? {
      get { owner.selectedCaptureBinding }
      nonmutating set { owner.selectedCaptureBinding = newValue }
    }
    var selectedCleanupFlight: SelectedCleanupFlight? {
      get { owner.selectedCleanupFlight }
      nonmutating set { owner.selectedCleanupFlight = newValue }
    }
    var nextGeneration: Int64 {
      get { owner.nextGeneration }
      nonmutating set { owner.nextGeneration = newValue }
    }
    var storageGate: IOSVaultStorageGate { owner.storageGate }
    var beginNative: () -> VaultNativeLeaseResult { owner.beginNative }
    var makeAlias: () -> String? { owner.makeAlias }
    var adoptAddressNative: AddressNative { owner.adoptAddressNative }
    var adoptRoundNative: RoundNative { owner.adoptRoundNative }
    var prepareRoundHandle: () -> String? { owner.prepareRoundHandle }
    var cancelNeutral: (VaultNativeToken) -> UInt32 { owner.cancelNeutral }
    var classifyAddress: ([UInt8]) -> IOSAddressClassification? { owner.classifyAddress }
    var classifyRequestType: ([UInt8]) -> UInt32 { owner.classifyRequestType }
    var selectedNetwork: () -> IOSVaultNetwork { owner.selectedNetwork }
    var registerCamera: (String) -> Bool { owner.registerCamera }
    var clearCamera: (String) -> Void { owner.clearCamera }
    var closeCamera: CloseCamera { owner.closeCamera }
    var transferCamera: (IOSCameraAdmission, String) -> Bool { owner.transferCamera }
    var captureRegistry: IOSCaptureCleanupRegistry { owner.captureRegistry }
    var releaseCaptureRoot: (IOSCaptureCleanupRecord) -> Bool { owner.releaseCaptureRoot }
    var adoptAddress: AdoptAddress { owner.adoptAddress }
    var adoptRound: AdoptRound { owner.adoptRound }
    var cancelSelected: CancelSelected { owner.cancelSelected }
    var event: ([String: Any]) -> Void { owner.event }
    var selectedStateChanged: ([String: Any]) -> Void { owner.selectedStateChanged }
    var keepAwake: (String, Bool) -> Void { owner.keepAwake }
    var workEffects: IOSPrivateWorkEffects { owner.workEffects }
    var retireRoot: (IOSVaultStorageGate.Owner) -> Void { owner.retireRoot }
  }

  func transferContext(_: TransferAccess) -> TransferContext { TransferContext(owner: self) }

  var hasOwner: Bool { operation != nil }
  var currentId: String? { operation?.id }
  var hasPrivatePresentation: Bool { operation != nil }
  var requiresPrivacyCover: Bool { hasCleanupFault || operation?.phase == .retiring }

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

  func cancel(_ command: IOSUnifiedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    guard let current = matches(command) else {
      return closeReply(command, status: "absent")
    }
    if current.phase == .transferring {
      setPendingFailure(.cancelled, on: current, userCancelled: true)
    } else if current.phase == .passive {
      current.userCancelled = true
      retireSelected(current, failure: .cancelled)
    } else if current.phase != .retiring {
      current.userCancelled = true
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

  /// Transient inactive keeps the exact owner.
  func didBecomeInactive() {
    precondition(Thread.isMainThread)
    if let current = operation { keepAwake(current.id, false) }
  }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, let current = operation, current.phase == .scanning,
          current.storageOwner.isCurrent else { return }
    keepAwake(current.id, true)
  }

  /// A selected scanner may outlive its preview while retirement awaits hidden ACK.
  func restoreSelectedRequestKeepAwake(_ restore: () -> Void) {
    precondition(Thread.isMainThread)
    guard operation == nil || ownsSelected(.request) else { return }
    restore()
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    keepAwake(current.id, false)
    if current.phase == .transferring { setPendingFailure(.cancelled, on: current) }
    else if current.phase == .passive { retireSelected(current, failure: .cancelled) }
    else if current.phase != .retiring { retireNeutral(current, failure: .cancelled) }
  }

  private func retireNeutral(
    _ current: Operation, failure: IOSVaultFailure, terminalCode: String? = nil
  ) {
    guard operation === current, current.phase != .retiring else { return }
    keepAwake(current.id, false)
    current.phase = .retiring; current.frame?.close(); current.frame = nil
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
        let result: [String: Any]
        if let terminalCode {
          result = ["code": self.hasCleanupFault ? Self.errorCode(.storage) : terminalCode]
        } else {
          result = failure.signingErrorResult
        }
        self.event(self.envelope(current, phase: "error", result: result))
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
    keepAwake(current.id, false)
    current.phase = .retiring; current.frame?.close(); current.frame = nil
    closeCapture(current, failure: failure) { capture in
      guard self.operation === current else { return }
      if case .failure = capture { self.hasCleanupFault = true; current.storageOwner.block() }
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : capture
      if failure != .cancelled {
        self.event(self.envelope(
          current, phase: "error", result: failure.signingErrorResult))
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
      waiters.forEach { $0(self.hasCleanupFault ? .failure(.storage) : .success(())) }
    }
    if let selection = current.selection, let selected = current.selectedHandle {
      cancelSelected(selection, current.id, selected, current.userCancelled, finish)
    } else {
      finish(.success(()))
    }
  }

  private func setPendingFailure(_ failure: IOSVaultFailure, on current: Operation,
                                 userCancelled: Bool = false) {
    keepAwake(current.id, false)
    if current.pendingFailure == .expired { current.userCancelled = false; return }
    current.pendingFailure = failure
    current.userCancelled = userCancelled
  }

  private func matches(_ command: IOSUnifiedScanCommand) -> Operation? {
    guard let current = operation, command.id == current.id,
          command.handle == current.alias, command.generation == current.generation else { return nil }
    return current
  }

  func envelope(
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

  static func released(_ status: UInt32) -> Bool { VaultNativeStatusTable.releasedStatuses.contains(status) }
  static func errorCode(_ failure: IOSVaultFailure) -> String {
    let code = failure.channelCode
    return code.hasPrefix("vault_") ? String(code.dropFirst(6)) : code
  }
}
