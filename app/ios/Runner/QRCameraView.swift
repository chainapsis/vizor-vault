import AVFoundation
import Flutter
import Foundation
import UIKit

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

private final class IOSCameraActionOnce {
  private let lock = NSLock()
  private var done = false
  func run(_ body: @escaping () -> Void) {
    lock.lock()
    if done { lock.unlock(); return }
    done = true
    lock.unlock()
    if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
  }
}

/// One OS camera endpoint strongly retained by the process camera adapter until
/// Rust reaches RELEASED or clears the slot. It only performs AVFoundation,
/// preview, metadata, decoder, torch and channel effects; Rust owns every slot,
/// phase, pause/resume/fence/rebind/first-frame/close/release decision.
final class IOSQrCameraHost: NSObject, IOSRustCameraHost, AVCaptureMetadataOutputObjectsDelegate {
  #if DEBUG
  /// Simulator-only hardware stand-in; production state, actions, frames and Rust stay real.
  static var testSimulateHardware = false
  #endif
  private weak var bridge: NativeBridge?
  private weak var adapter: IOSRustCameraAdapter?
  let hostCameraId: UInt64
  private let ownerTicket: UInt64
  private let viewId: Int64
  private let unifiedCaptureOrigin: Bool
  private var handle: String
  private var metadataEpoch: UInt64
  private let previewView: IOSQrPreviewView
  private let channelRetirement: IOSQrCameraChannelRetirement
  private var channel: FlutterMethodChannel? { channelRetirement.channel }
  private let sessionQueue = DispatchQueue(label: "com.keplr.vizor.vault.qr-camera.session")
  private let metadataQueue = DispatchQueue(label: "com.keplr.vizor.vault.qr-camera.metadata")
  private let captureSession = AVCaptureSession()
  private let torchSwitch = IOSQrTorchSwitch()
  private var lastTorchState: [String: Bool]?
  private let metadataOutput = AVCaptureMetadataOutput()
  private let frameAdmission = IOSQrFrameAdmission()
  private let captureLifecycle = IOSQrCaptureLifecycle()
  private var cameraUse: IOSVaultStorageGate.Use?
  private var previewAttached = false
  private var observedFirstVideoFrame = false
  private var publishedFirstVideoFrame = false
  private var firstVideoFrameRetired = false
  private var streamingReported = false
  private var openedReported = false
  private var startRequested = false
  private var startupReported = false
  private let stateLock = NSLock()
  private var _configured = false
  private var _paused = false
  private var _fenced = false
  private var _ingressSuspended = false
  private var _closed = false
  private var starting = false
  private var disposing = false
  private var closingPhysical = false
  private var closeResult: Bool?
  private var closeWaiters: [(Bool) -> Void] = []
  #if DEBUG
  private var _testSessionRunning = false
  private var _testCloseAttempts = 0
  #endif

  private func sessionRunning() -> Bool {
    #if DEBUG
    if Self.testSimulateHardware { return lockedState { _testSessionRunning } }
    #endif
    return captureSession.isRunning
  }

  private func startCaptureSession() {
    #if DEBUG
    if Self.testSimulateHardware { lockedState { _testSessionRunning = true }; return }
    #endif
    captureSession.startRunning()
  }

  private func stopCaptureSession() {
    #if DEBUG
    if Self.testSimulateHardware { lockedState { _testSessionRunning = false }; return }
    #endif
    captureSession.stopRunning()
  }

  private lazy var coordinator: IOSQrFrameCoordinator = makeCoordinator()

