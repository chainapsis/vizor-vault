import Foundation

enum IOSCameraPurpose {
  case requestReview, receiveAddress, unified

  /// Transient inactivity pauses unified and multi-frame signing capture and
  /// resumes it on return; a standalone address scan is discarded instead.
  /// See docs/SECURITY.md#transient-inactivity.
  var pausesOnTransientInactivity: Bool { self != .receiveAddress }
}

struct IOSCameraAdmission: Equatable {
  let token: UInt64
  let viewId: Int64
  let handle: String
  let generation: UInt64
  let purpose: IOSCameraPurpose
}

/// Proof that one exact neutral capture reached the physical CLOSED state.
/// It is consumed once and only by a fresh selected owner.
final class IOSUnifiedCaptureStop {
  let handle: String
  private let admission: IOSCameraAdmission
  private let lock = NSLock()
  private var consumed = false

  init(handle: String, admission: IOSCameraAdmission) {
    self.handle = handle
    self.admission = admission
  }

  func claim(selectedHandle: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !consumed, handle == admission.handle,
          selectedHandle != handle, IOSQrFrameValidator.isValidHandle(selectedHandle)
    else { return false }
    consumed = true
    return true
  }
}

private final class IOSCameraTerminalClose {
  private let lock = NSLock()
  private let start: (@escaping (Bool) -> Void) -> Void
  private var started = false
  private var result: Bool?
  private var waiters: [(Bool) -> Void] = []

  init(_ start: @escaping (@escaping (Bool) -> Void) -> Void) {
    self.start = start
  }

  var hasStarted: Bool {
    lock.lock(); defer { lock.unlock() }
    return started
  }

  func join(_ completion: @escaping (Bool) -> Void) {
    lock.lock()
    if let result {
      lock.unlock()
      completion(result)
      return
    }
    waiters.append(completion)
    let begin = !started
    started = true
    lock.unlock()
    if begin { start { [self] in finish($0) } }
  }

  private func finish(_ value: Bool) {
    lock.lock()
    guard result == nil else { lock.unlock(); return }
    result = value
    let callbacks = waiters
    waiters.removeAll()
    lock.unlock()
    callbacks.forEach { $0(value) }
  }
}

/// Process-wide camera ownership. Worker queues use this lock-owned identity,
/// never UIKit state or a main-thread custody predicate.
final class IOSCameraAdmissionRegistry {
  private struct Entry {
    let admission: IOSCameraAdmission
    let close: (() -> Void)?
    let prepareTransfer: ((IOSCameraAdmission) -> (() -> Bool)?)?
    let terminalClose: IOSCameraTerminalClose?
    let releaseCaptureRoot: ((IOSStableCaptureIdentity) -> Bool)?
    let transferFaulted: Bool
  }
  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var nextToken: UInt64 = 1
  private var scanHandle: String?
  private var purpose = IOSCameraPurpose.requestReview
  private var entry: Entry?

  var hasOwner: Bool {
    lock.lock(); defer { lock.unlock() }
    return scanHandle != nil || entry != nil
  }

  var ownedHandle: String? {
    lock.lock(); defer { lock.unlock() }
    return scanHandle
  }

