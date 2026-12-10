import AVFoundation
import Flutter
import Foundation
import UIKit

enum IOSQrFrameValidator {
  static let maximumFragmentBytes = 4096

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

  func invalidate() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard active || inFlight || currentRelease != nil || addressStopPending else { return }
    active = false
    inFlight = false
    lastSubmittedFragment = nil
    generation &+= 1
    addressStopPending = false
    currentRelease?.run()
    currentRelease = nil
  }

  func resumeTransferred() -> Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    guard !active, !inFlight, currentRelease == nil, !addressStopPending else { return false }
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

final class IOSQrCameraRegistration {
  static let permissionChannelName = "com.keplr.vizor.vault/camera"
  static let viewType = "com.keplr.vizor.vault/qr-camera"

  let viewFactory: IOSQrCameraViewFactory
  private let permissionChannel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger, bridge: NativeBridge) {
    viewFactory = IOSQrCameraViewFactory(messenger: messenger, bridge: bridge)
    permissionChannel = FlutterMethodChannel(
      name: Self.permissionChannelName,
      binaryMessenger: messenger
    )
    permissionChannel.setMethodCallHandler { call, result in
      guard call.method == "permission" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard call.arguments == nil || call.arguments is NSNull else {
        result(FlutterError(code: "invalid_argument", message: "Invalid camera permission request.", details: nil))
        return
      }
      bridge.requestCameraPermission { outcome in
        switch outcome {
        case .success(let granted): result(granted)
        case .failure(let failure): result(FlutterError(code: failure.channelCode, message: "Camera access could not be checked.", details: nil))
        }
      }
    }
  }
}

final class IOSQrCameraViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  private let bridge: NativeBridge

  init(messenger: FlutterBinaryMessenger, bridge: NativeBridge) {
    self.messenger = messenger
    self.bridge = bridge
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    IOSQrCameraPlatformView(
      frame: frame,
      viewId: viewId,
      arguments: args,
      messenger: messenger,
      bridge: bridge
    )
  }
}

/// Immutable capture-epoch delegate. After its consumer is fenced, a late
/// framework callback can only fail record admission and drop locally.
private final class IOSQrMetadataProxy: NSObject,
  AVCaptureMetadataOutputObjectsDelegate
{
  let consumer: IOSCaptureConsumer
  private let receive: (
    IOSCaptureConsumer, AVCaptureMetadataOutput, [AVMetadataObject], AVCaptureConnection
  ) -> Void

  init(
    consumer: IOSCaptureConsumer,
    receive: @escaping (
      IOSCaptureConsumer, AVCaptureMetadataOutput, [AVMetadataObject], AVCaptureConnection
    ) -> Void
  ) {
    self.consumer = consumer
    self.receive = receive
  }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    receive(consumer, output, metadataObjects, connection)
  }
}

/// A capture callback may release the platform view on a worker. The holder
/// itself may also die there, but its Flutter channel is consumed only on main.
private final class IOSQrCameraChannelRetirement {
  private let lock = NSLock()
  private var ownedChannel: FlutterMethodChannel?
  private var retiring = false
  private var retired = false
  private var waiters: [() -> Void] = []

  var channel: FlutterMethodChannel? {
    dispatchPrecondition(condition: .onQueue(.main))
    lock.lock(); defer { lock.unlock() }
    return ownedChannel
  }

  init(_ channel: FlutterMethodChannel) { ownedChannel = channel }

  func retire(completion: @escaping () -> Void = {}) {
    let begin: Bool
    lock.lock()
    if retired {
      lock.unlock()
      if Thread.isMainThread { completion() }
      else { DispatchQueue.main.async(execute: completion) }
      return
    }
    waiters.append(completion)
    begin = !retiring
    retiring = true
    lock.unlock()
    guard begin else { return }
    if Thread.isMainThread { finish() }
    else { DispatchQueue.main.async { self.finish() } }
  }

  private func finish() {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !retired else { lock.unlock(); return }
    let channel = ownedChannel
    ownedChannel = nil
    lock.unlock()
    channel?.setMethodCallHandler(nil)
    lock.lock()
    retired = true
    let callbacks = waiters
    waiters.removeAll()
    lock.unlock()
    callbacks.forEach { $0() }
  }
}

// All torch hardware access is serialized on the existing camera session queue.
struct IOSQrTorchDevice {
  let available: () -> Bool
  let enabled: () -> Bool
  let write: (Bool) throws -> Void
}

final class IOSQrTorchSwitch {
  enum Failure: Error { case inactive, unavailable }
  private var device: IOSQrTorchDevice?
  private var observations: [NSKeyValueObservation] = []
  var state: (available: Bool, enabled: Bool)? {
    guard let device else { return nil }
    let available = device.available()
    return (available, available && device.enabled())
  }
  func bind(_ device: IOSQrTorchDevice) {
    close()
    self.device = device
    turnOff()
  }
  func setEnabled(_ enabled: Bool, current: () -> Bool) throws {
    guard current(), let device else { throw Failure.inactive }
    guard !enabled || device.available() else { throw Failure.unavailable }
    try device.write(enabled)
  }
  func installObservations(_ tokens: [NSKeyValueObservation]) {
    observations.forEach { $0.invalidate() }
    observations = tokens
  }
  func turnOff() { try? device?.write(false) }
  func close() {
    observations.forEach { $0.invalidate() }
    observations.removeAll()
    turnOff()
    device = nil
  }
}

