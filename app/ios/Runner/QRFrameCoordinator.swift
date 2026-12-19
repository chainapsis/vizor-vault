import Foundation

enum IOSQrFrameValidator {
  static let maximumFragmentBytes = Int(VAULT_LIMIT_UR_FRAGMENT_BYTES)

  static func isValidHandle(_ handle: String) -> Bool {
    handle.utf8.count == 64 && handle.utf8.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
    }
  }

  /// A UR may be drawn in uppercase, for a smaller code. It is read in lowercase.
  static func lowercaseUr(_ text: String) -> String {
    text.hasPrefix("UR:") ? text.lowercased() : text
  }

  static func isValidFragment(_ fragment: String) -> Bool {
    let bytes = fragment.utf8
    return !bytes.isEmpty
      && bytes.count <= maximumFragmentBytes
      && bytes.allSatisfy { $0 < 128 }
  }
}

enum IOSQrCameraResponse {
  enum Classification: Equatable {
    case progress
    case terminal
    case invalid
  }

  enum PlatformPublication: Equatable {
    case publish
    case suppress
  }

  static let maximumBytes = 128 * 1024

  static func isAddressAccepted(_ data: Data) -> Bool {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          Set(value.keys) == ["ok", "handle", "status"], let ok = value["ok"] as? NSNumber,
          CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
          value["status"] as? String == "addressAccepted", let handle = value["handle"] as? String else { return false }
    return IOSQrFrameValidator.isValidHandle(handle)
  }

  static func isSharedSpendAccepted(_ data: Data) -> Bool {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          Set(value.keys) == ["ok", "handle", "status"],
          let ok = value["ok"] as? NSNumber,
          CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
          value["status"] as? String == "sharedSpendAccepted",
          let handle = value["handle"] as? String else { return false }
    return IOSQrFrameValidator.isValidHandle(handle)
  }

  static func isUnifiedUnsupported(_ data: Data) -> Bool {
    exactStatus(data, status: "unifiedUnsupported")
  }

  static func isUnifiedCandidate(_ data: Data) -> Bool {
    exactStatus(data, status: "unifiedCandidate")
  }

  static func isUnifiedPaused(_ data: Data) -> Bool {
    exactStatus(data, status: "unifiedPaused")
  }

  static func unifiedPaused(handle: String) -> Data {
    (try? JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": handle, "status": "unifiedPaused",
    ])) ?? Data()
  }

  static func isError(_ data: Data, code: String) -> Bool {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          Set(value.keys) == ["ok", "error"],
          let ok = value["ok"] as? NSNumber,
          CFGetTypeID(ok) == CFBooleanGetTypeID(), !ok.boolValue else { return false }
    return value["error"] as? String == code
  }

  static func platformPublication(
    _ data: Data,
    unifiedCaptureOrigin: Bool
  ) -> PlatformPublication {
    if isUnifiedCandidate(data) || isUnifiedUnsupported(data) || isUnifiedPaused(data) {
      return .suppress
    }
    guard unifiedCaptureOrigin, classify(data) != .invalid,
          let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let ok = value["ok"] as? NSNumber,
          CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue else {
      return .publish
    }
    return .suppress
  }

  static func routePlatformPublication(
    _ data: Data,
    unifiedCaptureOrigin: Bool,
    delivered: @escaping () -> Void,
    publish: (_ delivered: @escaping () -> Void) -> Void
  ) {
    guard platformPublication(data, unifiedCaptureOrigin: unifiedCaptureOrigin) == .publish else {
      delivered()
      return
    }
    publish(delivered)
  }

  private static func exactStatus(_ data: Data, status: String) -> Bool {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          Set(value.keys) == ["ok", "handle", "status"],
          let ok = value["ok"] as? NSNumber,
          CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
          value["status"] as? String == status,
          let handle = value["handle"] as? String else { return false }
    return IOSQrFrameValidator.isValidHandle(handle)
  }

  static func classify(_ data: Data) -> Classification {
    guard !data.isEmpty,
          data.count <= maximumBytes,
          String(data: data, encoding: .utf8) != nil,
          let object = try? JSONSerialization.jsonObject(with: data),
          let dictionary = object as? [String: Any],
          let ok = dictionary["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID()
    else { return .invalid }
    if !ok.boolValue {
      return .terminal
    }
    if isAddressAccepted(data) || isSharedSpendAccepted(data) || isUnifiedCandidate(data) {
      return .terminal
    }
    if isUnifiedUnsupported(data) || isUnifiedPaused(data) { return .progress }
    if Set(dictionary.keys) == ["ok", "handle", "status"],
       dictionary["status"] as? String == "addressInvalid",
       IOSQrFrameValidator.isValidHandle(dictionary["handle"] as? String ?? "") { return .progress }
    if dictionary["review"] is [String: Any],
       IOSQrFrameValidator.isValidHandle(dictionary["handle"] as? String ?? "") {
      return .terminal
    }
    guard let status = dictionary["status"] as? String,
          status == "incomplete" || status == "duplicate",
          IOSQrFrameValidator.isValidHandle(dictionary["handle"] as? String ?? ""),
          dictionary["uniqueFragments"] is NSNumber,
          dictionary["expectedFragments"] is NSNumber
    else { return .invalid }
    return .progress
  }

  static func error(_ code: String) -> Data {
    let allowed = [
      "camera_inactive",
      "camera_invalid_frame",
      "camera_invalid_handle",
      "camera_native",
      "camera_permission",
      "camera_resource_limit",
      "camera_timeout",
      "camera_unavailable",
    ]
    let error = allowed.contains(code) ? code : "camera_native"
    return (try? JSONSerialization.data(withJSONObject: [
      "ok": false,
      "error": error,
    ])) ?? Data(#"{"ok":false,"error":"camera_native"}"#.utf8)
  }
}

final class IOSQrFrameAdmission {
  private let lock = NSLock()
  private var closed = false
  private var occupied = false

  func acquire() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !closed, !occupied else { return false }
    occupied = true
    return true
  }

  func release() {
    lock.lock()
    occupied = false
    lock.unlock()
  }

  func close() {
    lock.lock()
    closed = true
    occupied = false
    lock.unlock()
  }
}

