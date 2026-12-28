import Foundation
import CoreImage

/// Owned raw bytes for a single QR frame or a plain receive address.
final class IOSQrPayload {
  private var bytes: [UInt8]

  init(bytes: [UInt8]) { self.bytes = bytes }
  deinit { bytes.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) } }

  func withBytes<T>(_ read: (UnsafeBufferPointer<UInt8>) -> T) -> T {
    bytes.withUnsafeBufferPointer(read)
  }

  static func read(_ descriptor: CIQRCodeDescriptor?, text: @autoclosure () -> String?) -> IOSQrPayload? {
    if let descriptor {
      let data = descriptor.errorCorrectedPayload
      let version = descriptor.symbolVersion
      guard (1...40).contains(version), let first = data.first else { return nil }
      if first >> 4 == 4 {
        // A single QR byte segment starts after mode (4 bits) and count
        // (8 bits at versions 1–9, 16 otherwise). Its final nibble is followed
        // by the four-bit terminator. Never interpret the payload as UTF-8.
        let start = version < 10 ? 1 : 2
        guard data.count > start else { return nil }
        let count = version < 10
          ? Int(first & 15) << 4 | Int(data[1] >> 4)
          : Int(first & 15) << 12 | Int(data[1]) << 4 | Int(data[2] >> 4)
        guard count > 0, count < data.count - start else { return nil }
        let firstByte = data[start] << 4 | data[start + 1] >> 4
        if firstByte == 0x08 {
          guard data[start + count] & 15 == 0 else { return nil }
          // The count check above includes the trailing nibble of the last byte.
          return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            IOSQrPayload(bytes: (start..<(start + count)).map { raw[$0] << 4 | raw[$0 + 1] >> 4 })
          }
        }
      }
    }
    // Plain receive addresses can use mixed QR segments.
    guard let address = text(), !address.isEmpty, address.utf8.first != 8 else { return nil }
    return IOSQrPayload(bytes: Array(address.utf8))
  }
}


enum IOSQrFrameValidator {
  static func isValidHandle(_ handle: String) -> Bool {
    handle.utf8.count == 64 && handle.utf8.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
    }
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

  static func isUnifiedUnsupported(_ data: Data) -> Bool {
    guard let value = parse(data) else { return false }
    return exactStatus(value) == "unifiedUnsupported"
  }

  static func unifiedPaused(handle: String) -> Data {
    (try? JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": handle, "status": "unifiedPaused",
    ])) ?? Data()
  }

  static func platformPublication(
    _ data: Data,
    unifiedCaptureOrigin: Bool
  ) -> PlatformPublication {
    guard let value = parse(data) else { return .publish }
    let status = exactStatus(value)
    switch status {
    case "unifiedCandidate", "unifiedUnsupported", "unifiedPaused": return .suppress
    default: break
    }
    guard unifiedCaptureOrigin, value["ok"] as? Bool == true,
          validEncoding(data), classify(value, exactStatus: status) != .invalid else { return .publish }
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

  // Parse once per decision. A numeric 1 must never stand in for a JSON boolean.
  private static func parse(_ data: Data) -> [String: Any]? {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let ok = value["ok"] as? NSNumber,
          CFGetTypeID(ok) == CFBooleanGetTypeID() else { return nil }
    return value
  }

  private static func exactStatus(_ value: [String: Any]) -> String? {
    guard value.count == 3, value["ok"] as? Bool == true,
          let handle = value["handle"] as? String,
          IOSQrFrameValidator.isValidHandle(handle) else { return nil }
    return value["status"] as? String
  }

  static func classify(_ data: Data) -> Classification {
    inspect(data).classification
  }

  private static func validEncoding(_ data: Data) -> Bool {
    !data.isEmpty && data.count <= maximumBytes && String(data: data, encoding: .utf8) != nil
  }

  fileprivate static func inspect(_ data: Data) -> (classification: Classification, status: String?) {
    guard validEncoding(data), let value = parse(data) else {
      return (.invalid, nil)
    }
    let status = exactStatus(value)
    return (classify(value, exactStatus: status), status)
  }

  private static func classify(_ dictionary: [String: Any], exactStatus: String?) -> Classification {
    if dictionary["ok"] as? Bool == false { return .terminal }
    switch exactStatus {
    case "addressAccepted", "sharedSpendAccepted", "unifiedCandidate": return .terminal
    case "unifiedUnsupported", "unifiedPaused", "addressInvalid": return .progress
    default: break
    }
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
      "camera_inactive", "camera_invalid_frame", "camera_invalid_handle",
      "camera_native", "camera_permission", "camera_resource_limit",
      "camera_timeout", "camera_unavailable",
    ]
    let error = allowed.contains(code) ? code : "camera_native"
    return (try? JSONSerialization.data(withJSONObject: [
      "ok": false, "error": error,
    ])) ?? Data(#"{"ok":false,"error":"camera_native"}"#.utf8)
  }
}

final class IOSQrFrameAdmission {
  private let lock = NSLock()
  private var closed = false
  private var occupied = false

  func acquire() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !closed, !occupied else { return false }
    occupied = true
    return true
  }

  func release() { lock.lock(); occupied = false; lock.unlock() }
  func close() { lock.lock(); closed = true; occupied = false; lock.unlock() }
}

final class IOSQrCaptureLifecycle {
  private let lock = NSLock()
  private var closed = false
  private var paused = false