  init(bridge: NativeBridge, adapter: IOSRustCameraAdapter, lease: IOSRustCameraLease,
       preview: IOSQrPreviewView, messenger: FlutterBinaryMessenger, use: IOSVaultStorageGate.Use) {
    self.bridge = bridge
    self.adapter = adapter
    self.hostCameraId = lease.cameraId
    self.ownerTicket = lease.ownerTicket
    self.viewId = lease.viewId
    self.unifiedCaptureOrigin = lease.purpose == VAULT_CAMERA_PURPOSE_UNIFIED
    self.metadataEpoch = lease.consumerEpoch
    self.handle = lease.handle
    self.previewView = preview
    self.channelRetirement = IOSQrCameraChannelRetirement(FlutterMethodChannel(
      name: "com.keplr.vizor.vault/qr-camera/\(lease.viewId)",
      binaryMessenger: messenger
    ))
    self.cameraUse = use
    super.init()
    preview.backgroundColor = IOSRecoveryStyle.role(0x232828, 0x232828)
    channel?.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  private func lockedState<T>(_ body: () -> T) -> T {
    stateLock.lock(); defer { stateLock.unlock() }; return body()
  }
  private var configured: Bool {
    get { lockedState { _configured } }
    set { lockedState { _configured = newValue } }
  }
  private var paused: Bool {
    get { lockedState { _paused } }
    set { lockedState { _paused = newValue } }
  }
  private var fenced: Bool {
    get { lockedState { _fenced } }
    set { lockedState { _fenced = newValue } }
  }
  private var ingressSuspended: Bool {
    get { lockedState { _ingressSuspended } }
    set { lockedState { _ingressSuspended = newValue } }
  }
  private var closed: Bool {
    get { lockedState { _closed } }
    set { lockedState { _closed = newValue } }
  }

  deinit {
    channelRetirement.retire()
    frameAdmission.close()
    captureLifecycle.close()
    metadataOutput.setMetadataObjectsDelegate(nil, queue: nil)
    let use = cameraUse
    use?.block()
    use?.close()
  }

  func attachPreview() -> Bool {
    precondition(Thread.isMainThread)
    previewAttached = previewView.attach(captureSession)
    guard previewAttached else { return false }
    previewView.observeFirstVideoFrame(session: captureSession) { [weak self] in
      self?.previewDidRender()
    }
    return true
  }

  private func once(_ completion: @escaping () -> Void) -> () -> Void {
    let state = IOSCameraActionOnce()
    return { state.run(completion) }
  }

  private func onMain(_ body: @escaping () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
  }

  private func makeCoordinator() -> IOSQrFrameCoordinator {
    IOSQrFrameCoordinator(
      submit: { [weak self] fragment, completion in
        guard let self else {
          completion(IOSQrCameraResponse.error("camera_invalid_handle"), 0); return
        }
        guard let bridge = self.bridge else {
          completion(IOSQrCameraResponse.error("camera_inactive"), 0); return
        }
        let epoch = self.adapter?.lease?.consumerEpoch ?? 0
        bridge.submitScanFrame(
          cameraId: self.hostCameraId, consumerEpoch: epoch, handle: self.handle, fragment: fragment
        ) { response, claim in
          completion(response, claim)
        }
      },
      submitBytes: { [weak self] fragmentBytes, completion in
        guard let self else {
          completion(IOSQrCameraResponse.error("camera_invalid_handle"), 0); return
        }
        guard let bridge = self.bridge else {
          completion(IOSQrCameraResponse.error("camera_inactive"), 0); return
        }
        let epoch = self.adapter?.lease?.consumerEpoch ?? 0
        bridge.submitScanFrameBytes(
          cameraId: self.hostCameraId,
          consumerEpoch: epoch,
          handle: self.handle,
          fragment: fragmentBytes
        ) { response, claim in
          completion(response, claim)
        }
      },
      deliver: { [weak self] claim, delivered in
        guard let self, let bridge = self.bridge else { return }
        bridge.finishScanFrame(cameraId: self.hostCameraId, claim: claim, delivered: delivered)
      },
      emit: { [weak self] response, delivered in
        guard let self else { delivered(); return }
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
      stop: { [weak self] in
        guard let self, let adapter = self.adapter else { return }
        adapter.failCamera(cameraId: self.hostCameraId)
      },
      stopAddress: { [weak self] stopped in
        guard let self, let adapter = self.adapter else { stopped(); return }
        adapter.whenCaptureClosed(cameraId: self.hostCameraId) { ok in
          if ok { stopped() } else { self.coordinator.invalidate() }
        }
      },
      stopSharedSpend: { [weak self] stopped in
        guard let self, let adapter = self.adapter else { stopped(); return }
        adapter.closeAfterTerminalFrame { ok in
          if ok { stopped() } else { self.coordinator.invalidate() }
        }
      },
      stopUnified: { [weak self] stopped in
        guard let self, let bridge = self.bridge else { stopped(); return }
        let ticket = self.ownerTicket
        bridge.unifiedScans.awaitCameraStop(ownerTicket: ticket) { ok in
          if ok { stopped() } else { self.coordinator.invalidate() }
        }
      }
    )
  }

  // MARK: - Snapshot actions

  func executeCameraAction(_ action: UInt32, snapshot: VaultCameraSnapshot,
                           selectedHandle: String?, completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    switch action {
    case VAULT_CAMERA_ACTION_RUN:
      performRun(completion: completion)
    case VAULT_CAMERA_ACTION_PAUSE:
      performPause(completion: completion)
    case VAULT_CAMERA_ACTION_RESUME:
      performResume(completion: completion)
    case VAULT_CAMERA_ACTION_FENCE:
      performFence(completion: completion)
    case VAULT_CAMERA_ACTION_REBIND:
      performRebind(selectedHandle, completion: completion)
    case VAULT_CAMERA_ACTION_FIRST_FRAME:
      publishFirstVideoFrameIfCurrent()
      completion()
    case VAULT_CAMERA_ACTION_TORCH:
      reconcileTorch(completion: completion)
    case VAULT_CAMERA_ACTION_RELEASE_HOST:
      releaseHostAction(completion: completion)
    default:
      completion()
    }
  }

  private func performRun(completion: @escaping () -> Void) {
    let finish = once(completion)
    guard !closed, !captureLifecycle.isClosed() else { finish(); return }
    if paused {
      paused = false
      if !captureLifecycle.resume() { finish(); return }
    }
    if configured {
      if sessionRunning() { finish(); return }
      startConfiguredSession(completion: completion)
      return
    }
    if starting { finish(); return }
    starting = true
    #if DEBUG
    if Self.testSimulateHardware {
      configured = true
      captureLifecycle.start(
        startRunning: { [weak self] in self?.startCaptureSession() },
        isRunning: { [weak self] in self?.sessionRunning() ?? false },
        stopRunning: { [weak self] in self?.stopCaptureSession() }
      )
      startCaptureSession()
      let running = sessionRunning()
      starting = false
      if !closed, !captureLifecycle.isClosed() {
        if running {
          if !openedReported {
            openedReported = true
            adapter?.hostDidOpen(cameraId: hostCameraId)
          }
        } else {
          reportStartupFailure("camera_unavailable", cleanupFault: false)
        }
      }
      finish()
      return
    }
    #endif
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
      starting = false
      reportStartupFailure("camera_permission", cleanupFault: false)
      finish()
      return
    }
    sessionQueue.async { [weak self] in
      guard let self else { DispatchQueue.main.async(execute: finish); return }
      if self.captureLifecycle.isClosed() {
        DispatchQueue.main.async { self.starting = false; finish() }
        return
      }
      guard let device = AVCaptureDevice.default(
        .builtInWideAngleCamera, for: .video, position: .back
      ), let input = try? AVCaptureDeviceInput(device: device) else {
        DispatchQueue.main.async {
          self.starting = false
          self.reportStartupFailure("camera_unavailable", cleanupFault: false)
          finish()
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
        if !configurationCommitted { self.captureSession.commitConfiguration() }
      }
      guard self.captureSession.canSetSessionPreset(.hd1280x720),
            self.captureSession.canAddInput(input),
            self.captureSession.canAddOutput(self.metadataOutput) else {
        DispatchQueue.main.async {
          self.starting = false
          self.reportStartupFailure("camera_unavailable", cleanupFault: false)
          finish()
        }
        return
      }
      self.captureSession.sessionPreset = .hd1280x720
      self.captureSession.addInput(input)
      self.captureSession.addOutput(self.metadataOutput)
      guard self.metadataOutput.availableMetadataObjectTypes.contains(.qr) else {
        DispatchQueue.main.async {
          self.starting = false
          self.reportStartupFailure("camera_unavailable", cleanupFault: false)
          finish()
        }
        return
      }
      self.metadataOutput.setMetadataObjectsDelegate(self, queue: self.metadataQueue)
      self.metadataOutput.metadataObjectTypes = [.qr]
      self.captureSession.commitConfiguration()
      configurationCommitted = true
      DispatchQueue.main.async { self.configured = true }
      self.captureLifecycle.start(
        startRunning: { [weak self] in self?.startCaptureSession() },
        isRunning: { [weak self] in self?.sessionRunning() ?? false },
        stopRunning: { [weak self] in self?.stopCaptureSession() }
      )
      if self.captureLifecycle.isClosed() {
        DispatchQueue.main.async { self.starting = false; finish() }
        return
      }
      let running = self.sessionRunning()
      DispatchQueue.main.async {
        self.starting = false
        if !self.closed, !self.captureLifecycle.isClosed() {
          if running {
            if !self.openedReported {
              self.openedReported = true
              self.adapter?.hostDidOpen(cameraId: self.hostCameraId)
            }
          } else {
            self.reportStartupFailure("camera_unavailable", cleanupFault: false)
          }
        }
        finish()
      }
    }
  }

  private func startConfiguredSession(completion: @escaping () -> Void) {
    let finish = once(completion)
    precondition(Thread.isMainThread)
    guard !starting, !closed, !captureLifecycle.isClosed() else { finish(); return }
    starting = true
    let session = captureSession
    let output = metadataOutput
    let queue = metadataQueue
    sessionQueue.async { [weak self] in
      guard let self else { DispatchQueue.main.async(execute: finish); return }
      if self.captureLifecycle.isClosed() {
        DispatchQueue.main.async { self.starting = false; finish() }
        return
      }
      if !self.paused && !self.fenced {
        output.setMetadataObjectsDelegate(self, queue: queue)
      }
      if !self.sessionRunning() { self.startCaptureSession() }
      if self.captureLifecycle.isClosed(), self.sessionRunning() { self.stopCaptureSession() }
      let running = self.sessionRunning() && !self.captureLifecycle.isClosed()
      DispatchQueue.main.async {
        self.starting = false
        if !self.closed, !self.captureLifecycle.isClosed() {
          if running {
            if !self.openedReported {
              self.openedReported = true
              self.adapter?.hostDidOpen(cameraId: self.hostCameraId)
            }
          } else {
            self.reportStartupFailure("camera_unavailable", cleanupFault: false)
          }
        }
        finish()
      }
    }
  }

  private func performPause(completion: @escaping () -> Void) {
    let finish = once(completion)
    precondition(Thread.isMainThread)
    guard !closed, !captureLifecycle.isClosed(), !paused else { finish(); return }
    guard captureLifecycle.pause() else { finish(); return }
    paused = true
    lastTorchState = nil
    metadataOutput.setMetadataObjectsDelegate(nil, queue: nil)
    let session = captureSession
    sessionQueue.async { [weak self] in
      guard let self else { DispatchQueue.main.async(execute: finish); return }
      self.torchSwitch.turnOff()
      if self.sessionRunning() { self.stopCaptureSession() }
      DispatchQueue.main.async(execute: finish)
    }
  }

  private func performResume(completion: @escaping () -> Void) {
    let finish = once(completion)
    precondition(Thread.isMainThread)
    guard !closed, !captureLifecycle.isClosed(), paused else { finish(); return }
    guard captureLifecycle.resume() else { finish(); return }
    paused = false
    let output = metadataOutput
    let queue = metadataQueue
    let session = captureSession
    DispatchQueue.main.async { [weak self] in
      guard let self else { finish(); return }
      guard !self.closed, !self.captureLifecycle.isClosed(),
            !self.paused, !self.ingressSuspended else { finish(); return }
      guard self.coordinator.resumeTransferred() else {
        self.adapter?.failCamera(cameraId: self.hostCameraId)
        finish()
        return
      }
      self.sessionQueue.async { [weak self] in
        guard let self else { DispatchQueue.main.async(execute: finish); return }
        guard !self.closed, !self.captureLifecycle.isClosed(),
              !self.paused, !self.ingressSuspended else {
          DispatchQueue.main.async(execute: finish); return
        }
        output.setMetadataObjectsDelegate(self, queue: queue)
        if !self.sessionRunning() { self.startCaptureSession() }
        if self.captureLifecycle.isClosed(), self.sessionRunning() { self.stopCaptureSession() }
        DispatchQueue.main.async {
          if !self.closed {
            self.reportFirstFrameIfReady()
            self.publishFirstVideoFrameIfCurrent()
            self.refreshTorchState()
          }
          finish()
        }
      }
    }
  }

  private func performFence(completion: @escaping () -> Void) {
    let finish = once(completion)
    precondition(Thread.isMainThread)
    guard !closed, !captureLifecycle.isClosed() else {
      adapter?.hostDidFence(cameraId: hostCameraId, false); finish(); return
    }
    fenced = true
    ingressSuspended = true
    let output = metadataOutput
    let queue = metadataQueue
    sessionQueue.async { [weak self] in
      output.setMetadataObjectsDelegate(nil, queue: nil)
      queue.async {
        DispatchQueue.main.async {
          guard let self else { finish(); return }
          guard !self.closed, !self.captureLifecycle.isClosed() else {
            self.adapter?.hostDidFence(cameraId: self.hostCameraId, false)
            finish()
            return
          }
          self.adapter?.hostDidFence(cameraId: self.hostCameraId, true)
          finish()
        }
      }
    }
  }

  private func performRebind(_ selectedHandle: String?, completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard !closed, !captureLifecycle.isClosed() else {
      adapter?.hostDidRebind(cameraId: hostCameraId, false)
      completion()
      return
    }
    if let selectedHandle { handle = selectedHandle }
    // Rebind keeps ingress closed until Rust processes UNIFIED_SELECTION_SEEN.
    fenced = true
    ingressSuspended = true
    adapter?.hostDidRebind(cameraId: hostCameraId, true)
    completion()
  }

  func cameraIngressOpened() {
    precondition(Thread.isMainThread)
    guard !closed, !captureLifecycle.isClosed() else { return }
    lockedState { metadataEpoch = adapter?.lease?.consumerEpoch ?? 0 }
    ingressSuspended = false
    fenced = false
    guard !paused else { return }
    guard coordinator.resumeTransferred() else {
      adapter?.failCamera(cameraId: hostCameraId); return
    }
    let output = metadataOutput
    let queue = metadataQueue
    let session = captureSession
    sessionQueue.async { [weak self] in
      guard let self, !self.closed, !self.captureLifecycle.isClosed(),
            !self.paused, !self.ingressSuspended else { return }
      output.setMetadataObjectsDelegate(self, queue: queue)
      if !self.sessionRunning() && self.configured { self.startCaptureSession() }
    }
  }

  private func releaseHostAction(completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    let ok = releaseCameraHost()
    adapter?.hostDidRelease(cameraId: hostCameraId, ok: ok)
    completion()
  }

  func releaseCameraHost() -> Bool {
    precondition(Thread.isMainThread)
    guard closed else { return false }
    return previewView.releaseOpaqueHost()
  }

  func previewDidRender() {
    onMain { [weak self] in
      guard let self, !self.closed, !self.captureLifecycle.isClosed() else { return }
      // The first rendered frame stays observed while paused or fenced; the
      // later RESUME/FIRST_FRAME retry publishes it instead of dropping it.
      self.observedFirstVideoFrame = true
      self.reportFirstFrameIfReady()
      // A preview that begins rendering after the resume turn still publishes
      // its first frame instead of leaving Dart's cover in place.
      self.publishFirstVideoFrameIfCurrent()
    }
  }

  private func reportFirstFrameIfReady() {
    precondition(Thread.isMainThread)
    guard observedFirstVideoFrame, !streamingReported, !paused, !fenced,
          !closed, !captureLifecycle.isClosed() else { return }
    streamingReported = true
    adapter?.hostDidStream(cameraId: hostCameraId)
  }

  private func publishFirstVideoFrameIfCurrent() {
    precondition(Thread.isMainThread)
    guard observedFirstVideoFrame, !publishedFirstVideoFrame, !firstVideoFrameRetired,
          !closed, !captureLifecycle.isClosed(), !paused, !fenced,
          let bridge, bridge.isCameraPresentationCurrent(cameraId: hostCameraId, handle: handle),
          previewView.isRendering(session: captureSession), let channel else { return }
    publishedFirstVideoFrame = true
    previewView.stopObservingFirstVideoFrame()
    channel.invokeMethod("firstVideoFrame", arguments: ["version": 1, "viewId": viewId])
    refreshTorchState()
  }

  private func reconcileTorch(completion: @escaping () -> Void) {
    let finish = once(completion)
    precondition(Thread.isMainThread)
    if paused || fenced || closed || captureLifecycle.isClosed() {
      lastTorchState = nil
      sessionQueue.async { [weak self] in
        self?.torchSwitch.turnOff()
        DispatchQueue.main.async(execute: finish)
      }
    } else {
      refreshTorchState()
      finish()
    }
  }

  private func canUseTorch() -> Bool {
    precondition(Thread.isMainThread)
    guard publishedFirstVideoFrame, !firstVideoFrameRetired, !closed,
          !captureLifecycle.isClosed(), !paused, !fenced,
          let bridge, bridge.isCameraPresentationCurrent(cameraId: hostCameraId, handle: handle)
    else { return false }
    return true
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
    sessionQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async { result(FlutterError(code: "camera_inactive", message: nil, details: nil)) }
        return
      }
      let replyError: FlutterError?
      do {
        try self.torchSwitch.setEnabled(value.boolValue, current: {
          self.captureLifecycle.canReceive() && !self.closed && !self.fenced && !self.paused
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
    if lastTorchState != nil {
      lastTorchState = nil
      channel?.invokeMethod("torchState", arguments: ["version": 1, "viewId": viewId,
        "available": false, "enabled": false])
    }
    firstVideoFrameRetired = true
    previewView.stopObservingFirstVideoFrame()
  }

  // MARK: - Decoder

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    guard let code = metadataObjects.first(where: {
      ($0 as? AVMetadataMachineReadableCodeObject)?.type == .qr
    }) as? AVMetadataMachineReadableCodeObject else { return }
    // Prefer lossless ISO 18004 Byte-mode extraction for Mode B binary QRFrames.
    if let descriptor = code.descriptor as? CIQRCodeDescriptor,
       let rawBytes = ISO18004BinaryQRParser.extractRawBytes(from: descriptor),
       ISO18004BinaryQRParser.isBinaryQRFramePrefix(rawBytes) {
      admitMetadataBytes(rawBytes)
      return
    }
    guard let fragment = code.stringValue else { return }
    admitMetadataFragment(fragment)
  }

  private func admitMetadataBytes(_ rawBytes: Data) {
    guard !closed, !fenced, !paused, captureLifecycle.canReceive(),
          frameAdmission.acquire() else { return }
    let admission = frameAdmission
    let epoch = lockedState { metadataEpoch }
    let duplicate = rawBytes.withUnsafeBytes { buffer -> Bool in
      guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return false }
      return vault_camera_frame_duplicate(hostCameraId, epoch, base, buffer.count) == 1
    }
    if duplicate { admission.release(); return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { admission.release(); return }
      guard !self.closed, !self.fenced, !self.paused, self.captureLifecycle.canReceive(),
            self.adapter?.lease?.consumerEpoch == epoch else {
        admission.release(); return
      }
      self.coordinator.receiveBytes(rawBytes, release: { admission.release() })
    }
  }

  private func admitMetadataFragment(_ fragment: String) {
    guard !closed, !fenced, !paused, captureLifecycle.canReceive(),
          frameAdmission.acquire() else { return }
    let admission = frameAdmission
    // Only Rust may discard a duplicate. Borrow contiguous UTF-8 without
    // retaining a second copy of the QR or a platform duplicate history.
    let epoch = lockedState { metadataEpoch }
    let duplicate = fragment.utf8.withContiguousStorageIfAvailable {
      vault_camera_frame_duplicate(hostCameraId, epoch, $0.baseAddress, $0.count) == 1
    }
    if duplicate == true { admission.release(); return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { admission.release(); return }
      guard !self.closed, !self.fenced, !self.paused, self.captureLifecycle.canReceive(),
            self.adapter?.lease?.consumerEpoch == epoch else {
        admission.release(); return
      }
      self.coordinator.receive(fragment, release: { admission.release() })
    }
  }

  #if DEBUG
  /// Test entry at the metadata output: same flag checks and same coordinator path.
  func testInjectMetadataFragment(_ fragment: String) {
    precondition(Thread.isMainThread)
    admitMetadataFragment(fragment)
  }
  #endif

  // MARK: - Channel

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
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
      result(FlutterError(code: "invalid_argument",
        message: "\(call.method) takes no arguments.", details: nil))
      return
    }
    if call.method == "stop" {
      result(nil)
      disposeCameraView()
      return
    }
    guard !startRequested else { result(nil); return }
    startRequested = true
    result(nil)
    guard let adapter else {
      reportStartupFailure("camera_invalid_handle", cleanupFault: false); return
    }
    let status = adapter.requestStart(cameraId: hostCameraId)
    if status != 0 && status != VaultStatusCode.viewingStale {
      reportStartupFailure("camera_inactive", cleanupFault: false)
    }
  }