final class IOSQrCaptureLifecycle {
  private let lock = NSLock()
  private var closed = false
  private var paused = false

  @discardableResult
  func close() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !closed else { return false }
    closed = true
    paused = false
    return true
  }

  func isClosed() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return closed
  }

  func canTransfer(sessionRunning: Bool) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return !closed && (paused || sessionRunning)
  }

  func canReceive() -> Bool {
    lock.lock(); defer { lock.unlock() }
    return !closed && !paused
  }

  @discardableResult
  func pause() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !closed, !paused else { return false }
    paused = true
    return true
  }

  @discardableResult
  func resume() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !closed, paused else { return false }
    paused = false
    return true
  }

  func start(
    startRunning: () -> Void,
    isRunning: () -> Bool,
    stopRunning: () -> Void
  ) {
    guard !isClosed() else { return }
    startRunning()
    // startRunning blocks inside AVFoundation. A close that arrives while it is
    // in flight takes effect here, on the session queue, before this work item
    // returns. Physical camera shutdown is asynchronous until that call returns.
    if isClosed(), isRunning() {
      stopRunning()
    }
  }
}

enum IOSQrTerminalCameraStop {
  static func sharedSpend(
    stopPhysical: (@escaping () -> Void) -> Void,
    confirmStopped: @escaping () -> Bool,
    releaseOnFailure: @escaping () -> Void,
    completion: @escaping (Bool) -> Void
  ) {
    stopPhysical {
      let confirmed = confirmStopped()
      if !confirmed { releaseOnFailure() }
      completion(confirmed)
    }
  }
}

private final class IOSQrFrameRelease {
  private let lock = NSLock()
  private var callback: (() -> Void)?

  init(_ callback: @escaping () -> Void) {
    self.callback = callback
  }

  func run() {
    lock.lock()
    let callback = callback
    self.callback = nil
    lock.unlock()
    callback?()
  }

  deinit {
    run()
  }
}

final class IOSQrFrameCoordinator {
  /// What a bounded non-ASCII frame does for the current camera purpose.
  enum NonASCIIFrame { case fail, submit, ignore }
  typealias Submit = (String, @escaping (Data) -> Void) -> Void
  typealias Emit = (Data, @escaping () -> Void) -> Void
  typealias Stop = () -> Void
  typealias StopAddress = (@escaping () -> Void) -> Void
  typealias StopSharedSpend = (@escaping () -> Void) -> Void
  typealias StopUnified = (@escaping () -> Void) -> Void
  typealias ResourceLimit = () -> Void

  private let submit: Submit
  private let emit: Emit
  private let stop: Stop
  private let stopAddress: StopAddress
  private let stopSharedSpend: StopSharedSpend
  private let stopUnified: StopUnified
  private let onResourceLimit: ResourceLimit
  private let nonASCIIFrame: () -> NonASCIIFrame
  private var active = true
  private var inFlight = false
  private var generation: UInt64 = 0
  private var currentRelease: IOSQrFrameRelease?
  private var addressStopPending = false
  private var lastSubmittedFragment: String?

  init(
    submit: @escaping Submit,
    emit: @escaping Emit,
    onResourceLimit: @escaping ResourceLimit = {},
    stop: @escaping Stop,
    stopAddress: @escaping StopAddress,
    stopSharedSpend: @escaping StopSharedSpend = { _ in },
    stopUnified: @escaping StopUnified = { _ in },
    nonASCIIFrame: @escaping () -> NonASCIIFrame = { .fail }
  ) {
    self.nonASCIIFrame = nonASCIIFrame
    self.submit = submit
    self.emit = emit
    self.onResourceLimit = onResourceLimit
    self.stop = stop
    self.stopAddress = stopAddress
    self.stopSharedSpend = stopSharedSpend
    self.stopUnified = stopUnified
  }