final class IOSQrCameraPlatformView: NSObject, FlutterPlatformView,
  AVCaptureMetadataOutputObjectsDelegate
{
  private let previewView: IOSQrPreviewView
  private let viewId: Int64
  private var observedFirstVideoFrame = false
  private var publishedFirstVideoFrame = false
  private var firstVideoFrameRetired = false
  private let handle: String?
  private let unifiedCaptureOrigin: Bool
  private var cameraAdmission: IOSCameraAdmission?
  private var cameraUse: IOSVaultStorageGate.Use?
  private let channelRetirement: IOSQrCameraChannelRetirement
  private var channel: FlutterMethodChannel? { channelRetirement.channel }
  private let bridge: NativeBridge
  private let sessionQueue = DispatchQueue(label: "com.keplr.vizor.vault.qr-camera.session")
  private let metadataQueue = DispatchQueue(label: "com.keplr.vizor.vault.qr-camera.metadata")
  private let captureSession = AVCaptureSession()
  private let torchSwitch = IOSQrTorchSwitch()
  private var lastTorchState: [String: Bool]?
  private let metadataOutput = AVCaptureMetadataOutput()
  private let frameAdmission = IOSQrFrameAdmission()
  private let captureLifecycle = IOSQrCaptureLifecycle()
  private var observers: [NSObjectProtocol] = []
  private var startRequested = false
  private var sourceFenced = false
  private var sourceSentinelArrived = false
  private var sourceDrainCompletion: (() -> Void)?
  private var captureRecord: IOSCaptureCleanupRecord?
  private var metadataProxy: IOSQrMetadataProxy?

  private lazy var coordinator: IOSQrFrameCoordinator = IOSQrFrameCoordinator(
    submit: { [weak self] fragment, completion in
      guard let self, let admission = self.cameraAdmission else {
        completion(IOSQrCameraResponse.error("camera_invalid_handle"))
        return
      }
      guard !self.unifiedCaptureOrigin || self.captureRecord != nil else {
        self.cameraUse?.block()
        completion(IOSQrCameraResponse.error("camera_inactive"))
        return
      }
      let nativeRecord = self.captureRecord
      let nativeTicket: IOSCaptureCleanupRecord.Ticket?
      if let record = nativeRecord {
        guard let ticket = record.admit(.nativeWork, consumer: record.currentConsumer) else {
          completion(IOSQrCameraResponse.error("camera_inactive"))
          return
        }
        nativeTicket = ticket
      } else {
        nativeTicket = nil
      }
      self.bridge.submitScanFrame(
        admission: admission,
        fragment: fragment
      ) { [weak self] response in
        defer {
          if let nativeTicket, let nativeRecord {
            DispatchQueue.main.async { [weak self] in
              if let self { self.releaseCaptureTicket(nativeTicket, record: nativeRecord) }
              else { nativeRecord.release(nativeTicket) }
            }
          }
        }
        guard let self else { completion(response); return }
        if IOSQrCameraResponse.isUnifiedPaused(response) {
          completion(response)
        } else if IOSQrCameraResponse.isError(response, code: "camera_inactive"),
                  self.bridge.shouldRetainPausedCamera(admission),
                  !self.captureLifecycle.isClosed() {
          completion(IOSQrCameraResponse.unifiedPaused(handle: admission.handle))
        } else {
          completion(response)
        }
      }
    },
    emit: { [weak self] response, delivered in
      guard let self else {
        delivered()
        return
      }
      IOSQrCameraResponse.routePlatformPublication(
        response,
        unifiedCaptureOrigin: self.unifiedCaptureOrigin,
        delivered: delivered
      ) { delivered in
        self.channel?.invokeMethod(
          "result",
          arguments: FlutterStandardTypedData(bytes: response),
          result: { _ in delivered() }
        )
      }
    },
    onResourceLimit: { [weak self] in
      guard let self, let admission = self.cameraAdmission else { return }
      _ = self.bridge.rejectSharedSpendCameraResource(admission)
    },
    stop: { [weak self] in
      self?.stopCapture()
    },
    stopAddress: { [weak self] stopped in
      guard let self, let admission = self.cameraAdmission else { return }
      self.stopCapture { [weak self] in
        guard let self else { return }
        if self.bridge.confirmAddressCameraStopped(admission) { stopped() }
        else { self.coordinator.invalidate() }
      }
    },
    stopSharedSpend: { [weak self] stopped in
      guard let self, let admission = self.cameraAdmission else { return }
      if self.unifiedCaptureOrigin {
        guard let record = self.captureRecord else {
          self.cameraUse?.block()
          self.coordinator.invalidate()
          return
        }
        record.closeAndJoin(consumer: record.currentConsumer) { [weak self] result in
          DispatchQueue.main.async {
            guard let self, (try? result.get()) != nil,
                  self.bridge.confirmSharedSpendCameraStopped(admission) else {
              self?.coordinator.invalidate()
              return
            }
            stopped()
          }
        }
        return
      }
      IOSQrTerminalCameraStop.sharedSpend(
        stopPhysical: { [weak self] completion in
          self?.stopCapture(releaseAdmission: false, completion: completion)
        },
        confirmStopped: { [weak self] in
          self?.bridge.confirmSharedSpendCameraStopped(admission) == true
        },
        releaseOnFailure: { [weak self] in self?.bridge.releaseCamera(admission) },
        completion: { [weak self] confirmed in
          guard let self else { return }
          self.cameraAdmission = nil
          if confirmed { stopped() }
          else { self.coordinator.invalidate() }
        }
      )
    },
    stopUnified: { [weak self] stopped in
      guard let self, let admission = self.cameraAdmission else { return }
      if self.bridge.unifiedCandidateRequiresTerminalClose(admission) {
        self.closeUnifiedCandidate(stopped)
      } else {
        self.fenceUnifiedCandidate(stopped)
      }
    },
    nonASCIIFrame: { [weak self] in
      switch self?.cameraAdmission?.purpose {
      case .unified?: return .submit
      case .receiveAddress?: return .ignore
      default: return .fail
      }
    }
  )

  convenience init(
    frame: CGRect, viewId: Int64, arguments: Any?,
    messenger: FlutterBinaryMessenger, bridge: NativeBridge
  ) {
    self.init(viewId: viewId, arguments: arguments, messenger: messenger, bridge: bridge,
      preview: IOSQrPreviewView(frame: frame))
  }

  private init(
    viewId: Int64, arguments: Any?, messenger: FlutterBinaryMessenger,
    bridge: NativeBridge, preview: IOSQrPreviewView
  ) {
    var reservedUnifiedOrigin = false
    previewView = preview
    self.viewId = viewId
    self.bridge = bridge
    channelRetirement = IOSQrCameraChannelRetirement(FlutterMethodChannel(
      name: "com.keplr.vizor.vault/qr-camera/\(viewId)",
      binaryMessenger: messenger
    ))
    if let dictionary = arguments as? [String: Any], Set(dictionary.keys) == ["handle"],
       let candidate = dictionary["handle"] as? String,
       IOSQrFrameValidator.isValidHandle(candidate) {
      handle = candidate
      cameraAdmission = bridge.reserveCamera(viewId: viewId, handle: candidate)
      reservedUnifiedOrigin = cameraAdmission?.purpose == .unified
      cameraUse = cameraAdmission.flatMap { bridge.acquireCameraUse($0) }
      if cameraUse == nil, let rejected = cameraAdmission {
        bridge.releaseCamera(rejected); cameraAdmission = nil
      }
    } else {
      handle = nil
      cameraAdmission = nil
    }
    unifiedCaptureOrigin = reservedUnifiedOrigin
    super.init()

    previewView.backgroundColor = IOSRecoveryStyle.role(0x232828, 0x232828)
    let previewAttached = previewView.attach(captureSession)
    if !previewAttached {
      if unifiedCaptureOrigin, let admission = cameraAdmission {
        cameraUse?.block(); cameraUse?.close(); cameraUse = nil
        _ = bridge.failUnifiedCaptureInstallation(admission)
      } else {
        cameraAdmission.map(bridge.releaseCamera)
        cameraUse?.close(); cameraUse = nil; cameraAdmission = nil
      }
    }
    if let admission = cameraAdmission, admission.purpose == .unified,
       previewAttached {
      if let source = bridge.unifiedCaptureSource(admission) {
        let identity = IOSStableCaptureIdentity(
          root: ObjectIdentifier(self),
          session: ObjectIdentifier(captureSession),
          preview: ObjectIdentifier(previewView),
          token: admission.token,
          viewId: admission.viewId,
          generation: admission.generation)
        let record = IOSCaptureCleanupRecord(
          identity: identity, source: source,
          stop: { [self] record in closeCaptureRecord(record) })
        let proxy = IOSQrMetadataProxy(consumer: source) { [weak self] consumer, output, values, connection in
          self?.receiveMetadata(
            consumer: consumer, output: output,
            metadataObjects: values, connection: connection)
        }
        if bridge.installUnifiedCapture(record, admission: admission) {
          captureRecord = record
          metadataProxy = proxy
        } else {
          cameraUse?.block(); cameraUse?.close(); cameraUse = nil
          _ = bridge.failUnifiedCaptureInstallation(admission)
        }
      } else {
        cameraUse?.block(); cameraUse?.close(); cameraUse = nil
        _ = bridge.failUnifiedCaptureInstallation(admission)
      }
    }
    if let cameraAdmission, (!unifiedCaptureOrigin || captureRecord != nil),
       !bridge.attachCamera(
         cameraAdmission,
         close: { [weak self] in self?.invalidateAndStop() },
         prepareTransfer: { [weak self] selected in
           guard let self, self.canAcceptTransferredAdmission(selected) else { return nil }
           return { [self] in self.acceptTransferredAdmission(selected) }
         },
         terminalClose: { [weak self] completion in
           self?.closeTransferredCandidate(completion) ?? completion(false)
         },
         releaseCaptureRoot: { [weak self] identity in
           self?.releaseCaptureRoot(identity) == true
         }
       ) {
      if let record = captureRecord {
        cameraUse?.block(); cameraUse?.close(); cameraUse = nil
        failCaptureCleanup(record)
        _ = bridge.cancelUnifiedCapture(cameraAdmission)
      } else {
        bridge.releaseCamera(cameraAdmission)
        cameraUse?.close(); cameraUse = nil
        self.cameraAdmission = nil
      }
    }
    if let admission = cameraAdmission, admission.purpose != .unified,
       !bridge.registerScanPreviewCameraWork(admission) {
      bridge.releaseCamera(admission); cameraUse?.close(); cameraUse = nil; cameraAdmission = nil
    }
    if cameraAdmission != nil, !firstVideoFrameRetired, !captureLifecycle.isClosed() {
      previewView.observeFirstVideoFrame(session: captureSession) { [weak self] in
        guard let self, !self.firstVideoFrameRetired, !self.captureLifecycle.isClosed(),
              self.captureRecord?.isClosing != true, self.captureRecord?.hasFault != true else { return }
        self.observedFirstVideoFrame = true
        self.publishFirstVideoFrameIfCurrent()
      }
    }
    installLifecycleObservers()
    channel?.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  deinit {
    channelRetirement.retire()
    observers.forEach(NotificationCenter.default.removeObserver)
    frameAdmission.close()
    captureLifecycle.close()
    if let cameraAdmission {
      let owner = bridge
      if unifiedCaptureOrigin {
        cameraUse?.block()
      } else if Thread.isMainThread {
        owner.scanPreviewCameraClosing(cameraAdmission); owner.releaseCamera(cameraAdmission)
      } else { DispatchQueue.main.async {
        owner.scanPreviewCameraClosing(cameraAdmission); owner.releaseCamera(cameraAdmission)
      } }
    }
    metadataOutput.setMetadataObjectsDelegate(nil, queue: nil)
    let session = captureSession; let use = cameraUse
    let preview = previewView; let metadataQueue = metadataQueue
    let owner = bridge; let admission = cameraAdmission
    if Thread.isMainThread { preview.conceal() }
    else { DispatchQueue.main.async { preview.conceal() } }
    let torch = torchSwitch
    sessionQueue.async { torch.close() }
    IOSCameraShutdown.stop(on: sessionQueue, use: nil,
      isRunning: { session.isRunning }, stopRunning: session.stopRunning) {
        metadataQueue.async {
          DispatchQueue.main.async {
            guard preview.detach(session) else {
              use?.block(); use?.close()
              return
            }
            if session.isRunning { use?.block() }
            use?.close()
            if let admission { owner.scanPreviewCameraDrained(admission) }
          }
        }
      }
  }

  func view() -> UIView { previewView }

  #if DEBUG
  convenience init(
    testPreview: IOSQrPreviewView, viewId: Int64, arguments: Any?,
    messenger: FlutterBinaryMessenger, bridge: NativeBridge
  ) {
    self.init(viewId: viewId, arguments: arguments, messenger: messenger, bridge: bridge, preview: testPreview)
  }
  var testCaptureRecord: IOSCaptureCleanupRecord? { captureRecord }
  var testCaptureSessionRunning: Bool { captureSession.isRunning }

  func testReceiveDecodedFragment(_ fragment: String) {
    precondition(Thread.isMainThread)
    coordinator.receive(fragment)
  }

  func testBindTorchDevice(_ device: IOSQrTorchDevice, completion: @escaping () -> Void) {
    sessionQueue.async { [weak self] in
      self?.torchSwitch.bind(device)
      DispatchQueue.main.async(execute: completion)
    }
  }

  func testEnqueueMetadataWork(_ work: @escaping () -> Void) {
    metadataQueue.async(execute: DispatchWorkItem(block: work))
  }
  #endif

  private func publishFirstVideoFrameIfCurrent() {
    precondition(Thread.isMainThread)
    guard observedFirstVideoFrame, !publishedFirstVideoFrame, !firstVideoFrameRetired,
          !sourceFenced, captureLifecycle.canReceive(),
          let admission = cameraAdmission, admission.viewId == viewId,
          bridge.isCameraPresentationCurrent(admission), previewView.isRendering(session: captureSession),
          let channel else { return }
    if let record = captureRecord {
      let identity = record.identity, consumer = record.currentConsumer
      guard !record.isClosing, !record.hasFault,
            identity.root == ObjectIdentifier(self), identity.session == ObjectIdentifier(captureSession),
            identity.preview == ObjectIdentifier(previewView), identity.viewId == viewId,
            identity.token == admission.token, identity.generation == admission.generation,
            consumer.handle == admission.handle, metadataProxy?.consumer == consumer else { return }
      switch (admission.purpose, consumer.purpose) {
      case (.unified, .unifiedRequestCandidate), (.unified, .unifiedAddress),
           (.requestReview, .requestReview), (.receiveAddress, .receiveAddress): break
      default: return
      }
    } else if unifiedCaptureOrigin { return }
    publishedFirstVideoFrame = true
    previewView.stopObservingFirstVideoFrame()
    channel.invokeMethod("firstVideoFrame", arguments: ["version": 1, "viewId": viewId])
    refreshTorchState()
  }

  private func canUseTorch() -> Bool {
    precondition(Thread.isMainThread)
    guard publishedFirstVideoFrame, !firstVideoFrameRetired, !sourceFenced,
          captureLifecycle.canReceive(), let admission = cameraAdmission,
          bridge.isCameraPresentationCurrent(admission) else { return false }
    if let record = captureRecord {
      return !record.isClosing && !record.hasFault
        && record.currentConsumer.handle == admission.handle
    }
    return !unifiedCaptureOrigin
  }

  private func refreshTorchState() {
    sessionQueue.async { [weak self] in
      guard let self, let state = self.torchSwitch.state else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.canUseTorch() else { return }
        let value = ["available": state.available, "enabled": state.enabled]
        guard self.lastTorchState != value else { return }
        self.lastTorchState = value
        self.channel?.invokeMethod("torchState", arguments: ["version": 1,
          "viewId": self.viewId, "available": state.available, "enabled": state.enabled])
      }
    }
  }

  private func setTorch(_ argument: Any?, result: @escaping FlutterResult) {
    guard let value = argument as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
      result(FlutterError(code: "invalid_argument", message: "setTorch takes a boolean.", details: nil))
      return
    }
    guard canUseTorch() else {
      result(FlutterError(code: "camera_inactive", message: nil, details: nil)); return
    }
    let record = captureRecord
    sessionQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async { result(FlutterError(code: "camera_inactive", message: nil, details: nil)) }
        return
      }
      let replyError: FlutterError?
      do {
        try self.torchSwitch.setEnabled(value.boolValue, current: {
          self.captureLifecycle.canReceive() && record?.isClosing != true
        })
        replyError = nil
      } catch IOSQrTorchSwitch.Failure.inactive {
        replyError = FlutterError(code: "camera_inactive", message: nil, details: nil)
      } catch {
        replyError = FlutterError(code: "torch_unavailable", message: nil, details: nil)
      }
      self.refreshTorchState()
      DispatchQueue.main.async { result(replyError) }
    }
  }

  private func retireFirstVideoFrame() {
    precondition(Thread.isMainThread)
    // A native-only close need not produce a Flutter lifecycle/dispose event.
    if lastTorchState != nil {
      lastTorchState = nil
      channel?.invokeMethod("torchState", arguments: ["version": 1, "viewId": viewId,
        "available": false, "enabled": false])
    }
    firstVideoFrameRetired = true
    previewView.stopObservingFirstVideoFrame()
  }

  private func acceptTransferredAdmission(_ admission: IOSCameraAdmission) -> Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let current = cameraAdmission,
          current.purpose == .unified,
          admission.purpose == .requestReview,
          current.token == admission.token,
          current.viewId == admission.viewId,
          current.generation == admission.generation,
          current.handle != admission.handle,
          sourceFenced,
          bridge.canStartCamera(admission),
          !captureLifecycle.isClosed() else { return false }
    cameraAdmission = admission
    sourceFenced = false
    guard let record = captureRecord,
          record.currentConsumer.handle == admission.handle,
          record.currentConsumer.purpose == .requestReview,
          coordinator.resumeTransferred() else {
      coordinator.invalidate()
      stopCapture(releaseAdmission: false)
      return false
    }
    metadataProxy = IOSQrMetadataProxy(consumer: record.currentConsumer) {
      [weak self] consumer, output, values, connection in
      self?.receiveMetadata(
        consumer: consumer, output: output,
        metadataObjects: values, connection: connection)
    }
    let proxy = metadataProxy
    sessionQueue.sync {
      metadataOutput.setMetadataObjectsDelegate(proxy, queue: metadataQueue)
    }
    publishFirstVideoFrameIfCurrent()
    return true
  }

  private func canAcceptTransferredAdmission(_ admission: IOSCameraAdmission) -> Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let current = cameraAdmission else { return false }
    return current.purpose == .unified && admission.purpose == .requestReview &&
      current.token == admission.token && current.viewId == admission.viewId &&
      current.generation == admission.generation && current.handle != admission.handle &&
      sourceFenced && !captureLifecycle.isClosed() && captureSession.isRunning &&
      captureSession.outputs.contains(where: { $0 === metadataOutput }) &&
      coordinator.canResumeTransferred &&
      bridge.canAcceptTransferredCamera(current, to: admission) &&
      captureRecord?.currentConsumer.handle == admission.handle
  }

  private func fenceUnifiedCandidate(_ fenced: @escaping () -> Void) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let admission = cameraAdmission,
          admission.purpose == .unified,
          !sourceFenced,
          !captureLifecycle.isClosed() else {
      emitStartupError("camera_unavailable")
      return
    }
    fenceCaptureSource(admission) { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.sourceFenced,
              self.cameraAdmission == admission,
              self.bridge.confirmUnifiedCameraFenced(admission) else {
          self?.invalidateAndStop()
          return
        }
        fenced()
      }
    }
  }

  private func fenceCaptureSource(
    _ admission: IOSCameraAdmission,
    completion: @escaping () -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let record = captureRecord,
          record.fenceSource(record.source) else {
      invalidateAndStop()
      return
    }
    sourceFenced = true
    let output = metadataOutput
    sessionQueue.async { [weak self] in
      output.setMetadataObjectsDelegate(nil, queue: nil)
      self?.metadataQueue.async { [weak self] in
        DispatchQueue.main.async {
          guard let self, self.captureRecord === record,
                self.sourceFenced, !self.sourceSentinelArrived,
                self.sourceDrainCompletion == nil else {
            self?.invalidateAndStop()
            return
          }
          self.sourceSentinelArrived = true
          self.sourceDrainCompletion = completion
          self.finishSourceDrainIfReady(record)
        }
      }
    }
  }

  private func closeTransferredCandidate(_ completion: @escaping (Bool) -> Void) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let admission = cameraAdmission,
          admission.purpose == .unified,
          captureRecord != nil,
          !captureLifecycle.isClosed() else {
      completion(false)
      return
    }
    let record = captureRecord!
    record.closeAndJoin(consumer: record.currentConsumer) {
      completion((try? $0.get()) != nil)
    }
  }

  private func closeUnifiedCandidate(_ stopped: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard let admission = cameraAdmission else {
      emitStartupError("camera_unavailable"); return
    }
    guard bridge.prepareUnifiedAddressCapture(admission), captureRecord != nil else {
      emitStartupError("camera_unavailable"); return
    }
    fenceCaptureSource(admission) { [weak self] in
      DispatchQueue.main.async {
        guard let self,
              self.bridge.closeUnifiedCamera(admission, completion: { [weak self] stop in
                guard let self else { return }
                if stop != nil, self.bridge.confirmUnifiedCameraStopped(admission) { stopped() }
                else { self.bridge.releaseCamera(admission); self.coordinator.invalidate() }
              }) else {
          self?.emitStartupError("camera_unavailable")
          return
        }
      }
    }
  }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    receiveMetadata(
      consumer: nil, output: output,
      metadataObjects: metadataObjects, connection: connection)
  }

  private func receiveMetadata(
    consumer: IOSCaptureConsumer?,
    output: AVCaptureMetadataOutput,
    metadataObjects: [AVMetadataObject],
    connection: AVCaptureConnection
  ) {
    let metadataRecord = captureRecord
    let metadataTicket: IOSCaptureCleanupRecord.Ticket?
    if let metadataRecord {
      guard let consumer,
            let ticket = metadataRecord.admit(.metadataCallback, consumer: consumer) else { return }
      metadataTicket = ticket
    } else {
      guard !unifiedCaptureOrigin else { return }
      metadataTicket = nil
    }
    defer {
      if let metadataTicket, let metadataRecord {
        releaseCaptureTicket(metadataTicket, record: metadataRecord)
      }
    }
    guard captureLifecycle.canReceive(), let code = metadataObjects.first(where: {
      ($0 as? AVMetadataMachineReadableCodeObject)?.type == .qr
    }) as? AVMetadataMachineReadableCodeObject,
      let fragment = code.stringValue,
      frameAdmission.acquire()
    else { return }
    let admission = frameAdmission
    let deliveryRecord = captureRecord
    let deliveryTicket: IOSCaptureCleanupRecord.Ticket?
    if let deliveryRecord {
      guard let consumer,
            let ticket = deliveryRecord.admit(.mainDelivery, consumer: consumer) else {
        admission.release()
        return
      }
      deliveryTicket = ticket
    } else {
      deliveryTicket = nil
    }
    DispatchQueue.main.async { [weak self] in
      let releaseDelivery = {
        admission.release()
        if let deliveryTicket, let deliveryRecord {
          if let self { self.releaseCaptureTicket(deliveryTicket, record: deliveryRecord) }
          else { deliveryRecord.release(deliveryTicket) }
        }
      }
      guard let self else {
        releaseDelivery()
        return
      }
      guard self.captureLifecycle.canReceive() else {
        releaseDelivery()
        return
      }
      self.coordinator.receive(fragment, release: releaseDelivery)
    }
  }

  private func handleMethodCall(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    dispatchPrecondition(condition: .onQueue(.main))
    if call.method == "setTorch" {
      setTorch(call.arguments, result: result)
      return
    }
    guard call.method == "start" || call.method == "stop" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard call.arguments == nil || call.arguments is NSNull else {
      result(FlutterError(
        code: "invalid_argument",
        message: "\(call.method) takes no arguments.",
        details: nil
      ))
      return
    }
    if call.method == "stop" {
      result(nil)
      invalidateAndStop()
      return
    }
    guard !startRequested else {
      result(nil)
      return
    }
    startRequested = true
    result(nil)
    if handle == nil || cameraAdmission.map({ !bridge.canStartCamera($0) }) != false {
      DispatchQueue.main.async { [weak self] in
        self?.emitStartupError("camera_invalid_handle")
      }
    } else {
      configureAndStartCapture()
    }
  }

  private func installLifecycleObservers() {
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.willResignActiveNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      if self.cameraAdmission?.purpose.pausesOnTransientInactivity == true { self.pauseRetainedCapture() }
      else { self.invalidateAndStop() }
    })
    observers.append(NotificationCenter.default.addObserver(
      forName: NativeBridge.custodyResumed,
      object: nil, queue: .main
    ) { [weak self] _ in self?.resumeRetainedCapture() })
    for name in [UIApplication.didEnterBackgroundNotification, NativeBridge.custodyAdmission] {
      observers.append(NotificationCenter.default.addObserver(
        forName: name,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.invalidateAndStop()
      })
    }
  }

  private func pauseRetainedCapture() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard cameraAdmission?.purpose.pausesOnTransientInactivity == true,
          captureLifecycle.pause() else { return }
    lastTorchState = nil
    metadataOutput.setMetadataObjectsDelegate(nil, queue: nil)
    let session = captureSession
    sessionQueue.async { [self] in
      torchSwitch.turnOff()
      if session.isRunning { session.stopRunning() }
    }
  }

  private func resumeRetainedCapture() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let admission = cameraAdmission, admission.purpose.pausesOnTransientInactivity,
          !unifiedCaptureOrigin || captureRecord != nil,
          bridge.canStartCamera(admission), captureLifecycle.resume() else { return }
    publishFirstVideoFrameIfCurrent()
    let output = metadataOutput, queue = metadataQueue, session = captureSession
    sessionQueue.async { [weak self] in
      guard let self, !self.captureLifecycle.isClosed() else { return }
      output.setMetadataObjectsDelegate(self.metadataProxy ?? self, queue: queue)
      if !session.isRunning { session.startRunning() }
      if self.captureLifecycle.isClosed(), session.isRunning { session.stopRunning() }
      self.refreshTorchState()
    }
  }

  private func configureAndStartCapture() {
    guard let cameraAdmission, bridge.canStartCamera(cameraAdmission) else {
      emitStartupError("camera_inactive"); return
    }
    guard !unifiedCaptureOrigin || captureRecord != nil else {
      cameraUse?.block()
      emitStartupError("camera_inactive")
      return
    }
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
      DispatchQueue.main.async { [weak self] in
        self?.emitStartupError("camera_permission")
      }
      return
    }
    sessionQueue.async { [weak self] in
      guard let self else { return }
      guard !self.captureLifecycle.isClosed() else { return }
      guard let device = AVCaptureDevice.default(
        .builtInWideAngleCamera,
        for: .video,
        position: .back
      ), let input = try? AVCaptureDeviceInput(device: device) else {
        DispatchQueue.main.async { [weak self] in
          self?.emitStartupError("camera_unavailable")
        }
        return
      }

      self.torchSwitch.bind(IOSQrTorchDevice(
        available: { device.hasTorch && device.isTorchAvailable },
        enabled: { device.isTorchActive },
        write: { enabled in
          guard device.hasTorch else { return }
          try device.lockForConfiguration()
          defer { device.unlockForConfiguration() }
          if enabled { try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel) }
          else { device.torchMode = .off }
        }))
      self.torchSwitch.installObservations([
        device.observe(\.isTorchAvailable, options: [.new]) { [weak self] _, _ in self?.refreshTorchState() },
        device.observe(\.isTorchActive, options: [.new]) { [weak self] _, _ in self?.refreshTorchState() }
      ])
      self.captureSession.beginConfiguration()
      var configurationCommitted = false
      defer {
        if !configurationCommitted {
          self.captureSession.commitConfiguration()
        }
      }
      guard self.captureSession.canSetSessionPreset(.hd1280x720),
            self.captureSession.canAddInput(input),
            self.captureSession.canAddOutput(self.metadataOutput)
      else {
        DispatchQueue.main.async { [weak self] in
          self?.emitStartupError("camera_unavailable")
        }
        return
      }
      self.captureSession.sessionPreset = .hd1280x720
      self.captureSession.addInput(input)
      self.captureSession.addOutput(self.metadataOutput)
      guard self.metadataOutput.availableMetadataObjectTypes.contains(.qr) else {
        DispatchQueue.main.async { [weak self] in
          self?.emitStartupError("camera_unavailable")
        }
        return
      }
      self.metadataOutput.setMetadataObjectsDelegate(
        self.metadataProxy ?? self, queue: self.metadataQueue)
      self.metadataOutput.metadataObjectTypes = [.qr]
      self.captureSession.commitConfiguration()
      configurationCommitted = true
      self.captureLifecycle.start(
        startRunning: self.captureSession.startRunning,
        isRunning: { self.captureSession.isRunning },
        stopRunning: self.captureSession.stopRunning
      )
    }
  }

  private func emitStartupError(_ code: String) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard !captureLifecycle.isClosed() else { return }
    coordinator.invalidate()
    channel?.invokeMethod(
      "result",
      arguments: FlutterStandardTypedData(
        bytes: IOSQrCameraResponse.error(code)
      )
    )
    stopCapture()
  }

  private func releaseCaptureTicket(
    _ ticket: IOSCaptureCleanupRecord.Ticket,
    record: IOSCaptureCleanupRecord
  ) {
    record.release(ticket)
    let finish: () -> Void = { [weak self] in
      self?.finishSourceDrainIfReady(record)
      self?.finishCaptureUseIfReady(record)
    }
    if Thread.isMainThread { finish() } else { DispatchQueue.main.async { finish() } }
  }

  private func finishSourceDrainIfReady(_ record: IOSCaptureCleanupRecord) {
    precondition(Thread.isMainThread)
    guard captureRecord === record, sourceFenced, sourceSentinelArrived,
          sourceDrainCompletion != nil else { return }
    if record.isClosing {
      sourceDrainCompletion = nil
      sourceSentinelArrived = false
      return
    }
    guard record.sourceQueueDrained(record.source) else {
      if record.hasFault { invalidateAndStop() }
      return
    }
    let completion = sourceDrainCompletion
    sourceDrainCompletion = nil
    sourceSentinelArrived = false
    completion?()
  }

  private func failCaptureCleanup(_ record: IOSCaptureCleanupRecord) {
    if let admission = cameraAdmission {
      _ = bridge.quarantineUnifiedCapture(admission)
    }
    record.failCleanup()
    let report = { [weak self] in
      self?.retireFirstVideoFrame()
      _ = self?.bridge.reportUnifiedCaptureCleanupFailure(record)
    }
    if Thread.isMainThread { report() }
    else { DispatchQueue.main.async { report() } }
  }

  private func closeCaptureRecord(_ record: IOSCaptureCleanupRecord) {
    let close = { [self] in
      precondition(Thread.isMainThread)
      guard captureRecord === record,
            record.identity.root == ObjectIdentifier(self),
            record.identity.session == ObjectIdentifier(captureSession),
            record.identity.preview == ObjectIdentifier(previewView) else {
        failCaptureCleanup(record)
        return
      }
      retireFirstVideoFrame()
      frameAdmission.close()
      coordinator.invalidate()
      guard previewView.concealForCaptureClose(captureSession),
            record.mark(.mainConcealed, capture: record.identity) else {
        failCaptureCleanup(record)
        return
      }
      _ = captureLifecycle.close()
      let session = captureSession
      let output = metadataOutput
      sessionQueue.async { [self] in
        torchSwitch.close()
        output.setMetadataObjectsDelegate(nil, queue: nil)
        guard record.mark(.configurationSealed, capture: record.identity) else {
          failCaptureCleanup(record); return
        }
        if session.isRunning { session.stopRunning() }
        guard !session.isRunning,
              record.mark(.sessionStopped, capture: record.identity) else {
          failCaptureCleanup(record); return
        }
        metadataQueue.async { [self] in
          guard record.mark(.metadataSentinel, capture: record.identity) else {
            failCaptureCleanup(record); return
          }
          DispatchQueue.main.async { [self] in
            guard captureRecord === record,
                  previewView.detach(session),
                  record.mark(.previewDetachedOnMain, capture: record.identity) else {
              failCaptureCleanup(record); return
            }
            channelRetirement.retire { [self] in
              guard record.mark(.channelRetired, capture: record.identity) else {
                failCaptureCleanup(record); return
              }
              finishCaptureUseIfReady(record)
            }
          }
        }
      }
    }
    if Thread.isMainThread { close() } else { DispatchQueue.main.async(execute: close) }
  }

  private func finishCaptureUseIfReady(_ record: IOSCaptureCleanupRecord) {
    precondition(Thread.isMainThread)
    guard captureRecord === record, record.canCloseCaptureUse,
          let use = cameraUse else { return }
    cameraUse = nil
    guard use.closeAfterDrain() else {
      use.block(); use.close(); failCaptureCleanup(record); return
    }
    guard record.mark(.captureUseClosed, capture: record.identity) else {
      failCaptureCleanup(record); return
    }
  }

  private func releaseCaptureRoot(_ identity: IOSStableCaptureIdentity) -> Bool {
    precondition(Thread.isMainThread)
    guard let record = captureRecord, record.identity == identity,
          record.captureClosedAppDrained, record.renderedHiddenAcknowledged,
          previewView.releaseOpaqueHost() else { return false }
    metadataProxy = nil
    cameraAdmission = nil
    captureRecord = nil
    return true
  }

  private func invalidateAndStop() {
    dispatchPrecondition(condition: .onQueue(.main))
    coordinator.invalidate()
    stopCapture()
  }

  private func stopCapture(releaseAdmission: Bool = true, completion: (() -> Void)? = nil) {
    dispatchPrecondition(condition: .onQueue(.main))
    retireFirstVideoFrame()
    if let record = captureRecord, let admission = cameraAdmission {
      frameAdmission.close()
      if admission.purpose == .unified, !record.isClosing {
        _ = bridge.cancelUnifiedCapture(admission)
      } else if !record.isClosing {
        _ = bridge.cancelUnifiedSelectedCapture(admission)
        record.closeAndJoin(consumer: record.currentConsumer) { _ in }
      }
      record.closeAndJoin(consumer: record.currentConsumer) { result in
        if (try? result.get()) != nil { completion?() }
      }
      return
    }
    if unifiedCaptureOrigin {
      cameraUse?.block()
      coordinator.invalidate()
      return
    }
    frameAdmission.close()
    previewView.conceal()
    if let cameraAdmission { bridge.scanPreviewCameraClosing(cameraAdmission) }
    if releaseAdmission, let cameraAdmission { bridge.releaseCamera(cameraAdmission) }
    if captureLifecycle.close() {
      metadataOutput.setMetadataObjectsDelegate(nil, queue: nil)
    }
    let session = captureSession
    let use = cameraUse; cameraUse = nil
    let preview = previewView; let metadataQueue = metadataQueue
    let owner = bridge; let admission = cameraAdmission
    let torch = torchSwitch
    sessionQueue.async { torch.close() }
    IOSCameraShutdown.stop(on: sessionQueue, use: nil,
      isRunning: { session.isRunning }, stopRunning: session.stopRunning) {
        metadataQueue.async {
          DispatchQueue.main.async {
            guard preview.detach(session) else {
              use?.block(); use?.close()
              return
            }
            guard !session.isRunning else { use?.block(); use?.close(); return }
            use?.close()
            if let admission { owner.scanPreviewCameraDrained(admission) }
            completion?()
          }
        }
      }
  }

}