  private func disposeCameraView() {
    precondition(Thread.isMainThread)
    guard !disposing else { return }
    disposing = true
    adapter?.hostDisposed(cameraId: hostCameraId)
  }

  func cameraHostDisposed() {
    // The adapter retains this endpoint strongly until Rust reaches RELEASED or
    // clears the slot; disposal only reports the view-gone fact.
  }

  func cameraRefused(cameraId: UInt64, refusal: UInt32) {
    precondition(Thread.isMainThread)
    guard hostCameraId == cameraId else { return }
    coordinator.invalidate()
    if !startupReported {
      startupReported = true
      channel?.invokeMethod(
        "result",
        arguments: FlutterStandardTypedData(bytes: IOSQrCameraResponse.error(
          refusal == 5 ? "camera_timeout" : "camera_unavailable"))
      )
    }
    bridge?.cameraRefused(ownerTicket: ownerTicket, refusal: refusal)
  }

  func reportStartupFailure(_ code: String, cleanupFault: Bool) {
    precondition(Thread.isMainThread)
    guard !startupReported, !closed else { return }
    startupReported = true
    coordinator.invalidate()
    channel?.invokeMethod(
      "result",
      arguments: FlutterStandardTypedData(bytes: IOSQrCameraResponse.error(code))
    )
    adapter?.failCamera(cameraId: hostCameraId, cleanupFault: cleanupFault)
  }

