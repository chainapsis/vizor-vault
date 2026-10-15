import Foundation

extension IOSVaultReviewProfile {
  var wireName: String {
    switch self {
    case .ordinary: "ordinary_v1"
    case .multipleRecipientV1: "multiple_recipient_v1"
    case .mixedPoolV1: "mixed_pool_v1"
    case .independentTransactionBatchV1: "independent_transaction_batch_v1"
    case .linkedTexV1: "linked_tex_v1"
    }
  }
}

final class IOSVaultReviewBinding {
  private enum Value {
    case ordinary(HazeNativeBinding)
    case independentBatch(HazeNativeBatchBinding)
    case linkedTex(HazeNativeLinkedTexBinding)
  }
  private var value: Value
  let profile: IOSVaultReviewProfile
  private let handle: String
  private var closed = false
  private init(_ value: Value, handle: String, profile: IOSVaultReviewProfile) {
    self.value = value; self.handle = handle; self.profile = profile
  }
  func matchesHandle(_ handle: String) -> Bool { !closed && self.handle == handle }
  func matches(_ other: IOSVaultReviewBinding) -> Bool {
    guard !closed, !other.closed else { return false }
    guard profile == other.profile else { return false }
    switch (value, other.value) {
    case (.ordinary(let first), .ordinary(let second)):
      return withUnsafeBytes(of: first) { a in withUnsafeBytes(of: second) { a.elementsEqual($0) } }
    case (.independentBatch(let first), .independentBatch(let second)):
      return withUnsafeBytes(of: first) { a in withUnsafeBytes(of: second) { a.elementsEqual($0) } }
    case (.linkedTex(let first), .linkedTex(let second)):
      return withUnsafeBytes(of: first) { a in withUnsafeBytes(of: second) { a.elementsEqual($0) } }
    default: return false
    }
  }
  func withBinding<T>(ordinary: (HazeNativeBinding) -> T,
                      independentBatch: (HazeNativeBatchBinding) -> T,
                      linkedTex: (HazeNativeLinkedTexBinding) -> T) -> T? {
    guard !closed else { return nil }
    switch value {
    case .ordinary(let binding): return ordinary(binding)
    case .independentBatch(let binding): return independentBatch(binding)
    case .linkedTex(let binding): return linkedTex(binding)
    }
  }
  // Keeps the released ordinary binding accessor source-compatible while
  // disjoint batch and linked-TEX profiles require explicit variant routing.
  func withBinding<T>(_ ordinary: (HazeNativeBinding) -> T) -> T? {
    guard !closed else { return nil }
    guard case .ordinary(let binding) = value else { return nil }
    return ordinary(binding)
  }
  func close() {
    closed = true
    switch value {
    case .ordinary(var binding):
      withUnsafeMutableBytes(of: &binding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      value = .ordinary(binding)
    case .independentBatch(var binding):
      withUnsafeMutableBytes(of: &binding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      value = .independentBatch(binding)
    case .linkedTex(var binding):
      withUnsafeMutableBytes(of: &binding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      value = .linkedTex(binding)
    }
  }
  deinit { close() }

  static func fromCompleted(
    _ source: [String: Any],
    handle: String,
    profile: IOSVaultReviewProfile = .ordinary
  ) -> IOSVaultReviewBinding? {
    let fields = bindingFields(profile)
    let profileKeys = profile == .ordinary ? [] : ["profile"]
    guard Set(source.keys) == Set(fields + ["ok", "review"] + profileKeys),
          let ok = source["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
          profile == .ordinary || source["profile"] as? String == profile.wireName,
          source["review"] is [String: Any], source["handle"] as? String == handle else { return nil }
    return fromFields(source, handle: handle, profile: profile)
  }
  static func fromApproval(_ source: [String: Any], profile: IOSVaultReviewProfile) -> IOSVaultReviewBinding? {
    guard let handle = source["handle"] as? String else { return nil }
    return fromFields(source, handle: handle, profile: profile)
  }
  private static func fromFields(_ source: [String: Any], handle: String,
                                 profile: IOSVaultReviewProfile) -> IOSVaultReviewBinding? {
    let fields = bindingFields(profile)
    let values = fields.compactMap { source[$0] as? String }
    guard values.count == fields.count, values.allSatisfy(IOSQrFrameValidator.isValidHandle) else { return nil }
    func fill(_ bytes: UnsafeMutableRawBufferPointer) {
      for (field, value) in values.enumerated() {
        let hex = Array(value.utf8)
        func digit(_ value: UInt8) -> UInt8 { value <= 57 ? value - 48 : value - 87 }
        for index in 0..<32 { bytes[field * 32 + index] = digit(hex[index * 2]) * 16 + digit(hex[index * 2 + 1]) }
      }
    }
    if profile == .independentTransactionBatchV1 {
      var binding = HazeNativeBatchBinding()
      withUnsafeMutableBytes(of: &binding, fill)
      return IOSVaultReviewBinding(.independentBatch(binding), handle: handle, profile: profile)
    }
    if profile == .linkedTexV1 {
      var binding = HazeNativeLinkedTexBinding()
      withUnsafeMutableBytes(of: &binding, fill)
      return IOSVaultReviewBinding(.linkedTex(binding), handle: handle, profile: profile)
    }
    var binding = HazeNativeBinding()
    withUnsafeMutableBytes(of: &binding, fill)
    return IOSVaultReviewBinding(.ordinary(binding), handle: handle, profile: profile)
  }

  private static func bindingFields(_ profile: IOSVaultReviewProfile) -> [String] {
    switch profile {
    case .ordinary, .multipleRecipientV1, .mixedPoolV1:
      ["handle", "requestDigest", "reviewHash", "effectHash"]
    case .independentTransactionBatchV1:
      ["handle", "batchDigest", "reviewHash"]
    case .linkedTexV1:
      ["handle", "linkedDigest", "reviewHash"]
    }
  }
}

final class IOSVaultReviewApproval {
  let id: String
  let handle: String
  let binding: IOSVaultReviewBinding
  private init(id: String, handle: String, binding: IOSVaultReviewBinding) {
    self.id = id; self.handle = handle; self.binding = binding
  }
  func close() { binding.close() }
  deinit { close() }
  static func parse(_ arguments: Any?, profile: IOSVaultReviewProfile = .ordinary) -> IOSVaultReviewApproval? {
    let keys: Set<String> = switch profile {
    case .ordinary, .multipleRecipientV1:
      ["version", "id", "handle", "requestDigest", "reviewHash", "effectHash"]
    case .mixedPoolV1:
      ["version", "id", "handle", "profile", "requestDigest", "reviewHash", "effectHash"]
    case .independentTransactionBatchV1:
      ["version", "id", "handle", "profile", "batchDigest", "reviewHash"]
    case .linkedTexV1:
      ["version", "id", "handle", "profile", "linkedDigest", "reviewHash"]
    }
    guard let source = arguments as? [String: Any], Set(source.keys) == keys,
          (profile != .mixedPoolV1 && profile != .independentTransactionBatchV1 && profile != .linkedTexV1) ||
            source["profile"] as? String == profile.wireName,
          let version = source["version"], let candidateId = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidateId]),
          let binding = IOSVaultReviewBinding.fromApproval(source, profile: profile), let handle = source["handle"] as? String else { return nil }
    return IOSVaultReviewApproval(id: id, handle: handle, binding: binding)
  }
}

/// Holds the original request through camera completion and immutable review.
/// The channel id and viewing handle do not approve spending or authorize a read.
final class IOSVaultReviewScan {
  private enum Phase { case preparing, transferring, scanning, completing, reviewing, authorizing, rendering, responded, retiring }
  private final class Operation {
    let id: String
    let deadline: TimeInterval
    let profile: IOSVaultReviewProfile
    let storageOwner: IOSVaultStorageGate.Owner
    var phase = Phase.preparing
    var handle: HazeNativeToken?
    var hex: String?
    var binding: IOSVaultReviewBinding?
    var timer: DispatchWorkItem?
    var completion: ((Result<String, IOSVaultFailure>) -> Void)?
    var approvalCompletion: IOSVaultCoordinator.Completion?
    var cleanup: Result<Void, IOSVaultFailure>?
    var waiters: [(Result<Bool, IOSVaultFailure>) -> Void] = []
    init(id: String, deadline: TimeInterval, profile: IOSVaultReviewProfile,
         storageOwner: IOSVaultStorageGate.Owner,
         completion: @escaping (Result<String, IOSVaultFailure>) -> Void) {
      self.id = id; self.deadline = deadline; self.profile = profile
      self.storageOwner = storageOwner; self.completion = completion
    }
  }

  private let coordinator: IOSVaultCoordinator
  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let cameraOccupied: () -> Bool
  private let registerCamera: (String) -> Bool
  private let clearCamera: (String) -> Void
  private let cancelNative: (HazeNativeToken) -> UInt32
  private let revoke: (String) -> Void
  private var operation: Operation?
  private var cleanupFault = false

  init(coordinator: IOSVaultCoordinator, now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, cameraOccupied: @escaping () -> Bool,
       registerCamera: @escaping (String) -> Bool, clearCamera: @escaping (String) -> Void,
       cancelNative: @escaping (HazeNativeToken) -> UInt32, revoke: @escaping (String) -> Void) {
    self.coordinator = coordinator; self.now = now; self.foreground = foreground
    self.cameraOccupied = cameraOccupied; self.registerCamera = registerCamera
    self.clearCamera = clearCamera; self.cancelNative = cancelNative; self.revoke = revoke
  }

  var hasOwner: Bool { operation != nil }
  var hasCleanupFault: Bool { cleanupFault || coordinator.hasCleanupFault }
  var requiresPrivacyCover: Bool { operation?.phase == .retiring || hasCleanupFault }

  func start(
    id: String,
    profile: IOSVaultReviewProfile = .ordinary,
    completion: @escaping (Result<String, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    if hasCleanupFault { completion(.failure(.storage)); return }
    guard !hasOwner, !coordinator.isBusy, !cameraOccupied() else { completion(.failure(.busy)); return }
    guard foreground() else { completion(.failure(.inactive)); return }
    let root: IOSVaultStorageGate.Owner
    do { root = try coordinator.storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let current = Operation(
      id: id, deadline: now() + 120, profile: profile,
      storageOwner: root, completion: completion
    )
    operation = current
    let expiry = DispatchWorkItem { [weak self, weak current] in
      guard let self, let current, self.operation === current else { return }
      self.retire(current, reason: .expired)
    }
    current.timer = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: expiry)
    coordinator.withStorageOwner(root) {
      let begin: (TimeInterval, @escaping IOSVaultCoordinator.ScanCompletion) -> Void = switch profile {
      case .ordinary: coordinator.beginReviewScan
      case .multipleRecipientV1: coordinator.beginMultipleRecipientReviewScan
      case .mixedPoolV1: coordinator.beginMixedPoolReviewScan
      case .independentTransactionBatchV1: coordinator.beginIndependentBatchReviewScan
      case .linkedTexV1: coordinator.beginLinkedTexReviewScan
      }
      begin(current.deadline) { result in
      guard self.operation === current, current.phase == .preparing else { return }
      switch result {
      case .failure(let failure): self.retire(current, reason: failure)
      case .success(let owner):
        guard owner.deadline == current.deadline, let handle = owner.copyHandle() else {
          self.retire(current, reason: .native); return
        }
        // Retain the exact token and original deadline before custody releases it.
        current.handle = handle
        current.hex = withUnsafeBytes(of: handle.bytes) { $0.map { String(format: "%02x", $0) }.joined() }
        if let failure = self.activeFailure(current) { self.retire(current, reason: failure); return }
        guard self.registerCamera(current.hex!) else { self.retire(current, reason: .native); return }
        guard self.operation === current, current.phase == .preparing else { return }
        if let failure = self.activeFailure(current) { self.retire(current, reason: failure); return }
        current.phase = .transferring
        self.coordinator.transferReviewScan(handle: handle) { cleanup in
          guard self.operation === current, current.phase == .transferring else { return }
          if case .failure(let failure) = cleanup { self.retire(current, reason: failure); return }
          if let failure = self.activeFailure(current) { self.retire(current, reason: failure); return }
          current.phase = .scanning
          let callback = current.completion
          current.completion = nil
          callback?(.success(current.hex!))
        }
      }
      }
    }
  }

  func ownsHandle(_ handle: String) -> Bool { operation?.hex == handle }

  func profile(for handle: String) -> IOSVaultReviewProfile? {
    guard let current = operation, current.hex == handle else { return nil }
    return current.profile
  }

  func parseTransactionApproval(_ arguments: Any?) -> IOSVaultReviewApproval? {
    precondition(Thread.isMainThread)
    guard let source = arguments as? [String: Any], let handle = source["handle"] as? String,
          let profile = profile(for: handle) else { return nil }
    // The shared transaction route has no caller-selected profile. Bind it to
    // the exact native owner and keep every disjoint route explicit.
    switch profile {
    case .ordinary, .multipleRecipientV1:
      return IOSVaultReviewApproval.parse(arguments, profile: profile)
    case .mixedPoolV1, .independentTransactionBatchV1, .linkedTexV1:
      return nil
    }
  }

  func storageOwner(for handle: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.hex == handle, current.phase != .retiring,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }

  func allowsCamera(_ handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle, current.phase == .scanning else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    return true
  }

  func completeReview(_ handle: String, binding: IOSVaultReviewBinding, completeCamera: () -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle, current.phase == .scanning else { binding.close(); return false }
    guard binding.matchesHandle(handle) else { binding.close(); retire(current, reason: .native); return false }
    if let failure = activeFailure(current) { binding.close(); retire(current, reason: failure); return false }
    current.binding = binding
    current.phase = .completing
    guard completeCamera() else { retire(current, reason: .native); return false }
    guard operation === current, current.phase == .completing else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    current.phase = .reviewing
    return true
  }

  @discardableResult
  func cancel(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    retire(current, reason: .cancelled)
    return true
  }

  func approve(_ approval: IOSVaultReviewApproval, completion: @escaping IOSVaultCoordinator.Completion) {
    precondition(Thread.isMainThread)
    defer { approval.close() }
    guard let current = operation, current.id == approval.id, current.hex == approval.handle,
          current.profile == approval.binding.profile else {
      completion(.failure(.cancelled)); return
    }
    guard current.phase == .reviewing else { completion(.failure(.busy)); return }
    current.approvalCompletion = completion
    if let failure = activeFailure(current) { retire(current, reason: failure); return }
    guard let binding = current.binding, binding.matches(approval.binding) else { retire(current, reason: .native); return }
    current.phase = .authorizing
    func finish(_ body: (@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void) {
      coordinator.withStorageOwner(current.storageOwner) { body { signed in
        guard self.operation === current, current.phase == .authorizing else { return }
        if case .failure(let failure) = signed { self.retire(current, reason: failure); return }
        if let failure = self.activeFailure(current) { self.retire(current, reason: failure); return }
        current.phase = .rendering
        self.coordinator.renderSigningResponse { rendered in
          guard self.operation === current, current.phase == .rendering else { return }
          if let failure = self.activeFailure(current) { self.retire(current, reason: failure); return }
          switch rendered {
          case .failure(let failure): self.retire(current, reason: failure)
          case .success(let display):
            guard let display, display.withBytes({ $0.count <= 96 * 1024 }) == true else {
              self.retire(current, reason: .native); return
            }
            current.phase = .responded
            let callback = current.approvalCompletion
            current.approvalCompletion = nil
            callback?(.success(display))
          }
        }
      } }
    }
    let started: Void? = binding.withBinding(
      ordinary: { authoritative in
        finish { coordinator.finishSigning(binding: authoritative, deadline: current.deadline, completion: $0) }
      },
      independentBatch: { authoritative in
        finish { coordinator.finishIndependentBatch(binding: authoritative, deadline: current.deadline, completion: $0) }
      },
      linkedTex: { authoritative in
        finish { coordinator.finishLinkedTex(binding: authoritative, deadline: current.deadline, completion: $0) }
      }
    )
    if started == nil { retire(current, reason: .native) }
  }

  func acknowledgeHidden(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      // Stale acknowledgements never close a replacement or its privacy cover.
      completion(hasCleanupFault ? .failure(.storage) : .success(false)); return
    }
    // A pre-revocation call cannot stand in for a later rendered hidden frame.
    guard current.phase == .retiring else { completion(.failure(.busy)); return }
    current.waiters.append(completion)
    finishAcknowledged(current)
  }

  func interrupt(protectedReadHandoff: Bool = false) {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    if (current.phase == .preparing || current.phase == .authorizing), protectedReadHandoff, now() < current.deadline { return }
    retire(current, reason: now() >= current.deadline ? .expired : .cancelled)
  }

  func cancelHandle(_ handle: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle else { return }
    retire(current, reason: .cancelled)
  }

  private func activeFailure(_ current: Operation) -> IOSVaultFailure? {
    if hasCleanupFault { return .storage }
    if !current.storageOwner.isCurrent { return .cancelled }
    if now() >= current.deadline { return .expired }
    return foreground() ? nil : .cancelled
  }

  private func retire(_ current: Operation, reason: IOSVaultFailure) {
    guard operation === current, current.phase != .retiring else { return }
    current.phase = .retiring
    if reason == .storage { cleanupFault = true; current.storageOwner.block() }
    current.timer?.cancel()
    current.binding?.close()
    current.binding = nil
    // The synchronous shield notification precedes camera shutdown and Flutter.
    revoke(current.id)
    if let hex = current.hex { clearCamera(hex) }
    if let handle = current.handle, ![0, 2, 5].contains(cancelNative(handle)) {
      cleanupFault = true; current.storageOwner.block()
    }
    // A protected read or transfer may still be draining on its serial worker.
    coordinator.cancel { cleanup in
      if case .failure = cleanup { self.cleanupFault = true; current.storageOwner.block() }
      current.handle = nil
      current.hex = nil
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
      let callback = current.completion
      current.completion = nil
      callback?(.failure(self.hasCleanupFault ? .storage : reason))
      let approved = current.approvalCompletion
      current.approvalCompletion = nil
      approved?(.failure(self.hasCleanupFault ? .storage : reason))
      self.finishAcknowledged(current)
    }
  }

  private func finishAcknowledged(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup, !current.waiters.isEmpty else { return }
    operation = nil
    if case .failure = cleanup { current.storageOwner.block() }
    let waiters = current.waiters
    current.waiters.removeAll()
    let result: Result<Bool, IOSVaultFailure>
    switch cleanup { case .success: result = .success(true); case .failure(let failure): result = .failure(failure) }
    waiters.forEach { $0(result) }
    current.storageOwner.close()
  }
}
