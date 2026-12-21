import Foundation
import CoreImage

/// One owned camera-to-Rust buffer. The ASCII prefix is private to the native
/// bridge. Accepting it from a text QR would bypass binary frame admission.
final class IOSQrPayload {
  private var bytes: [UInt8]

  init(bridge: String) { bytes = Array(bridge.utf8) }
  private init(bytes: [UInt8]) { self.bytes = bytes }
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
        func byte(_ i: Int) -> UInt8 { data[start + i] << 4 | data[start + i + 1] >> 4 }
        if byte(0) == 0x08 {
          guard count <= (4096 - 3) / 2, data[start + count] & 15 == 0 else { return nil }
          let digits = Array("0123456789abcdef".utf8)
          var result = Array("VQ:".utf8)
          result.reserveCapacity(3 + count * 2)
          for i in 0..<count {
            let value = Int(byte(i))
            result.append(digits[value >> 4])
            result.append(digits[value & 15])
          }
          return IOSQrPayload(bytes: result)
        }
      }
    }
    // Plain receive addresses can use mixed QR segments.
    guard let address = text(), address.prefix(3).uppercased() != "VQ:" else { return nil }
    return IOSQrPayload(bridge: address)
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

  static func isAddressAccepted(_ data: Data) -> Bool {
    exactStatus(data, status: "addressAccepted")
  }

  static func isSharedSpendAccepted(_ data: Data) -> Bool {
    exactStatus(data, status: "sharedSpendAccepted")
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
    if !ok.boolValue { return .terminal }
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
      switch IOSQrCameraResponse.classify(response) {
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
        if IOSQrCameraResponse.isAddressAccepted(response) { stopTarget = self.stopAddress }
        else if IOSQrCameraResponse.isSharedSpendAccepted(response) { stopTarget = self.stopSharedSpend }
        else if IOSQrCameraResponse.isUnifiedCandidate(response) { stopTarget = self.stopUnified }
        else { stopTarget = nil }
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