  func beginScan(_ handle: String, purpose: IOSCameraPurpose) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard IOSQrFrameValidator.isValidHandle(handle), scanHandle == nil, entry == nil else { return false }
    scanHandle = handle
    self.purpose = purpose
    return true
  }

  func reserve(viewId: Int64, handle: String) -> IOSCameraAdmission? {
    lock.lock(); defer { lock.unlock() }
    guard scanHandle == handle, entry == nil else { return nil }
    let admission = IOSCameraAdmission(token: nextToken, viewId: viewId, handle: handle, generation: generation, purpose: purpose)
    nextToken &+= 1
    entry = Entry(
      admission: admission, close: nil, prepareTransfer: nil,
      terminalClose: nil, releaseCaptureRoot: nil, transferFaulted: false)
    return admission
  }

  func attach(
    _ admission: IOSCameraAdmission,
    close: @escaping () -> Void,
    prepareTransfer: ((IOSCameraAdmission) -> (() -> Bool)?)? = nil,
    transferPreflight: ((IOSCameraAdmission) -> Bool)? = nil,
    transferred: ((IOSCameraAdmission) -> Void)? = nil,
    terminalClose: ((@escaping (Bool) -> Void) -> Void)? = nil,
    releaseCaptureRoot: ((IOSStableCaptureIdentity) -> Bool)? = nil
  ) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard entry?.admission == admission, admission.generation == generation, entry?.close == nil else { return false }
    let prepare = prepareTransfer ?? { candidate in
      guard transferPreflight?(candidate) != false else { return nil }
      return { transferred?(candidate); return true }
    }
    entry = Entry(
      admission: admission, close: close, prepareTransfer: prepare,
      terminalClose: terminalClose.map(IOSCameraTerminalClose.init),
      releaseCaptureRoot: releaseCaptureRoot,
      transferFaulted: false)
    return true
  }

  func isActive(_ admission: IOSCameraAdmission) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return admission.generation == generation && entry?.admission == admission
  }

  /// Rebinds one physical camera view to the selected scan consumer without
  /// releasing its process-wide ownership or close callback.
  func transfer(
    _ admission: IOSCameraAdmission,
    to handle: String,
    purpose: IOSCameraPurpose
  ) -> IOSCameraAdmission? {
    lock.lock()
    guard admission.purpose == .unified, purpose == .requestReview,
          IOSQrFrameValidator.isValidHandle(handle), handle != admission.handle,
          admission.generation == generation, scanHandle == admission.handle,
          let current = entry, current.admission == admission,
          !current.transferFaulted
    else { lock.unlock(); return nil }
    let transferred = IOSCameraAdmission(
      token: admission.token,
      viewId: admission.viewId,
      handle: handle,
      generation: admission.generation,
      purpose: purpose
    )
    let prepare = current.prepareTransfer
    lock.unlock()
    guard let commit = prepare?(transferred) else { return nil }

    lock.lock()
    guard admission.generation == generation,
          scanHandle == admission.handle,
          let latest = entry,
          latest.admission == admission else {
      lock.unlock()
      return nil
    }
    scanHandle = handle
    self.purpose = purpose
    entry = Entry(
      admission: transferred,
      close: latest.close,
      prepareTransfer: latest.prepareTransfer,
      terminalClose: latest.terminalClose,
      releaseCaptureRoot: latest.releaseCaptureRoot,
      transferFaulted: false
    )
    lock.unlock()
    guard commit() else {
      lock.lock()
      if let current = entry, current.admission == transferred {
        entry = Entry(
          admission: current.admission,
          close: current.close,
          prepareTransfer: current.prepareTransfer,
          terminalClose: current.terminalClose,
          releaseCaptureRoot: current.releaseCaptureRoot,
          transferFaulted: true)
      }
      lock.unlock()
      return nil
    }
    return transferred
  }

  /// Starts the exact unified endpoint's physical close outside the registry
  /// lock. Completion does not itself release the registry slot.
  func closeUnified(
    _ admission: IOSCameraAdmission,
    completion: @escaping (Bool) -> Void
  ) -> Bool {
    lock.lock()
    guard admission.purpose == .unified,
          admission.generation == generation,
          scanHandle == admission.handle,
          let current = entry,
          current.admission == admission,
          !current.transferFaulted,
          let close = current.terminalClose else {
      lock.unlock()
      return false
    }
    lock.unlock()
    close.join(completion)
    return true
  }

  func complete(_ admission: IOSCameraAdmission) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard admission.generation == generation, entry?.admission == admission,
          entry?.transferFaulted == false else { return false }
    entry = nil
    scanHandle = nil
    return true
  }

  /// Returns the close callback for invocation outside the registry lock.
  func clearHandle(_ handle: String) -> (() -> Void)? {
    lock.lock(); defer { lock.unlock() }
    guard scanHandle == handle, entry?.transferFaulted != true else { return nil }
    scanHandle = nil
    let close: (() -> Void)?
    if let terminal = entry?.terminalClose, terminal.hasStarted {
      close = { terminal.join { _ in } }
    } else {
      close = entry?.close
    }
    entry = nil
    return close
  }

  func release(_ admission: IOSCameraAdmission) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard admission.generation == generation, entry?.admission == admission,
          entry?.transferFaulted == false else { return false }
    entry = nil
    scanHandle = nil
    return true
  }

  func quarantine(_ admission: IOSCameraAdmission) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard admission.generation == generation,
          let current = entry, current.admission == admission else { return false }
    entry = Entry(
      admission: current.admission,
      close: current.close,
      prepareTransfer: current.prepareTransfer,
      terminalClose: current.terminalClose,
      releaseCaptureRoot: current.releaseCaptureRoot,
      transferFaulted: true)
    return true
  }

  /// Final release for an exact capture root after its rendered-hidden receipt.
  /// This is the only path allowed to retire a transfer-faulted admission.
  func releaseCapture(_ capture: IOSStableCaptureIdentity) -> Bool {
    lock.lock()
    guard capture.generation == generation, let current = entry,
          current.admission.token == capture.token,
          current.admission.viewId == capture.viewId,
          current.admission.generation == capture.generation else {
      lock.unlock(); return false
    }
    guard let releaseRoot = current.releaseCaptureRoot else {
      lock.unlock(); return false
    }
    lock.unlock()
    guard releaseRoot(capture) else { return false }
    lock.lock(); defer { lock.unlock() }
    guard capture.generation == generation, let latest = entry,
          latest.admission.token == capture.token,
          latest.admission.viewId == capture.viewId,
          latest.admission.generation == capture.generation else { return false }
    entry = nil
    scanHandle = nil
    return true
  }

  func invalidate() -> (() -> Void)? {
    lock.lock(); defer { lock.unlock() }
    // A failed transfer is owned by the exact capture-cleanup record. Generic
    // lifecycle reset cannot manufacture its hidden/root-release proof.
    guard entry?.transferFaulted != true else { return nil }
    generation &+= 1
    scanHandle = nil
    let close: (() -> Void)?
    if let terminal = entry?.terminalClose, terminal.hasStarted {
      close = { terminal.join { _ in } }
    } else {
      close = entry?.close
    }
    entry = nil
    return close
  }
}

/// Unified-selected capture debt outlives the selected controller's logical
/// stage. Generic stage cleanup cannot retire its physical-camera authority;
/// only the capture record's exact hidden/root-release path may do that.
enum IOSUnifiedSelectedCameraAdmission {
  static func clear(
    _ handle: String,
    ownsSelectedCapture: Bool,
    registry: IOSCameraAdmissionRegistry
  ) -> (() -> Void)? {
    guard !ownsSelectedCapture else { return nil }
    return registry.clearHandle(handle)
  }

  static func release(
    _ admission: IOSCameraAdmission,
    ownsSelectedCapture: Bool,
    registry: IOSCameraAdmissionRegistry
  ) -> Bool {
    guard !ownsSelectedCapture else { return false }
    return registry.release(admission)
  }
}
