import Foundation

extension IOSVaultReviewProfile {
  var wireName: String {
    switch self {
    case .ordinary: "ordinary_v1"
    case .multipleRecipientV1: "multiple_recipient_v1"
    case .independentTransactionBatchV1: "independent_transaction_batch_v1"
    }
  }
}

final class IOSVaultReviewBinding {
  private enum Value {
    case ordinary(VaultNativeBinding)
    case independentBatch(VaultNativeBatchBinding)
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
    default: return false
    }
  }
  func withBinding<T>(ordinary: (VaultNativeBinding) -> T,
                      independentBatch: (VaultNativeBatchBinding) -> T) -> T? {
    guard !closed else { return nil }
    switch value {
    case .ordinary(let binding): return ordinary(binding)
    case .independentBatch(let binding): return independentBatch(binding)
    }
  }
  // Keeps the released ordinary binding accessor source-compatible while the
  // disjoint batch profile requires callers to name both variants explicitly.
  func withBinding<T>(_ ordinary: (VaultNativeBinding) -> T) -> T? {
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
    }
  }
  deinit { close() }

  static func fromCompleted(
    _ source: [String: Any],
    handle: String,
    profile: IOSVaultReviewProfile = .ordinary
  ) -> IOSVaultReviewBinding? {
    let fields = profile == .independentTransactionBatchV1
      ? ["handle", "batchDigest", "reviewHash"]
      : ["handle", "requestDigest", "reviewHash", "effectHash"]
    let profileKeys = profile == .ordinary ? [] : ["profile"]
    guard Set(source.keys) == Set(fields + ["ok", "review", "lifetime"] + profileKeys),
          let ok = source["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
          profile == .ordinary || source["profile"] as? String == profile.wireName,
          source["review"] is [String: Any], IOSQrLifetime.validatesChannelValue(source["lifetime"]),
          source["handle"] as? String == handle else { return nil }
    return fromFields(source, handle: handle, profile: profile)
  }
  static func fromApproval(_ source: [String: Any], profile: IOSVaultReviewProfile) -> IOSVaultReviewBinding? {
    guard let handle = source["handle"] as? String else { return nil }
    return fromFields(source, handle: handle, profile: profile)
  }
  private static func fromFields(_ source: [String: Any], handle: String,
                                 profile: IOSVaultReviewProfile) -> IOSVaultReviewBinding? {
    let fields = profile == .independentTransactionBatchV1
      ? ["handle", "batchDigest", "reviewHash"]
      : ["handle", "requestDigest", "reviewHash", "effectHash"]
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
      var binding = VaultNativeBatchBinding()
      withUnsafeMutableBytes(of: &binding, fill)
      return IOSVaultReviewBinding(.independentBatch(binding), handle: handle, profile: profile)
    }
    var binding = VaultNativeBinding()
    withUnsafeMutableBytes(of: &binding, fill)
    return IOSVaultReviewBinding(.ordinary(binding), handle: handle, profile: profile)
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
    guard let source = arguments as? [String: Any],
          Set(source.keys) == (profile == .independentTransactionBatchV1
            ? ["version", "id", "handle", "profile", "batchDigest", "reviewHash"]
            : ["version", "id", "handle", "requestDigest", "reviewHash", "effectHash"]),
          profile != .independentTransactionBatchV1 || source["profile"] as? String == profile.wireName,
          let version = source["version"], let candidateId = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidateId]),
          let binding = IOSVaultReviewBinding.fromApproval(source, profile: profile), let handle = source["handle"] as? String else { return nil }
    return IOSVaultReviewApproval(id: id, handle: handle, binding: binding)
  }
}

/// Holds the original request through camera completion and immutable review.
/// The channel id and viewing handle do not approve spending or authorize a read.
final class IOSVaultReviewScan {
  struct Adoption { let handle: String; let lifetime: IOSQrLifetime }
  private enum Phase { case preparing, transferring, scanning, completing, reviewing, authorizing, rendering, responded, retiring }
  private final class Operation {
    let id: String
    let lifetime: IOSQrLifetime
    let profile: IOSVaultReviewProfile
    let storageOwner: IOSVaultStorageGate.Owner
    var phase = Phase.preparing
    var handle: VaultNativeToken?
    var hex: String?
    var binding: IOSVaultReviewBinding?
    var timer: DispatchWorkItem?
    var completion: ((Result<Adoption, IOSVaultFailure>) -> Void)?
    var approvalCompletion: IOSVaultCoordinator.Completion?
    var cleanup: Result<Void, IOSVaultFailure>?
    var waiters: [(Result<Bool, IOSVaultFailure>) -> Void] = []
    init(id: String, lifetime: IOSQrLifetime, profile: IOSVaultReviewProfile,
         storageOwner: IOSVaultStorageGate.Owner,
         completion: @escaping (Result<Adoption, IOSVaultFailure>) -> Void) {
      self.id = id; self.lifetime = lifetime; self.profile = profile
      self.storageOwner = storageOwner; self.completion = completion
    }
  }

