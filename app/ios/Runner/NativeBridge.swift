import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit

final class IOSLifecycleGate {
  struct Ticket: Equatable {
    fileprivate let generation: UInt64
  }

  private let lock = NSLock()
  private var isActive = false
  private var generation: UInt64 = 0

  func didBecomeActive() {
    lock.lock()
    generation &+= 1
    isActive = true
    lock.unlock()
  }

  func didBecomeInactive() {
    lock.lock()
    generation &+= 1
    isActive = false
    lock.unlock()
  }

  func ticketIfActive() -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    return isActive ? Ticket(generation: generation) : nil
  }

  func isCurrent(_ ticket: Ticket) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return isActive && ticket.generation == generation
  }
}

/// Non-secret Flutter entry point into the process-wide Rust mobile session owner.
///
/// Payloads stay as bounded UTF-8 JSON bytes. This bridge deliberately exposes
/// no secret payload or generic signing/authorization operation.
final class NativeBridge {
  static let shared = NativeBridge()

  static let channelName = "com.chainapsis.seal/native"
  static let maximumPayloadBytes = 256 * 1024
  static let custodyAdmission = Notification.Name("com.chainapsis.seal.nativeCustodyAdmission")

  private let rustQueue = DispatchQueue(label: "com.chainapsis.seal.native-rust")
  private let lifecycleGate = IOSLifecycleGate()
  private let rustAdmission: IOSRustAdmission
  let vault: IOSVaultCoordinator
  private let recoveryAdmission = IOSRecoveryAdmission()
  private var recoveryPresenter: IOSRecoveryViewController?
  private var custodyUnavailable: Bool { vault.isBusy || vault.hasCleanupFault || recoveryAdmission.unavailable }
  private var channel: FlutterMethodChannel?
  private var recoveryPresentationSource: () -> UIViewController? = { nil }

  private init() {
    let admission = IOSRustAdmission()
    rustAdmission = admission
    vault = IOSVaultCoordinator(admission: admission)
  }