  func receive(_ scanned: String, release: @escaping () -> Void = {}) {
    guard active, !inFlight else {
      release()
      return
    }
    let fragment = IOSQrFrameValidator.lowercaseUr(scanned)
    let bytes = fragment.utf8
    // Unified scans show unsupported-QR guidance and keep scanning; address
    // scans skip the frame. Signing scans still fail the whole capture.
    var unifiedText = false
    if !bytes.isEmpty, bytes.count <= IOSQrFrameValidator.maximumFragmentBytes,
       !bytes.allSatisfy({ $0 < 128 }) {
      switch nonASCIIFrame() {
      case .fail: break
      case .ignore: release(); return
      case .submit: unifiedText = true
      }
    }
    guard !bytes.isEmpty, unifiedText || bytes.allSatisfy({ $0 < 128 }) else {
      fail("camera_invalid_frame", release: IOSQrFrameRelease(release))
      return
    }
    if bytes.count > IOSQrFrameValidator.maximumFragmentBytes {
      onResourceLimit()
      fail("camera_resource_limit", release: IOSQrFrameRelease(release))
      return
    }
    guard unifiedText || IOSQrFrameValidator.isValidFragment(fragment) else {
      fail("camera_invalid_frame", release: IOSQrFrameRelease(release))
      return
    }
    // One bounded fragment belongs to this capture only. A busy frame must not
    // replace it, and nonconsecutive repeats still reach native flood limits.
    guard fragment != lastSubmittedFragment else {
      release()
      return
    }
    lastSubmittedFragment = fragment
    let releaseOnce = IOSQrFrameRelease(release)
    currentRelease = releaseOnce
    inFlight = true
    let ticket = generation
    submit(fragment) { [weak self] response in
      guard let self, self.active, self.generation == ticket else {
        releaseOnce.run()
        return
      }
      switch IOSQrCameraResponse.classify(response) {
      case .progress:
        // A paused frame never reached native, so the same static QR must be
        // read again after resume.
        if IOSQrCameraResponse.isUnifiedPaused(response) { self.lastSubmittedFragment = nil }
        self.emit(response) { [weak self] in
          releaseOnce.run()
          guard let self, self.active, self.generation == ticket else { return }
          self.currentRelease = nil
          self.inFlight = false
        }
      case .terminal:
        self.active = false
        self.inFlight = false
        self.lastSubmittedFragment = nil
        self.generation &+= 1
        if IOSQrCameraResponse.isAddressAccepted(response) {
          releaseOnce.run()
          self.currentRelease = nil
          self.addressStopPending = true
          let stoppedGeneration = self.generation
          self.stopAddress { [weak self] in
            guard let self, self.addressStopPending, self.generation == stoppedGeneration else { return }
            self.addressStopPending = false
            self.emit(response) {}
          }
          return
        }
        if IOSQrCameraResponse.isSharedSpendAccepted(response) {
          releaseOnce.run()
          self.currentRelease = nil
          self.addressStopPending = true
          let stoppedGeneration = self.generation
          self.stopSharedSpend { [weak self] in
            guard let self, self.addressStopPending, self.generation == stoppedGeneration else { return }
            self.addressStopPending = false
            self.emit(response) {}
          }
          return
        }
        if IOSQrCameraResponse.isUnifiedCandidate(response) {
          releaseOnce.run()
          self.currentRelease = nil
          self.addressStopPending = true
          let stoppedGeneration = self.generation
          self.stopUnified { [weak self] in
            guard let self, self.addressStopPending, self.generation == stoppedGeneration else { return }
            self.addressStopPending = false
            self.emit(response) {}
          }
          return
        }
        self.stop()
        self.emit(response) { [weak self] in
          releaseOnce.run()
          self?.currentRelease = nil
        }
      case .invalid:
        self.fail("camera_native", release: releaseOnce)
      }
    }
  }

  func invalidate(preservePendingTerminal: Bool = false) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard active || inFlight || currentRelease != nil || addressStopPending else { return }
    active = false
    inFlight = false
    lastSubmittedFragment = nil
    if preservePendingTerminal {
      // A physical close is the terminal path for an accepted address or
      // shared-spend scan. Stop new frames without cancelling its delivery.
      currentRelease?.run()
      currentRelease = nil
      return
    }
    generation &+= 1
    addressStopPending = false
    currentRelease?.run()
    currentRelease = nil
  }

  func resumeTransferred() -> Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    guard !inFlight, currentRelease == nil, !addressStopPending else { return false }
    if active { return true }
    generation &+= 1
    lastSubmittedFragment = nil
    active = true
    return true
  }

  var canResumeTransferred: Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    return !active && !inFlight && currentRelease == nil && !addressStopPending
  }

  private func fail(_ code: String, release releaseOnce: IOSQrFrameRelease) {
    currentRelease = releaseOnce
    active = false
    inFlight = false
    lastSubmittedFragment = nil
    generation &+= 1
    stop()
    emit(IOSQrCameraResponse.error(code)) { [weak self] in
      releaseOnce.run()
      self?.currentRelease = nil
    }
  }
}