  // MARK: - Physical close

  func closeCameraPhysically(completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    if closed || closeResult == true { completion(true); return }
    closeWaiters.append(completion)
    if closingPhysical { return }
    closingPhysical = true
    #if DEBUG
    lockedState { _testCloseAttempts += 1 }
    #endif
    retireFirstVideoFrame()
    frameAdmission.close()
    var concealed = true
    if previewAttached {
      if unifiedCaptureOrigin {
        concealed = previewView.concealForCaptureClose(captureSession)
      } else {
        previewView.conceal()
      }
    }
    _ = captureLifecycle.close()
    let session = captureSession
    let output = metadataOutput
    let preview = previewView
    let queue = metadataQueue
    sessionQueue.async { [weak self] in
      guard let self else { return }
      self.torchSwitch.close()
      output.setMetadataObjectsDelegate(nil, queue: nil)
      if self.sessionRunning() { self.stopCaptureSession() }
      let stopped = !self.sessionRunning()
      queue.async {
        DispatchQueue.main.async {
          var ok = stopped && concealed
          if self.previewAttached {
            if !preview.detach(session) { ok = false }
          }
          if ok {
            // Deliver the terminal response before retiring the view channel:
            // address/shared-spend acceptance waits for this exact physical close.
            self.finishPhysicalClose(true)
            self.coordinator.invalidate()
            self.channelRetirement.retire()
          } else {
            self.finishPhysicalClose(false)
            self.coordinator.invalidate()
          }
        }
      }
    }
  }

