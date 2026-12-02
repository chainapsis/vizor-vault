import AVFAudio
import CoreHaptics
import CoreMotion
import Flutter
import UIKit

enum IOSHomePresentationRequest {
  static func isValid(_ arguments: Any?) -> Bool {
    guard let map = arguments as? [String: Any], Set(map.keys) == ["version"],
          let version = map["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(version), version.int64Value == 1 else { return false }
    return true
  }
}

/// Device gyro axes match the Home camera only in portrait.
struct IOSHomeMotionProjection {
  private var suppressed = false

  mutating func event(x: Double, y: Double, z: Double, timestamp: Double,
                      orientation: UIInterfaceOrientation?) -> [String: Any]? {
    guard orientation == .portrait else {
      guard !suppressed else { return nil }
      suppressed = true
      return ["version": 1, "reset": true]
    }
    suppressed = false
    return ["version": 1, "x": x, "y": y, "z": z, "timestamp": timestamp]
  }
}

/// Install-wide, non-secret presentation state, independent of vault storage.
final class IOSHomeConnectBannerPreferences {
  static let key = "vault_ui_connect_banner_seen"
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func read() throws -> Bool {
    guard let value = defaults.object(forKey: Self.key) else { return false }
    guard let number = value as? NSNumber,
          CFGetTypeID(number) == CFBooleanGetTypeID() else { throw Failure.unavailable }
    return number.boolValue
  }

  func consume() throws -> Bool {
    // Synchronize even for an idempotent retry: a previous failed flush may
    // already have changed this process's in-memory value.
    defaults.set(true, forKey: Self.key)
    guard defaults.synchronize(), try read() else { throw Failure.unavailable }
    return true
  }

  private enum Failure: Error { case unavailable }
}

/// Cosmetic Home effects only. This service has no wallet or custody access.
final class HomePresentationEffects: NSObject, FlutterPlugin, FlutterStreamHandler {
  static let methodChannelName = "com.keplr.vizor.vault/home_presentation"
  static let motionChannelName = "com.keplr.vizor.vault/home_motion"
  private static let soundAsset = "assets/home3d/sounds/unlock1.wav"