  private let coordinator: IOSVaultCoordinator
  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let cameraOccupied: () -> Bool
  private let registerCamera: (String) -> Bool
  private let clearCamera: (String) -> Void
  private let cancelNative: (VaultNativeToken) -> UInt32
  private let revoke: (String) -> Void
  private var operation: Operation?
  private var cleanupFault = false

  init(coordinator: IOSVaultCoordinator, now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, cameraOccupied: @escaping () -> Bool,
       registerCamera: @escaping (String) -> Bool, clearCamera: @escaping (String) -> Void,
       cancelNative: @escaping (VaultNativeToken) -> UInt32, revoke: @escaping (String) -> Void) {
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
    completion: @escaping (Result<Adoption, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    if hasCleanupFault { completion(.failure(.storage)); return }
    guard !hasOwner, !coordinator.isBusy, !cameraOccupied() else { completion(.failure(.busy)); return }
    guard foreground() else { completion(.failure(.inactive)); return }
    let root: IOSVaultStorageGate.Owner
    do { root = try coordinator.storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    coordinator.withStorageOwner(root) {
      let begin: (@escaping IOSVaultCoordinator.ScanCompletion) -> Void = switch profile {
      case .ordinary: coordinator.beginReviewScan
      case .multipleRecipientV1: coordinator.beginMultipleRecipientReviewScan
      case .independentTransactionBatchV1: coordinator.beginIndependentBatchReviewScan
      }
      begin { result in
        switch result {
        case .failure(let failure): root.close(); completion(.failure(failure))
        case .success(let (owner, qrLifetime)):
          let current = Operation(id: id, lifetime: qrLifetime, profile: profile,
                                  storageOwner: root, completion: completion)
          self.operation = current
          self.scheduleExpiry(current)
          guard let handle = owner.copyHandle() else {
            self.retire(current, reason: .native); return
          }
          current.handle = handle
          current.hex = withUnsafeBytes(of: handle.bytes) {
            $0.map { String(format: "%02x", $0) }.joined()
          }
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
            callback?(.success(Adoption(handle: current.hex!, lifetime: qrLifetime)))
          }
        }
      }
    }
  }

  func ownsHandle(_ handle: String) -> Bool { operation?.hex == handle }

  func responseLifetime(id: String) -> IOSQrLifetime? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, current.phase == .responded else { return nil }
    return current.lifetime
  }

  func profile(for handle: String) -> IOSVaultReviewProfile? {
    guard let current = operation, current.hex == handle else { return nil }
    return current.profile
  }

  func parseTransactionApproval(_ arguments: Any?) -> IOSVaultReviewApproval? {
    precondition(Thread.isMainThread)
    guard let source = arguments as? [String: Any], let handle = source["handle"] as? String,
          let profile = profile(for: handle) else { return nil }
    // The shared transaction route has no caller-selected profile. Bind it to
    // the exact native owner and keep the disjoint batch route explicit.
    switch profile {
    case .ordinary, .multipleRecipientV1:
      return IOSVaultReviewApproval.parse(arguments, profile: profile)
    case .independentTransactionBatchV1:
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
    guard let actionDeadline = current.lifetime.protectedActionDeadline(now: now()) else {
      retire(current, reason: .expired); return
    }
    func finish(_ body: (@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void) {
      coordinator.withStorageOwner(current.storageOwner) { body { signed in
        guard self.operation === current, current.phase == .authorizing else { return }
        if case .failure(let failure) = signed {
          if failure == .cancelled, self.activeFailure(current) == nil {
            current.phase = .reviewing
            let callback = current.approvalCompletion
            current.approvalCompletion = nil
            callback?(.failure(.cancelled))
          } else {
            self.retire(current, reason: self.activeFailure(current) ?? failure)
          }
          return
        }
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
        finish { coordinator.finishSigning(binding: authoritative, deadline: actionDeadline, completion: $0) }
      },
      independentBatch: { authoritative in
        finish { coordinator.finishIndependentBatch(binding: authoritative, deadline: actionDeadline, completion: $0) }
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

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    retire(current, reason: current.lifetime.failure(now: now()) ?? .cancelled)
  }

  /// Transient scene inactivity blocks new work at NativeBridge's lifecycle
  /// gate. Preserve only the exact immutable review whose selected-wallet PIN
  /// authorization is already in flight; every other phase keeps the strict
  /// interruption behavior. Actual background still calls `interrupt()`.
  func interruptForTransientInactive() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    guard current.phase == .authorizing else {
      interrupt()
      return
    }
  }

  func cancelHandle(_ handle: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle else { return }
    retire(current, reason: .cancelled)
  }

  private func activeFailure(_ current: Operation) -> IOSVaultFailure? {
    if hasCleanupFault { return .storage }
    if !current.storageOwner.isCurrent { return .cancelled }
    if let failure = current.lifetime.failure(now: now()) { return failure }
    return foreground() ? nil : .cancelled
  }

  private func scheduleExpiry(_ current: Operation) {
    guard case .timed(let deadline) = current.lifetime else { return }
    let expiry = DispatchWorkItem { [weak self, weak current] in
      guard let self, let current, self.operation === current else { return }
      self.retire(current, reason: .expired)
    }
    current.timer = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now()), execute: expiry)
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