  #if DEBUG
  var testCloseAttemptCount: Int { lockedState { _testCloseAttempts } }
  var testSessionRunning: Bool { sessionRunning() }
  var testPreviewHidden: Bool { previewView.testPreviewHidden }
  #endif

  private func finishPhysicalClose(_ success: Bool) {
    precondition(Thread.isMainThread)
    guard closeResult != true else { return }
    var ok = success
    if ok, let use = cameraUse {
      cameraUse = nil
      if !use.closeAfterDrain() {
        use.block(); use.close(); ok = false
      }
    }
    if !ok { cameraUse?.block() }
    if ok {
      closeResult = true
      closed = true
      adapter?.reportHiddenOnce(cameraId: hostCameraId)
    } else {
      // A failed close is never cached: a later attempt must stop the session.
      closeResult = nil
    }
    closingPhysical = false
    let waiters = closeWaiters
    closeWaiters.removeAll()
    waiters.forEach { $0(ok) }
  }
}

final class IOSQrCameraPlatformView: NSObject, FlutterPlatformView {
  private let previewView: IOSQrPreviewView
  private let cameraId: UInt64?
  private weak var bridge: NativeBridge?
  private var fallbackRetirement: IOSQrCameraChannelRetirement?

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
    previewView = preview
    self.bridge = bridge
    fallbackRetirement = nil
    if let dictionary = arguments as? [String: Any], Set(dictionary.keys) == ["handle"],
       let candidate = dictionary["handle"] as? String,
       IOSQrFrameValidator.isValidHandle(candidate),
       let lease = bridge.cameraAdapter.reserve(
         bridge: bridge, viewId: viewId, handle: candidate, preview: preview, messenger: messenger)
    {
      cameraId = lease.cameraId
    } else {
      cameraId = nil
    }
    super.init()
    guard cameraId == nil else { return }
    let retirement = IOSQrCameraChannelRetirement(FlutterMethodChannel(
      name: "com.keplr.vizor.vault/qr-camera/\(viewId)", binaryMessenger: messenger))
    retirement.channel?.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      if call.method == "start" {
        result(nil)
        DispatchQueue.main.async {
          let data = IOSQrCameraResponse.error("camera_invalid_handle")
          self.fallbackRetirement?.channel?.invokeMethod(
            "result", arguments: FlutterStandardTypedData(bytes: data))
        }
        return
      }
      if call.method == "stop" { result(nil); return }
      if call.method == "setTorch" {
        result(FlutterError(code: "camera_inactive", message: nil, details: nil)); return
      }
      result(FlutterMethodNotImplemented)
    }
    fallbackRetirement = retirement
  }

  deinit {
    fallbackRetirement?.retire()
    guard let cameraId, let adapter = bridge?.cameraAdapter else { return }
    if Thread.isMainThread { adapter.hostDisposed(cameraId: cameraId) }
    else { DispatchQueue.main.async { adapter.hostDisposed(cameraId: cameraId) } }
  }

  func view() -> UIView { previewView }
}