  func presentRecovery(mode: IOSRecoverySession.Mode, from presenter: UIViewController,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { completion(.failure(.inactive)); return }
    guard !vault.hasCleanupFault else { completion(.failure(.storage)); return }
    guard !vault.isBusy, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil, !presenter.isBeingDismissed, !presenter.isBeingPresented
    else { completion(.failure(.busy)); return }
    if let failure = recoveryAdmission.reserve() { completion(.failure(failure)); return }
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return IOSNativeOwner.reset()
    }
    guard cleared else {
      recoveryAdmission.finish(.failure(.storage)); completion(.failure(.storage)); return
    }
    let ownerTicket = rustAdmission.ticket()
    let native = IOSDirectRecoveryNative { [rustAdmission] in
      rustAdmission.dispatch(ownerTicket) { IOSNativeOwner.reset() } ?? false
    }
    weak var presented: IOSRecoveryViewController?
    let controller = IOSRecoveryViewController(mode: mode, native: native,
      committer: IOSRecoveryVaultCommitter(coordinator: vault),
      cleanupFailure: { [recoveryAdmission] in recoveryAdmission.latchFault() }) { [weak self] result in
        guard let self else { return }
        if self.recoveryPresenter === presented { self.recoveryPresenter = nil }
        self.recoveryAdmission.finish(result)
        completion(result)
      }
    presented = controller
    recoveryPresenter = controller
    presenter.present(controller, animated: false)
  }

  func submitScanFrame(
    handle: String,
    fragment: String,
    completion: @escaping (Data) -> Void
  ) {
    guard IOSQrFrameValidator.isValidHandle(handle),
          IOSQrFrameValidator.isValidFragment(fragment),
          let payload = Self.jsonData([
            "op": "scanframe",
            "handle": handle,
            "fragment": fragment,
          ]),
          payload.count <= Self.maximumPayloadBytes
    else {
      DispatchQueue.main.async {
        completion(IOSQrCameraResponse.error("camera_invalid_frame"))
      }
      return
    }
    guard !custodyUnavailable, let ticket = lifecycleGate.ticketIfActive() else {
      DispatchQueue.main.async {
        completion(IOSQrCameraResponse.error("camera_inactive"))
      }
      return
    }

    let admissionTicket = rustAdmission.ticket()
    rustQueue.async {
      let response: Data? = self.rustAdmission.dispatch(admissionTicket) {
        guard self.lifecycleGate.isCurrent(ticket), !self.custodyUnavailable else { return nil }
        return Self.callRust(payload)
      } ?? nil
      DispatchQueue.main.async {
        guard self.lifecycleGate.isCurrent(ticket),
              self.rustAdmission.isCurrent(admissionTicket) else {
          completion(IOSQrCameraResponse.error("camera_inactive"))
          return
        }
        guard let response,
              response.count <= IOSQrCameraResponse.maximumBytes,
              IOSQrCameraResponse.classify(response) != .invalid
        else {
          completion(IOSQrCameraResponse.error("camera_native"))
          return
        }
        completion(response)
      }
    }
  }

  func configure(messenger: FlutterBinaryMessenger, presenter: @escaping () -> UIViewController?) {
    recoveryPresentationSource = presenter
    let channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  func resetSensitiveState() {
    // Close the admission gate before waiting on the Rust queue. A nativeCall
    // already queued for the old generation will be rejected before dispatch.
    lifecycleGate.didBecomeInactive()
    recoveryPresenter?.close()
    // Invalidate protected retrieval before waiting on Rust. Authentication runs
    // on its own worker, so this queue never waits on a Keychain prompt.
    vault.didEnterBackground()
  }

  func willResignActive() {
    lifecycleGate.didBecomeInactive()
    recoveryPresenter?.close()
    // Only an expected protected Keychain read may survive temporary inactivity.
    // The privacy cover stays visible; actual background always resets everything.
    vault.willResignActive()
  }

  func didBecomeActive() {
    lifecycleGate.didBecomeActive()
    vault.didBecomeActive()
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "launchRecovery":
      guard let launch = IOSRecoveryLaunch.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid recovery launch.")); return
      }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.flutterError(code: "vault_inactive", message: "Recovery is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !recoveryAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Recovery cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable else {
        result(Self.flutterError(code: "vault_busy", message: "Recovery is unavailable now.")); return
      }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let inventory = IOSVaultInventory.inspect()
        DispatchQueue.main.async {
          guard self.lifecycleGate.isCurrent(ticket), self.rustAdmission.isCurrent(ownerTicket) else {
            result(Self.flutterError(code: "vault_inactive", message: "Recovery was interrupted.")); return
          }
          guard !self.vault.hasCleanupFault, !self.recoveryAdmission.hasFault else {
            result(Self.flutterError(code: "vault_storage", message: "Recovery cleanup was not confirmed.")); return
          }
          guard !self.custodyUnavailable else {
            result(Self.flutterError(code: "vault_busy", message: "Recovery is unavailable now.")); return
          }
          guard inventory == .empty else {
            result(Self.flutterError(code: "vault_not_empty", message: "Vault setup requires empty storage.")); return
          }
          guard let presenter = self.recoveryPresentationSource() else {
            result(Self.flutterError(code: "vault_inactive", message: "Recovery presentation is unavailable.")); return
          }
          self.presentRecovery(mode: launch.mode, from: presenter) { completion in
            if let value = IOSRecoveryLaunch.completed(completion) { result(value) }
            else {
              let failure: IOSVaultFailure
              switch completion { case .failure(let value): failure = value; case .success: failure = .native }
              let code = failure == .alreadyExists ? "already_exists" : String(describing: failure)
              result(Self.flutterError(code: "vault_\(code)", message: "Recovery did not complete."))
            }
          }
        }
      }
    case "vaultInventory":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Vault inventory takes no arguments.")); return
      }
      guard !custodyUnavailable, let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.flutterError(code: "vault_busy", message: "Vault inventory is unavailable now.")); return
      }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let inventory = IOSVaultInventory.inspect()
        DispatchQueue.main.async {
          guard self.lifecycleGate.isCurrent(ticket), self.rustAdmission.isCurrent(ownerTicket), !self.custodyUnavailable else {
            result(Self.flutterError(code: "vault_inactive", message: "Vault inventory was interrupted.")); return
          }
          result(inventory.wire)
        }
      }
    case "nativeCall":
      guard let payload = call.arguments as? FlutterStandardTypedData else {
        result(Self.flutterError(
          code: "invalid_argument",
          message: "nativeCall requires raw typed-data bytes."
        ))
        return
      }
      guard payload.data.count <= Self.maximumPayloadBytes else {
        result(Self.flutterError(
          code: "input_too_large",
          message: "nativeCall payload exceeds 256 KiB."
        ))
        return
      }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.inactiveFlutterError())
        return
      }
      if custodyUnavailable {
        let command = try? JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        if command?.count == 1, command?["op"] as? String == "reset" {
          recoveryPresenter?.close()
          vault.cancel { cleanup in
            guard self.lifecycleGate.isCurrent(ticket) else { result(Self.inactiveFlutterError()); return }
            guard case .success = cleanup, !self.recoveryAdmission.hasFault else {
              result(Self.flutterError(code: "native_failure", message: "Native custody cleanup could not be confirmed."))
              return
            }
            result(FlutterStandardTypedData(bytes: Data(#"{"ok":true}"#.utf8)))
          }
          return
        } else {
          result(Self.flutterError(code: "session_pending", message: "A native custody operation is pending."))
          return
        }
      }
      let admissionTicket = rustAdmission.ticket()
      rustQueue.async {
        let response: Data? = self.rustAdmission.dispatch(admissionTicket) {
          guard self.lifecycleGate.isCurrent(ticket), !self.custodyUnavailable else { return nil }
          return Self.callRust(payload.data)
        } ?? nil
        DispatchQueue.main.async {
          guard self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(admissionTicket) else {
            result(Self.inactiveFlutterError())
            return
          }
          guard let response else {
            result(Self.flutterError(
              code: "native_failure",
              message: "The native core returned no response."
            ))
            return
          }
          result(FlutterStandardTypedData(bytes: response))
        }
      }

    case "probeCapabilities":
      guard call.arguments == nil || call.arguments is NSNull else {
        result(Self.flutterError(
          code: "invalid_argument",
          message: "probeCapabilities takes no arguments."
        ))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let response = IOSCapabilityProbe.run()
        DispatchQueue.main.async { result(response.asDictionary) }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @discardableResult
  private static func callRust(_ input: Data) -> Data? {
    let output = input.withUnsafeBytes { bytes in
      seal_mobile_call(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
    }
    defer { seal_mobile_free(output) }
    guard output.len > 0,
          output.len <= Self.maximumPayloadBytes,
          let pointer = output.data else { return nil }
    return Data(bytes: pointer, count: output.len)
  }

  private static func jsonData(_ object: [String: Any]) -> Data? {
    guard JSONSerialization.isValidJSONObject(object) else { return nil }
    return try? JSONSerialization.data(withJSONObject: object)
  }

  private static func flutterError(code: String, message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  private static func inactiveFlutterError() -> FlutterError {
    flutterError(
      code: "app_inactive",
      message: "Native calls are unavailable while the app is inactive."
    )
  }
}

struct IOSCapabilityReport: Equatable {
  enum Status: String {
    case available
    case unsupported
    case unverified
  }

  let status: Status
  let details: [String]
  let profileStatus: Status
  let profileReason: String

  var asDictionary: [String: Any] {
    [
      "platform": "ios",
      "status": status.rawValue,
      "physicalValidation": false,
      "details": details,
      "profiles": [[
        "id": "ios-keychain-user-presence",
        "status": profileStatus.rawValue,
        "reason": profileReason,
      ]],
    ]
  }
}

enum IOSCapabilityClassifier {
  static func classify(
    isSimulator: Bool,
    policyAvailable: Bool,
    policyErrorCode: Int?,
    accessControlCreated: Bool,
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> IOSCapabilityReport {
    let probeSucceeded = policyAvailable
      && accessControlCreated
      && randomStatus == errSecSuccess
      && preflightCleanupStatus == errSecSuccess
      && addStatus == errSecSuccess
      && cleanupStatus == errSecSuccess

    let probeDetail: String
    if preflightCleanupStatus != errSecSuccess {
      probeDetail = "The runtime could not remove app-private state left by an earlier disposable probe."
    } else if randomStatus != errSecSuccess {
      probeDetail = "The synthetic-random-byte stage failed before a Keychain item was added."
    } else if addStatus == errSecSuccess && cleanupStatus != errSecSuccess {
      probeDetail = "The disposable probe used synthetic random bytes, but removal of its app-private Keychain item was not confirmed."
    } else if addStatus == errSecSuccess {
      probeDetail = "The disposable probe used synthetic random bytes and removed its app-private Keychain item."
    } else {
      probeDetail = "The disposable probe did not successfully add an app-private Keychain item."
    }

    if isSimulator {
      return IOSCapabilityReport(
        status: .unverified,
        details: [
          "Simulator results cannot validate device custody or user-presence authentication.",
          probeDetail,
        ],
        profileStatus: .unverified,
        profileReason: probeSucceeded
          ? "The simulator exposed the required APIs, but only a physical-device run can validate this profile."
          : "The simulator did not complete the disposable probe and cannot establish physical-device support."
      )
    }

    guard probeSucceeded else {
      let knownUnavailablePolicy = !policyAvailable
        && policyErrorCode == LAError.Code.passcodeNotSet.rawValue
      let failureStatus: IOSCapabilityReport.Status = knownUnavailablePolicy
        ? .unsupported
        : .unverified
      return IOSCapabilityReport(
        status: failureStatus,
        details: [
          probeDetail,
          "Capability checks do not read or retain a seed, vault, or signing request.",
        ],
        profileStatus: failureStatus,
        profileReason: failureReason(
          policyAvailable: policyAvailable,
          policyErrorCode: policyErrorCode,
          accessControlCreated: accessControlCreated,
          randomStatus: randomStatus,
          preflightCleanupStatus: preflightCleanupStatus,
          addStatus: addStatus,
          cleanupStatus: cleanupStatus
        )
      )
    }

    return IOSCapabilityReport(
      status: .available,
      details: [
        "This runtime exposed device-owner authentication and accepted a disposable device-only, user-presence Keychain item.",
        "API availability and item creation do not validate custody, prompt behavior, migration, backup, or update preservation.",
        "Physical G2 validation remains deferred.",
      ],
      profileStatus: .available,
      profileReason: "Required primitives are available at runtime; the custody and authentication profile remains physically unvalidated."
    )
  }

  private static func failureReason(
    policyAvailable: Bool,
    policyErrorCode: Int?,
    accessControlCreated: Bool,
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> String {
    if !policyAvailable {
      if policyErrorCode == LAError.Code.passcodeNotSet.rawValue {
        return "Device-owner authentication is unavailable because no device passcode is set."
      }
      return "The device-owner authentication policy could not be verified (LAError \(policyErrorCode.map(String.init) ?? "unknown"))."
    }
    if !accessControlCreated {
      return "The runtime could not create a user-presence access-control policy."
    }
    if randomStatus != errSecSuccess {
      return "The runtime could not generate synthetic probe bytes (OSStatus \(randomStatus))."
    }
    if preflightCleanupStatus != errSecSuccess {
      return "The runtime could not remove an item left by an earlier probe (OSStatus \(preflightCleanupStatus))."
    }
    if addStatus != errSecSuccess {
      return "The runtime rejected the disposable protected Keychain item (OSStatus \(addStatus))."
    }
    return "The runtime could not remove the disposable Keychain item (OSStatus \(cleanupStatus))."
  }
}

enum IOSCapabilityProbe {
  private static let service = "com.chainapsis.seal.capability-probe"
  private static let account = "synthetic-v1"
  private static let probeQueue = DispatchQueue(
    label: "com.chainapsis.seal.capability-probe"
  )

  static func run() -> IOSCapabilityReport {
    probeQueue.sync { runSerially() }
  }

  private static func runSerially() -> IOSCapabilityReport {
    let context = LAContext()
    defer { context.invalidate() }
    var policyError: NSError?
    let policyAvailable = context.canEvaluatePolicy(
      .deviceOwnerAuthentication,
      error: &policyError
    )

    var accessControlError: Unmanaged<CFError>?
    guard let accessControl = SecAccessControlCreateWithFlags(
      nil,
      kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      .userPresence,
      &accessControlError
    ) else {
      return IOSCapabilityClassifier.classify(
        isSimulator: isSimulator,
        policyAvailable: policyAvailable,
        policyErrorCode: policyError?.code,
        accessControlCreated: false,
        randomStatus: errSecSuccess,
        preflightCleanupStatus: errSecSuccess,
        addStatus: errSecParam,
        cleanupStatus: errSecSuccess
      )
    }

    let identity: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let preflightDeleteStatus = SecItemDelete(identity as CFDictionary)
    let preflightCleanupStatus = preflightDeleteStatus == errSecItemNotFound
      ? errSecSuccess
      : preflightDeleteStatus
    guard preflightCleanupStatus == errSecSuccess else {
      return IOSCapabilityClassifier.classify(
        isSimulator: isSimulator,
        policyAvailable: policyAvailable,
        policyErrorCode: policyError?.code,
        accessControlCreated: true,
        randomStatus: errSecSuccess,
        preflightCleanupStatus: preflightCleanupStatus,
        addStatus: errSecSuccess,
        cleanupStatus: errSecSuccess
      )
    }

    let synthetic = NSMutableData(length: 32)!
    defer {
      synthetic.mutableBytes.initializeMemory(
        as: UInt8.self,
        repeating: 0,
        count: synthetic.length
      )
    }
    let randomStatus = SecRandomCopyBytes(
      kSecRandomDefault,
      synthetic.length,
      synthetic.mutableBytes
    )
    guard randomStatus == errSecSuccess else {
      return IOSCapabilityClassifier.classify(
        isSimulator: isSimulator,
        policyAvailable: policyAvailable,
        policyErrorCode: policyError?.code,
        accessControlCreated: true,
        randomStatus: randomStatus,
        preflightCleanupStatus: errSecSuccess,
        addStatus: errSecSuccess,
        cleanupStatus: errSecSuccess
      )
    }

    var addQuery = identity
    addQuery[kSecAttrAccessControl] = accessControl
    addQuery[kSecValueData] = synthetic
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    let cleanupStatus = addStatus == errSecSuccess
      ? SecItemDelete(identity as CFDictionary)
      : errSecSuccess

    return IOSCapabilityClassifier.classify(
      isSimulator: isSimulator,
      policyAvailable: policyAvailable,
      policyErrorCode: policyError?.code,
      accessControlCreated: true,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: addStatus,
      cleanupStatus: cleanupStatus
    )
  }

  private static var isSimulator: Bool {
    #if targetEnvironment(simulator)
      return true
    #else
      return false
    #endif
  }
}