  private let motion = CMMotionManager()
  private let motionQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "com.keplr.vizor.vault.home_motion"
    queue.maxConcurrentOperationCount = 1
    return queue
  }()
  private let banner = IOSHomeConnectBannerPreferences()
  private var motionChannel: FlutterEventChannel?
  private var sink: FlutterEventSink?
  private weak var registrar: FlutterPluginRegistrar?
  private var motionProjection = IOSHomeMotionProjection()
  private var generation: UInt64 = 0
  private var sound: AVAudioPlayer?
  private var hapticEngine: CHHapticEngine?
  private var observers: [NSObjectProtocol] = []
  private var disposed = false
  private var lifecycleActive = UIApplication.shared.applicationState == .active

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = HomePresentationEffects()
    instance.registrar = registrar
    let methods = FlutterMethodChannel(name: methodChannelName, binaryMessenger: registrar.messenger())
    let events = FlutterEventChannel(name: motionChannelName, binaryMessenger: registrar.messenger())
    instance.motionChannel = events
    events.setStreamHandler(instance)
    registrar.addMethodCallDelegate(instance, channel: methods)
    registrar.publish(instance)
    instance.observeLifecycle()
  }

  private var active: Bool {
    lifecycleActive && UIApplication.shared.applicationState == .active && !disposed
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard ["prepare", "sound", "stop", "bannerRead", "bannerConsume", "knock", "unlock"].contains(call.method) else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard IOSHomePresentationRequest.isValid(call.arguments) else {
      result(FlutterError(code: "invalid_argument", message: "Invalid Home presentation request.", details: nil))
      return
    }
    guard !disposed else { result(unavailable()); return }
    switch call.method {
    case "bannerRead", "bannerConsume":
      do {
        let consumed = try call.method == "bannerConsume" ? banner.consume() : banner.read()
        result(["version": 1, "consumed": consumed])
      } catch { result(unavailable()) }
    case "stop":
      stop()
      result(["version": 1])
    case "prepare":
      guard active else { result(unavailable()); return }
      prepareSound()
      result(["version": 1, "gyroscope": motion.isGyroAvailable])
    case "sound":
      guard active, let sound else { result(unavailable()); return }
      do {
        try AVAudioSession.sharedInstance().setCategory(.ambient)
        sound.currentTime = 0
        result(sound.play() ? ["version": 1] : unavailable())
      } catch { result(unavailable()) }
    case "knock", "unlock":
      guard active else { result(unavailable()); return }
      playHaptic(unlock: call.method == "unlock")
      result(["version": 1])
    default: result(FlutterMethodNotImplemented)
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    guard IOSHomePresentationRequest.isValid(arguments) else {
      return FlutterError(code: "invalid_argument", message: "Invalid Home motion request.", details: nil)
    }
    stopMotion()
    guard active, motion.isGyroAvailable else { return unavailable() }
    sink = events
    let ticket = generation
    motion.gyroUpdateInterval = 0.02
    motion.startGyroUpdates(to: motionQueue) { [weak self] data, error in
      let sample = data.map { ($0.rotationRate.x, $0.rotationRate.y, $0.rotationRate.z, $0.timestamp) }
      let failed = error != nil
      DispatchQueue.main.async { [weak self] in
        guard let self, self.generation == ticket, self.active, let sink = self.sink else { return }
        guard !failed, let sample,
              sample.0.isFinite, sample.1.isFinite, sample.2.isFinite, sample.3.isFinite else {
          self.stopMotion()
          sink(self.unavailable())
          return
        }
        // Registration can precede view attachment. Resolve the exact current
        // Flutter owner on main without retaining a controller or choosing a scene.
        let orientation = self.registrar?.viewController?.viewIfLoaded?.window?.windowScene?.interfaceOrientation
        if let event = self.motionProjection.event(x: sample.0, y: sample.1, z: sample.2,
                                                  timestamp: sample.3, orientation: orientation) {
          sink(event)
        }
      }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    // Always retire first, including a malformed cancel request.
    stopMotion()
    return IOSHomePresentationRequest.isValid(arguments) ? nil :
      FlutterError(code: "invalid_argument", message: "Invalid Home motion request.", details: nil)
  }

  private func stopMotion() {
    generation &+= 1
    sink = nil
    motionProjection = IOSHomeMotionProjection()
    motion.stopGyroUpdates()
  }

  private func stop() {
    stopMotion()
    sound?.stop()
    sound?.currentTime = 0
    hapticEngine?.stop(completionHandler: nil)
    hapticEngine = nil
  }

  private func prepareSound() {
    guard sound == nil else { _ = sound?.prepareToPlay(); return }
    let key = FlutterDartProject.lookupKey(forAsset: Self.soundAsset)
    guard let path = Bundle.main.path(forResource: key, ofType: nil) else { return }
    do {
      try AVAudioSession.sharedInstance().setCategory(.ambient)
      let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
      guard player.prepareToPlay() else { return }
      sound = player
    } catch { sound = nil }
  }

  private func observeLifecycle() {
    for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                 UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in
        self?.lifecycleActive = false
        self?.stop()
      })
    }
    for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in self?.lifecycleActive = true
      })
    }
  }

  private func playHaptic(unlock: Bool) {
    guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
      UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1)
      return
    }
    do {
      if hapticEngine == nil {
        let engine = try CHHapticEngine()
        engine.isAutoShutdownEnabled = true
        hapticEngine = engine
      }
      guard let engine = hapticEngine else { return }
      try engine.start()
      let events = unlock ? [
        transient(at: 0, sharpness: 0.6),
        CHHapticEvent(eventType: .hapticContinuous, parameters: [
          CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
          CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.2),
        ], relativeTime: 0, duration: 0.14),
        transient(at: 0.09, sharpness: 1),
      ] : [transient(at: 0, sharpness: 0.85)]
      let pattern = try CHHapticPattern(events: events, parameters: [])
      try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
    } catch {
      hapticEngine = nil
      UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1)
    }
  }

  private func transient(at time: TimeInterval, sharpness: Float) -> CHHapticEvent {
    CHHapticEvent(eventType: .hapticTransient, parameters: [
      CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
      CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
    ], relativeTime: time)
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    disposed = true
    stop()
    motionChannel?.setStreamHandler(nil)
    motionChannel = nil
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers.removeAll()
  }

  private func unavailable() -> FlutterError {
    FlutterError(code: "home_presentation_unavailable", message: "Home presentation is unavailable.", details: nil)
  }
}