  @discardableResult
  func close() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !closed else { return false }
    closed = true; paused = false
    return true
  }

  func isClosed() -> Bool { lock.lock(); defer { lock.unlock() }; return closed }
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

  func start(startRunning: () -> Void, isRunning: () -> Bool, stopRunning: () -> Void) {
    guard !isClosed() else { return }
    startRunning()
    if isClosed(), isRunning() { stopRunning() }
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
  init(_ callback: @escaping () -> Void) { self.callback = callback }
  func run() {
    lock.lock(); let cb = callback; callback = nil; lock.unlock()
    cb?()
  }
  deinit { run() }
}

/// Thin coordinator over Rust's S8d `vault_camera_frame` / `vault_camera_frame_delivered`.
/// Rust owns 4096-byte bounds, ASCII/UTF-8 validation, purpose-specific
/// non-ASCII policy, duplicate suppression, fatal classification and claims.
final class IOSQrFrameCoordinator {
  typealias Submit = (IOSQrPayload, @escaping (Data, UInt64) -> Void) -> Void
  typealias Deliver = (UInt64, Bool) -> Void
  typealias Emit = (Data, @escaping () -> Void) -> Void
  typealias Stop = () -> Void
  typealias StopAsync = (@escaping () -> Void) -> Void

  private let submit: Submit
  private let deliver: Deliver
  private let emit: Emit
  private let stop: Stop
  private let stopAddress: StopAsync
  private let stopSharedSpend: StopAsync
  private let stopUnified: StopAsync
  private var active = true
  private var inFlight = false
  private var generation: UInt64 = 0
  private var currentRelease: IOSQrFrameRelease?
  private var addressStopPending = false

  init(
    submit: @escaping Submit,
    deliver: @escaping Deliver = { _, _ in },
    emit: @escaping Emit,
    stop: @escaping Stop,
    stopAddress: @escaping StopAsync,
    stopSharedSpend: @escaping StopAsync = { _ in },
    stopUnified: @escaping StopAsync = { _ in }
  ) {
    self.submit = submit; self.deliver = deliver; self.emit = emit
    self.stop = stop; self.stopAddress = stopAddress
    self.stopSharedSpend = stopSharedSpend; self.stopUnified = stopUnified
  }

  func receive(_ scanned: IOSQrPayload, release: @escaping () -> Void = {}) {
    guard active, !inFlight else { release(); return }
    let releaseOnce = IOSQrFrameRelease(release)
    currentRelease = releaseOnce
    inFlight = true
    let ticket = generation
    submit(scanned) { [weak self] response, claim in
      guard let self, self.active, self.generation == ticket else {
        if claim != 0 { self?.deliver(claim, false) }
        releaseOnce.run()
        return
      }
      if response.isEmpty {
        // Ignored / paused / busy / duplicate decided by Rust with no emission.
        if claim != 0 { self.deliver(claim, true) }
        releaseOnce.run()
        self.currentRelease = nil
        self.inFlight = false
        return
      }
      let decision = IOSQrCameraResponse.inspect(response)
      switch decision.classification {
      case .progress:
        self.emit(response) { [weak self] in
          if claim != 0 { self?.deliver(claim, true) }
          releaseOnce.run()
          guard let self, self.active, self.generation == ticket else { return }
          self.currentRelease = nil
          self.inFlight = false
        }
      case .terminal:
        self.active = false
        self.inFlight = false
        self.generation &+= 1
        let stopTarget: StopAsync?
        switch decision.status {
        case "addressAccepted": stopTarget = self.stopAddress
        case "sharedSpendAccepted": stopTarget = self.stopSharedSpend
        case "unifiedCandidate": stopTarget = self.stopUnified
        default: stopTarget = nil
        }
        if let stopTarget {
          releaseOnce.run()
          self.currentRelease = nil
          self.addressStopPending = true
          let stoppedGeneration = self.generation
          stopTarget { [weak self] in
            guard let self, self.addressStopPending, self.generation == stoppedGeneration else {
              if claim != 0 { self?.deliver(claim, false) }
              return
            }
            self.addressStopPending = false
            self.emit(response) {
              if claim != 0 { self.deliver(claim, true) }
            }
          }
          return
        }
        self.stop()
        self.emit(response) { [weak self] in
          if claim != 0 { self?.deliver(claim, true) }
          releaseOnce.run()
          self?.currentRelease = nil
        }
      case .invalid:
        self.fail("camera_native", claim: claim, release: releaseOnce)
      }
    }
  }

  func invalidate() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard active || inFlight || currentRelease != nil || addressStopPending else { return }
    active = false; inFlight = false; generation &+= 1; addressStopPending = false
    currentRelease?.run(); currentRelease = nil
  }

  func resumeTransferred() -> Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    guard !addressStopPending else { return false }
    // Ordinary foreground resume preserves the pending Flutter receipt.
    if active { return true }
    guard !inFlight, currentRelease == nil else { return false }
    generation &+= 1; active = true
    return true
  }

  var canResumeTransferred: Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    return !active && !inFlight && currentRelease == nil && !addressStopPending
  }

  private func fail(_ code: String, claim: UInt64, release releaseOnce: IOSQrFrameRelease) {
    currentRelease = releaseOnce
    active = false; inFlight = false; generation &+= 1
    stop()
    emit(IOSQrCameraResponse.error(code)) { [weak self] in
      if claim != 0 { self?.deliver(claim, false) }
      releaseOnce.run()
      self?.currentRelease = nil
    }
  }
}
