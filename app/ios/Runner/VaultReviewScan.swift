import Foundation

/// Holds the original request through camera completion and immutable review.
/// The channel id and viewing handle do not approve spending or authorize a read.
final class IOSVaultReviewScan {
  private enum Phase { case preparing, transferring, scanning, reviewing, retiring }
  private final class Operation {
    let id: String
    let deadline: TimeInterval
    var phase = Phase.preparing
    var handle: SealNativeToken?
    var hex: String?
    var timer: DispatchWorkItem?
    var completion: ((Result<String, IOSVaultFailure>) -> Void)?
    var cleanup: Result<Void, IOSVaultFailure>?
    var waiters: [(Result<Bool, IOSVaultFailure>) -> Void] = []
    init(id: String, deadline: TimeInterval, completion: @escaping (Result<String, IOSVaultFailure>) -> Void) {
      self.id = id; self.deadline = deadline; self.completion = completion
    }
  }

  private let coordinator: IOSVaultCoordinator
  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let cameraOccupied: () -> Bool
  private let registerCamera: (String) -> Bool
  private let clearCamera: (String) -> Void
  private let cancelNative: (SealNativeToken) -> UInt32
  private let revoke: (String) -> Void
  private var operation: Operation?
  private var cleanupFault = false

  init(coordinator: IOSVaultCoordinator, now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, cameraOccupied: @escaping () -> Bool,
       registerCamera: @escaping (String) -> Bool, clearCamera: @escaping (String) -> Void,
       cancelNative: @escaping (SealNativeToken) -> UInt32, revoke: @escaping (String) -> Void) {
    self.coordinator = coordinator; self.now = now; self.foreground = foreground
    self.cameraOccupied = cameraOccupied; self.registerCamera = registerCamera
    self.clearCamera = clearCamera; self.cancelNative = cancelNative; self.revoke = revoke
  }

  var hasOwner: Bool { operation != nil }
  var hasCleanupFault: Bool { cleanupFault || coordinator.hasCleanupFault }
  var requiresPrivacyCover: Bool { operation?.phase == .retiring || hasCleanupFault }

  func start(id: String, completion: @escaping (Result<String, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if hasCleanupFault { completion(.failure(.storage)); return }
    guard !hasOwner, !coordinator.isBusy, !cameraOccupied() else { completion(.failure(.busy)); return }
    guard foreground() else { completion(.failure(.inactive)); return }
    let current = Operation(id: id, deadline: now() + 120, completion: completion)
    operation = current
    let expiry = DispatchWorkItem { [weak self, weak current] in
      guard let self, let current, self.operation === current else { return }
      self.retire(current, reason: .expired)
    }
    current.timer = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: expiry)
    coordinator.beginReviewScan(deadline: current.deadline) { result in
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

  func ownsHandle(_ handle: String) -> Bool { operation?.hex == handle }

  func allowsCamera(_ handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle, current.phase == .scanning else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    return true
  }

  func completeReview(_ handle: String, completeCamera: () -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle, current.phase == .scanning else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    guard completeCamera() else { retire(current, reason: .native); return false }
    guard operation === current, current.phase == .scanning else { return false }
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
    if current.phase == .preparing, protectedReadHandoff, now() < current.deadline { return }
    retire(current, reason: now() >= current.deadline ? .expired : .cancelled)
  }

  func cancelHandle(_ handle: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle else { return }
    retire(current, reason: .cancelled)
  }

  private func activeFailure(_ current: Operation) -> IOSVaultFailure? {
    if hasCleanupFault { return .storage }
    if now() >= current.deadline { return .expired }
    return foreground() ? nil : .cancelled
  }

  private func retire(_ current: Operation, reason: IOSVaultFailure) {
    guard operation === current, current.phase != .retiring else { return }
    current.phase = .retiring
    current.timer?.cancel()
    // The synchronous shield notification precedes camera shutdown and Flutter.
    revoke(current.id)
    if let hex = current.hex { clearCamera(hex) }
    if let handle = current.handle, ![0, 2, 5].contains(cancelNative(handle)) { cleanupFault = true }
    // A protected read or transfer may still be draining on its serial worker.
    coordinator.cancel { cleanup in
      if case .failure = cleanup { self.cleanupFault = true }
      current.handle = nil
      current.hex = nil
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
      let callback = current.completion
      current.completion = nil
      callback?(.failure(self.hasCleanupFault ? .storage : reason))
      self.finishAcknowledged(current)
    }
  }

  private func finishAcknowledged(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup, !current.waiters.isEmpty else { return }
    operation = nil
    let waiters = current.waiters
    current.waiters.removeAll()
    let result: Result<Bool, IOSVaultFailure>
    switch cleanup { case .success: result = .success(true); case .failure(let failure): result = .failure(failure) }
    waiters.forEach { $0(result) }
  }
}
