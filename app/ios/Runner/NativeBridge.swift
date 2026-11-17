import AVFoundation
import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit

/// Configuration advice only. No credential prompt or custody grant is created.
enum IOSScreenLockAdvice {
  static func response(available: Bool, error: NSError?) -> [String: Any] {
    let state: String
    if available { state = "set" }
    else if error?.domain == LAError.errorDomain && error?.code == LAError.passcodeNotSet.rawValue {
      state = "notSet"
    } else { state = "unknown" }
    return ["version": 1, "state": state]
  }

  static func read() -> [String: Any] {
    let context = LAContext()
    defer { context.invalidate() }
    var error: NSError?
    let available = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    return response(available: available, error: error)
  }
}

/// UI-only launcher. It accepts no caller URL, package, permission or custody command.
enum IOSApplicationSettingsLauncher {
  static let failureCode = "application_settings_unavailable"

  @discardableResult
  static func route(_ call: FlutterMethodCall,
                    open: (URL, @escaping (Bool) -> Void) -> Void,
                    result: @escaping FlutterResult) -> Bool {
    guard call.method == "openApplicationSettings" else { return false }
    precondition(Thread.isMainThread)
    func unavailable() {
      result(FlutterError(code: failureCode, message: "App settings could not be opened.", details: nil))
    }
    guard IOSPresentationRequest.read(call.arguments),
          let url = URL(string: UIApplication.openSettingsURLString) else {
      unavailable(); return true
    }
    open(url) { opened in
      if opened { result(nil) } else { unavailable() }
    }
    return true
  }
}

enum IOSSharedSpendResponseFrameRouter {
  typealias Reply = Result<[String: Any], IOSVaultFailure>
  typealias Completion = (String, Reply) -> Void

  @discardableResult
  static func route(
    _ arguments: Any?,
    signingRoundOwns: (String, String) -> Bool,
    signingRoundFrame: (
      String, String, Int, @escaping (Reply) -> Void
    ) -> Void,
    genericFrame: (String, String, Int) -> Reply,
    completion: @escaping Completion
  ) -> Bool {
    guard let candidate = IOSSigningRoundRequest.frame(arguments) else { return false }
    if signingRoundOwns(candidate.id, candidate.displayId) {
      signingRoundFrame(candidate.id, candidate.displayId, candidate.index) {
        completion(candidate.id, $0)
      }
      return true
    }
    guard let request = IOSSharedSpendRequest.frame(arguments) else { return false }
    completion(request.id, genericFrame(request.id, request.displayId, request.index))
    return true
  }
}

enum IOSAppVersionMetadata {
  static func supportedUpgrade(
    read: () -> VaultMobileBuffer = vault_supported_network_upgrade_name,
    free: (VaultMobileBuffer) -> Void = vault_mobile_free
  ) -> String? {
    let buffer = read()
    defer { free(buffer) }
    guard let data = buffer.data, buffer.len > 0, buffer.len <= 80 else { return nil }
    let bytes = UnsafeBufferPointer(start: data, count: buffer.len)
    guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
    return String(bytes: bytes, encoding: .utf8)
  }

  static func payload(name: String?, build: String?, supportedNetworkUpgrade: String?) -> [String: Any] {
    func valid(_ value: String?) -> Bool {
      guard let value, !value.isEmpty, value.utf8.count <= 80 else { return false }
      return value.utf8.allSatisfy { (32...126).contains($0) }
    }
    guard let name, let build, let supportedNetworkUpgrade,
          valid(name), valid(build), valid(supportedNetworkUpgrade) else {
      return ["version": 1, "name": NSNull(), "build": NSNull(), "supportedNetworkUpgrade": NSNull()]
    }
    return ["version": 1, "name": name, "build": build, "supportedNetworkUpgrade": supportedNetworkUpgrade]
  }
}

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

/// Resolves display-only selected-wallet reads without consulting the base
/// multi-wallet store while a passphrase-derived wallet is active. A missing
/// current context remains an explicit failure rather than an empty value.
enum IOSSelectedWalletPresentationRead {
  static func resolve<Value>(
    context: IOSAvatarContext?,
    loadBase: () throws -> Value
  ) throws -> Value? {
    guard let context else { throw IOSVaultFailure.unavailable }
    switch context.kind {
    case .base: return try loadBase()
    case .hidden: return nil
    }
  }
}

/// The Flutter contract represents the default account name as null. The
/// native wallet document stores that same state as an empty string.
enum IOSAccountNameChannelValue {
  static func encode(_ value: String?) -> Any {
    guard let value, !value.isEmpty else { return NSNull() }
    return value
  }
}

enum IOSSetupMetadataChannelValue {
  static func encode(
    network: IOSVaultNetwork,
    presentation: IOSWalletPresentation?,
    effectiveHeight: UInt32?
  ) -> [String: Any] {
    guard let presentation else {
      return [
        "version": 2, "network": network == .mainnet ? 0 : 1,
        "origin": NSNull(), "month": NSNull(), "startKind": NSNull(),
        "startValue": NSNull(), "effectiveHeight": NSNull(), "session": NSNull(),
      ]
    }
    let origin: Any
    switch presentation.origin {
    case 1: origin = "created"
    case 2: origin = "restored"
    default: origin = NSNull()
    }
    let startValue: Any
    switch presentation.walletStart {
    case .none: startValue = NSNull()
    case .month(let value), .height(let value): startValue = Int64(value)
    }
    return [
      "version": 2, "network": network == .mainnet ? 0 : 1,
      "origin": origin, "month": presentation.month.map { $0 as Any } ?? NSNull(),
      "startKind": Int(presentation.walletStart.wire.kind), "startValue": startValue,
      "effectiveHeight": effectiveHeight.map { Int64($0) as Any } ?? NSNull(),
      "session": presentation.session.wire,
    ]
  }
}

/// Non-secret Flutter entry point into the process-wide Rust mobile session owner.
///
/// Payloads stay as bounded UTF-8 JSON bytes. This bridge deliberately exposes
/// no secret payload or generic signing/authorization operation.
#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
struct IOSAppE2ERuntimeSnapshot {
  let canonicalSigningOwner: Bool
  let unifiedOwner: Bool
  let addressOwner: Bool
  let unifiedPassive: Bool
  let sharedOwner: Bool
  let sharedPhase: String?
  let responseLeaseRetained: Bool
  let framesRetained: Bool
  let cleanupFault: Bool
  let cameraOwner: Bool
  let vaultBusy: Bool
  let storageOwner: Bool
  let storageCleanupFault: Bool
  let canonicalCleanupFault: Bool
  let unifiedCleanupFault: Bool
}
#endif

final class NativeBridge {
  static func handlesAppAppearanceMethod(_ method: String) -> Bool {
    method == "appAppearanceRead" || method == "appAppearanceWrite"
  }

  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  static let shared = IOSAppE2E.makeBridge()
  #else
  static let shared = NativeBridge()
  #endif

  static let channelName = "com.chainapsis.seal/native"
  static let maximumPayloadBytes = 256 * 1024
  static let custodyAdmission = Notification.Name("com.chainapsis.seal.nativeCustodyAdmission")
  static let custodyResumed = Notification.Name("com.chainapsis.seal.nativeCustodyResumed")

  static func multiWalletChannelCode(_ failure: IOSVaultFailure) -> String {
    failure == .resourceLimit ? "vault_wallet_full" : failure.channelCode
  }

  private let rustQueue = DispatchQueue(label: "com.chainapsis.seal.native-rust")
  private let lifecycleGate = IOSLifecycleGate()
  private let cameraAdmissions = IOSCameraAdmissionRegistry()
  private let captureCleanupRegistry = IOSCaptureCleanupRegistry()
  private let rustAdmission: IOSRustAdmission
  let vault: IOSVaultCoordinator
  private let multiWallet: IOSMultiWalletStore
  private var walletAttempt: IOSWalletPINAttemptFlow?
  private var walletAttemptKind: IOSWalletAttemptKind?
  private var walletAttemptRequestId: String?
  private var walletPasscodeChange: IOSWalletPasscodeChangeFlow?
  private var walletPasscodeChangeRequestId: String?
  private var selectedReauthorizationFlow: IOSWalletPINAttemptFlow?
  private let multiWalletMutationLock = NSLock()
  private var multiWalletMutationEpoch: UInt64 = 1
  private var multiWalletBackgroundLockPending = false
  private var multiWalletBackgroundLockAttemptInFlight = false
  private var multiWalletBackgroundLockFailed = false
  private var multiWalletRetirementRenderEpoch: Int64?
  private var multiWalletForegroundResumePending = false
  private var multiWalletCleanupFault = false
  private var storageGate: IOSVaultStorageGate { vault.storageGate }
  private lazy var genericWork = IOSGenericNativeWork(gate: storageGate)
  private lazy var cameraPermission = IOSCameraPermissionOwner(gate: storageGate)
  private let recoveryAdmission = IOSRecoveryAdmission()
  private var recoveryPresenter: IOSRecoveryViewController?
  #if DEBUG
  private var testRecoveryCommitter: IOSMultiWalletRecoveryCommitter?
  #endif
  private let phraseAdmission = IOSRecoveryAdmission()
  private var phrasePresenter: IOSPhraseViewController?
  private let passphraseAdmission = IOSRecoveryAdmission()
  private var passphrasePresenter: IOSPassphraseViewController?
  private var accountRevealId: String?
  private var accountDisplayId: String?
  private var responseDisplayId: String?
  private var presentationStore: IOSVaultPresentationStore { IOSVaultPresentationStore.forApp() }
  private lazy var oneTimeAddressVerification = IOSOneTimeAddressVerificationSettings(
    store: presentationStore,
    publish: { vault_one_time_address_verification_policy_set($0 ? 1 : 0) }
  )

  private func bootstrapOneTimeAddressVerification() {
    if !oneTimeAddressVerification.isInitialized {
      rustAdmission.withPolicyBarrier { _ = oneTimeAddressVerification.read() }
    }
  }

  private static func oneTimeAddressVerificationResponse(
    _ value: Result<Bool, IOSPresentationFailure>
  ) -> Any {
    switch value {
    case .success(let enabled): return ["version": 1, "enabled": enabled]
    case .failure(.busy):
      return flutterError(code: "vault_busy", message: "Finish the current task before changing this setting.")
    case .failure:
      return flutterError(code: "one_time_address_verification_setting_unavailable",
                          message: "The experimental setting could not be saved or checked.")
    }
  }
  private var qrPreferenceEpoch: UInt64 = 1
  private var qrPreferenceRequestId: String?
  private var qrPreferencePolicyReady = false
  private lazy var qrAutoClose = IOSQrAutoClosePreferenceTransactionCoordinator(
    store: presentationStore,
    mainExecutor: IOSQrAutoCloseMainExecutor(),
    isIntentCurrent: { [unowned self] intent in
      self.qrPreferenceRequestId == intent.id && self.qrPreferenceEpoch == intent.foregroundEpoch
    },
    publish: { [unowned self] publication in
      let result = self.rustAdmission.transition {
        vault_qr_lifetime_policy_set(publication.enabled ? 1 : 2)
      }
      self.qrPreferencePolicyReady = result.status == 0 &&
        result.lifetime_kind == (publication.enabled ? 1 : 2)
    })
  private var qrPresentation: IOSQrPresentationController<IOSSceneQrPresentationEffects>?
  private let idlePreferences = IOSIdlePreferenceController.shared
  private lazy var requestKeepAwake = IOSRequestKeepAwakeController(idle: idlePreferences)
  private var accountStorageOwner: IOSVaultStorageGate.Owner?
  private let accountCleanup = IOSAccountCleanup()
  private var accountDisplayExpiry: DispatchWorkItem?
  private lazy var reviewScans = IOSVaultReviewScan(coordinator: vault,
    foreground: { [unowned self] in self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe },
    cameraOccupied: { [unowned self] in self.cameraAdmissions.hasOwner },
    registerCamera: { [unowned self] handle in
      self.rustAdmission.transition { self.cameraAdmissions.beginScan(handle, purpose: .requestReview) }
    },
    clearCamera: { [unowned self] handle in
      let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }
      close?()
    },
    cancelNative: { [unowned self] handle in
      self.rustAdmission.transition { vault_native_cancel_handle(handle) }
    },
    revoke: { [unowned self] id in
      _ = self.qrPresentation?.end(id: id)
      if self.responseDisplayId == id { self.responseDisplayId = nil }
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
      self.channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "reviewScan", "id": id])
    })
  private lazy var sharedSpends: IOSSharedSpendCoordinator = IOSSharedSpendCoordinator(
    foreground: { [unowned self] in
      self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe
    },
    review: { [unowned self] handle, deadline, owner, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.reviewSharedSpend(handle: handle, deadline: deadline, completion: completion)
      }
    },
    finish: { [unowned self] binding, deadline, owner, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.finishSharedSpend(binding: binding, deadline: deadline, completion: completion)
      }
    },
    render: { [unowned self] lease, response, binding, deadline, owner, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.renderSharedSpend(lease: lease, response: response, binding: binding,
                                     deadline: deadline, completion: completion)
      }
    },
    cancelProtected: { [unowned self] completion in self.vault.cancel(completion: completion) },
    abortHandle: { [unowned self] handle in
      self.rustAdmission.transition { vault_native_cancel_handle(handle) }
    },
    abortLease: { [unowned self] lease in
      self.rustAdmission.transition { vault_spend_abort(lease) }
    },
    abortBatchLease: { [unowned self] lease in
      self.rustAdmission.transition { vault_native_abort(lease, 1) }
    },
    clearCamera: { [unowned self] handle in
      let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }
      close?()
    },
    concealDisplay: { [unowned self] displayId in
      _ = self.qrPresentation?.end(id: displayId)
      if self.responseDisplayId == displayId { self.responseDisplayId = nil }
    },
    endKeepAwake: { [unowned self] id in _ = self.requestKeepAwake.end(id: id) },
    event: { [unowned self] event in
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSAppE2E.recordSharedSpendEvent(event)
      #endif
      if event["phase"] as? String == "revoked" {
        NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
      }
      let id = event["id"] as? String
      self.unifiedScans.observeSelectedEvent(event) {
        id.map(self.unifiedScans.selectedCaptureClosed(id:)) == true
      }
      self.channel?.invokeMethod("sharedSpendEvent", arguments: event)
    }
  )
  private lazy var signingRounds = IOSSigningRoundCoordinator(
    foreground: { [unowned self] in
      self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe
    },
    acknowledge: { [unowned self] hidden, completion in
      let ticket = self.rustAdmission.ticket()
      self.rustQueue.async {
        let native = self.rustAdmission.dispatch(ticket) { vault_round_acknowledge_hidden(hidden) }
        DispatchQueue.main.async {
          if let native {
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordSigningRoundHiddenAcknowledgement(
              status: native.status, outcome: native.outcome, remainingMs: native.remaining_ms)
            #endif
            completion(native)
          }
          else {
            var failure = VaultRoundHiddenAcknowledgeResult()
            failure.status = 6
            #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
            IOSAppE2E.recordSigningRoundHiddenAcknowledgement(
              status: failure.status, outcome: failure.outcome, remainingMs: failure.remaining_ms)
            #endif
            completion(failure)
          }
        }
      }
    },
    review: { [unowned self] token, deadline, owner, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.reviewSigningRound(token: token, deadline: deadline, completion: completion)
      }
    },
    finish: { [unowned self] review, binding, deadline, owner, diagnostics, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.finishSigningRound(
          review: review, binding: binding, deadline: deadline,
          diagnostics: diagnostics, completion: completion)
      }
    },
    redisplay: { [unowned self] response, deadline, owner, diagnostics, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.redisplaySigningRound(
          response: response, deadline: deadline,
          diagnostics: diagnostics, completion: completion)
      }
    },
    frame: { [unowned self] response, index, metadata, lifetime, owner, fence, diagnostics, completion in
      self.vault.withStorageOwner(owner) {
        self.vault.signingRoundFrame(response: response, index: index, metadata: metadata,
          originalLifetime: lifetime, fence: fence,
          diagnostics: diagnostics, completion: completion)
      }
    },
    cancelIntake: { [unowned self] scan in
      #if DEBUG
      if let testSigningRoundCancelIntake { return testSigningRoundCancelIntake(scan) }
      #endif
      return self.rustAdmission.transition { vault_round_cancel_intake(scan) }
    },
    drainIntake: { [unowned self] scan, deadline, completion in
      self.rustQueue.async {
        var status = self.rustAdmission.transition { vault_round_cancel_intake(scan) }
        while status == 4, IOSMonotonicClock.now() < deadline {
          Thread.sleep(forTimeInterval: min(0.01, max(0, deadline - IOSMonotonicClock.now())))
          status = self.rustAdmission.transition { vault_round_cancel_intake(scan) }
        }
        DispatchQueue.main.async { completion(status) }
      }
    },
    concealRequest: { [unowned self] token in
      self.rustAdmission.transition { vault_round_conceal_request(token) }
    },
    terminalCancel: { [unowned self] token in
      self.rustAdmission.transition { vault_round_terminal_cancel(token) }
    },
    clearCamera: { [unowned self] alias in
      self.clearSigningRoundCamera(alias)
    },
    concealDisplay: { [unowned self] displayId in
      _ = self.qrPresentation?.end(id: displayId)
      if self.responseDisplayId == displayId { self.responseDisplayId = nil }
    },
    endKeepAwake: { [unowned self] id in _ = self.requestKeepAwake.end(id: id) },
    event: { [unowned self] event in
      self.handleSigningRoundEvent(event)
    }
  )
  private lazy var addressScans = IOSVaultAddressScan(coordinator: vault,
    foreground: { [unowned self] in self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe },
    cameraOccupied: { [unowned self] in self.cameraAdmissions.hasOwner },
    beginNative: { [unowned self] in self.rustAdmission.transition { vault_address_scan_begin() } },
    registerCamera: { [unowned self] handle in self.rustAdmission.transition { self.cameraAdmissions.beginScan(handle, purpose: .receiveAddress) } },
    clearCamera: { [unowned self] handle in
      let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }; close?()
    },
    cancelNative: { [unowned self] handle in self.rustAdmission.transition { vault_native_cancel_handle(handle) } },
    revoke: { [unowned self] id in
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
      self.channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "addressScan", "id": id])
    })
  private let scanPreviewPresentation = IOSScanPreviewPresentation()

  private lazy var unifiedScans: IOSUnifiedScanCoordinator = IOSUnifiedScanCoordinator(
    storageGate: storageGate,
    beginNative: { [unowned self] in
      self.rustAdmission.transition { vault_unified_scan_begin() }
    },
    adoptAddressNative: { [unowned self] token, frame, completion in
      let ticket = self.rustAdmission.ticket()
      self.rustQueue.async {
        let value = self.rustAdmission.dispatch(ticket) {
          frame.withBytes {
            vault_unified_scan_adopt_address(token, $0.baseAddress, $0.count)
          }
        } ?? nil
        DispatchQueue.main.async { completion(value ?? nil) }
      }
    },
    adoptRoundNative: { [unowned self] token, frame, completion in
      let ticket = self.rustAdmission.ticket()
      self.rustQueue.async {
        let value = self.rustAdmission.dispatch(ticket) {
          frame.withBytes {
            vault_unified_scan_adopt_round(token, $0.baseAddress, $0.count)
          }
        } ?? nil
        DispatchQueue.main.async {
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordUnifiedNativeAdoptionForE2E(token: token, result: value ?? nil)
          #endif
          completion(value ?? nil)
        }
      }
    },
    adoptSpendNative: { [unowned self] token, frame, completion in
      let ticket = self.rustAdmission.ticket()
      self.rustQueue.async {
        let value = self.rustAdmission.dispatch(ticket) {
          frame.withBytes {
            vault_unified_scan_adopt_spend(token, $0.baseAddress, $0.count)
          }
        } ?? nil
        DispatchQueue.main.async { completion(value ?? nil) }
      }
    },
    prepareRoundHandle: { [unowned self] in
      self.signingRounds.prepareUnifiedHandle()
    },
    cancelNeutral: { [unowned self] token in
      self.rustAdmission.transition { vault_native_cancel_handle(token) }
    },
    classifyAddress: { [unowned self] bytes in
      var owned = bytes
      defer { owned.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      return self.rustAdmission.transition {
        owned.withUnsafeBufferPointer {
          IOSAddressClassification.classify($0)
        }
      } ?? nil
    },
    selectedNetwork: { IOSVaultNetwork.selected },
    registerCamera: { [unowned self] handle in
      self.rustAdmission.transition {
        self.cameraAdmissions.beginScan(handle, purpose: .unified)
      }
    },
    clearCamera: { [unowned self] handle in
      let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }
      close?()
    },
    closeCamera: { [unowned self] admission, completion in
      self.closeUnifiedCamera(admission, completion: completion)
    },
    transferCamera: { [unowned self] admission, selected in
      self.cameraAdmissions.transfer(
        admission, to: selected, purpose: .requestReview) != nil
    },
    captureRegistry: captureCleanupRegistry,
    releaseCaptureRoot: { [unowned self] record in
      self.cameraAdmissions.releaseCapture(record.identity)
    },
    adoptAddress: { [unowned self] id, native, lifetime, root, frame, stopped, network, bindCapture in
      self.addressScans.adoptUnified(
        id: id, native: native, originalLifetime: lifetime,
        storageOwner: root, candidate: frame, stopped: stopped, network: network,
        bindCapture: bindCapture)
    },
    adoptRound: { [unowned self] id, native, lifetime, root, selectedHandle, stopped in
      let adopted = self.signingRounds.adoptUnified(
        id: id, result: native, originalLifetime: lifetime,
        storageOwner: root, selectedHandle: selectedHandle, stopped: stopped,
        registerCamera: { alias in
          self.rustAdmission.transition {
            self.cameraAdmissions.beginScan(alias, purpose: .requestReview)
          }
        },
        cameraStoppedNative: { token in
          self.rustAdmission.transition { vault_round_camera_stopped(token) }
        })
      guard case .success(let selected) = adopted else {
        return adopted.map { ($0.session, $0.requestState) }
      }
      guard self.signingRounds.activateKeepAwake(
        id: id, begin: { self.requestKeepAwake.begin(id: $0) }) else {
        self.signingRounds.terminate(id: id) { _ in }
        return .failure(.busy)
      }
      return .success((selected.session, selected.requestState))
    },
    adoptSpend: { [unowned self] id, native, lifetime, root, stopped in
      let adopted = self.sharedSpends.adoptUnified(
        id: id, result: native, originalLifetime: lifetime,
        storageOwner: root, stopped: stopped,
        registerCamera: { handle in
          self.rustAdmission.transition {
            self.cameraAdmissions.beginScan(handle, purpose: .requestReview)
          }
        },
        cameraStoppedNative: { token in
          self.rustAdmission.transition { vault_spend_camera_stopped(token) }
        })
      guard case .success(let selected) = adopted else { return adopted }
      guard self.requestKeepAwake.begin(id: id) else {
        self.sharedSpends.terminate(id: id) { _ in }
        return .failure(.busy)
      }
      return .success(selected)
    },
    cancelSelected: { [unowned self] selection, id, handle, completion in
      switch selection {
      case .address:
        _ = self.addressScans.cancel(id: id)
        self.addressScans.acknowledgeHidden(id: id) { result in
          completion(result.map { _ in () })
        }
      case .request:
        if self.sharedSpends.owns(id: id, handle: handle) {
          self.sharedSpends.terminate(id: id) { result in
            completion(result.map { _ in () })
          }
        } else {
          self.signingRounds.terminate(id: id) { result in
            completion(result.map { _ in () })
          }
        }
      }
    },
    selectedStateChanged: { [unowned self] value in
      self.channel?.invokeMethod("selectedScanStateChanged", arguments: value)
    },
    event: { [unowned self] value in
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSAppE2E.recordUnifiedEventForE2E(value)
      #endif
      self.channel?.invokeMethod("unifiedScanEvent", arguments: value)
    })
  private func handleSigningRoundEvent(_ event: [String: Any]) {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if IOSAppE2E.isSourcePartBoundaryEnabled {
      IOSAppE2E.recordSharedSpendEvent(event)
    }
    #endif
    let id = event["id"] as? String
    unifiedScans.observeSelectedEvent(event) {
      id.map(self.unifiedScans.selectedCaptureClosed(id:)) == true
    }
    channel?.invokeMethod("sharedSpendEvent", arguments: event)
  }
  var hasPhrasePresentation: Bool { phrasePresenter != nil }
  var hasPrivateAccountDisplay: Bool { accountDisplayId != nil || accountCleanup.isBusy }
  var hasAccountReveal: Bool { accountRevealId != nil || accountDisplayId != nil || accountCleanup.isBusy }
  var hasPrivatePresentation: Bool { scanPreviewPresentation.hasWork || phraseAdmission.unavailable || passphraseAdmission.unavailable || hasAccountReveal || reviewScans.hasOwner || reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault || signingRounds.hasPrivatePresentation || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasPrivatePresentation }
  var requiresPrivacyCover: Bool {
    multiWalletBackgroundLockPending || multiWalletRetirementRenderEpoch != nil ||
      scanPreviewPresentation.requiresPrivacyCover || hasPrivateAccountDisplay || reviewScans.requiresPrivacyCover || sharedSpends.requiresPrivacyCover || signingRounds.requiresPrivacyCover || addressScans.requiresPrivacyCover || unifiedScans.requiresPrivacyCover || recoveryAdmission.hasFault || phraseAdmission.hasFault || passphraseAdmission.hasFault || vault.hasCleanupFault
  }
  var walletLockFailureRequiresGuidance: Bool {
    precondition(Thread.isMainThread)
    return multiWalletBackgroundLockPending && multiWalletBackgroundLockFailed
  }
  static let accountDisplayClosed = Notification.Name("com.chainapsis.seal.accountDisplayClosed")
  static let accountDisplayRevoked = Notification.Name("com.chainapsis.seal.accountDisplayRevoked")
  private var custodyUnavailable: Bool {
    multiWalletBackgroundLockPending || multiWalletCleanupFault || scanPreviewPresentation.hasWork || vault.isBusy || vault.hasCleanupFault || storageGate.removalPending || cameraPermission.isPending ||
      recoveryAdmission.unavailable || phraseAdmission.unavailable || passphraseAdmission.unavailable || hasAccountReveal ||
      reviewScans.hasOwner || reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault || signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault
  }
  private enum VaultObservationAvailability {
    case fault
    case busy
    case inactive
    case ready(IOSLifecycleGate.Ticket)
  }
  private var vaultObservationAvailability: VaultObservationAvailability {
    if multiWalletCleanupFault || vault.hasCleanupFault || recoveryAdmission.hasFault || phraseAdmission.hasFault ||
       passphraseAdmission.hasFault || reviewScans.hasCleanupFault || sharedSpends.hasCleanupFault ||
       signingRounds.hasCleanupFault || addressScans.hasCleanupFault || unifiedScans.hasCleanupFault {
      return .fault
    }
    if custodyUnavailable { return .busy }
    guard let ticket = lifecycleGate.ticketIfActive() else { return .inactive }
    return .ready(ticket)
  }
  private var channel: FlutterMethodChannel?
  private var recoveryPresentationSource: () -> UIViewController? = { nil }

  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  /// Direct, read-only diagnostics for excluded Simulator evidence. This is
  /// deliberately absent from Flutter transport and every production build.
  func appE2ERuntimeSnapshot() -> IOSAppE2ERuntimeSnapshot {
    precondition(Thread.isMainThread)
    let shared = sharedSpends.e2eDiagnostics()
    return IOSAppE2ERuntimeSnapshot(
      canonicalSigningOwner: signingRounds.hasOwner,
      unifiedOwner: unifiedScans.hasOwner,
      addressOwner: addressScans.hasOwner,
      unifiedPassive: unifiedScans.ownsSelected(.request) || unifiedScans.ownsSelected(.address),
      sharedOwner: shared.hasOwner,
      sharedPhase: shared.phase,
      responseLeaseRetained: shared.responseLeaseRetained,
      framesRetained: shared.framesRetained,
      cleanupFault: shared.cleanupFault,
      cameraOwner: cameraAdmissions.hasOwner,
      vaultBusy: vault.isBusy,
      storageOwner: storageGate.hasForeignOwner(nil),
      storageCleanupFault: storageGate.hasCleanupFault,
      canonicalCleanupFault: signingRounds.hasCleanupFault,
      unifiedCleanupFault: unifiedScans.hasCleanupFault)
  }

  func appE2ERetainsSigningRoundResponse(nativeOperationId: String, roundIndex: Int) -> Bool {
    precondition(Thread.isMainThread)
    return signingRounds.e2eRetainsResponse(
      nativeOperationId: nativeOperationId, roundIndex: roundIndex)
  }

  func appE2EFillPassphrasePublicFixture() -> Bool {
    precondition(Thread.isMainThread)
    guard let passphrasePresenter, passphrasePresenter.viewIfLoaded?.window != nil else { return false }
    passphrasePresenter.testFillPublicFixture()
    return true
  }

  func appE2EFillSigningRoundNfkdFixture() -> Bool {
    precondition(Thread.isMainThread)
    guard let passphrasePresenter, passphrasePresenter.viewIfLoaded?.window != nil else { return false }
    passphrasePresenter.testFirstField.text = "Café"
    passphrasePresenter.testConfirmationField.text = "Café"
    return true
  }

  func appE2EPassphrasePresentationSource() -> UIViewController? {
    precondition(Thread.isMainThread)
    guard let passphrasePresenter, passphrasePresenter.viewIfLoaded?.window != nil else { return nil }
    return passphrasePresenter
  }
  #endif

  private init() {
    let admission = IOSRustAdmission()
    rustAdmission = admission
    vault = IOSVaultCoordinator(admission: admission)
    multiWallet = IOSMultiWalletStore()
  }

  #if DEBUG
  func testRegisterSigningRoundHiddenResult(_ value: [String: Any]) {
    registerSigningRoundHiddenResult(value)
  }

  func testInstallWalletAttempt(
    _ flow: IOSWalletPINAttemptFlow,
    kind: IOSWalletAttemptKind,
    requestId: String
  ) {
    precondition(Thread.isMainThread)
    precondition(walletAttempt == nil && walletPasscodeChange == nil)
    walletAttempt = flow
    walletAttemptKind = kind
    walletAttemptRequestId = requestId
  }

  func testInstallWalletPasscodeChange(
    _ flow: IOSWalletPasscodeChangeFlow,
    requestId: String
  ) {
    precondition(Thread.isMainThread)
    precondition(walletAttempt == nil && walletPasscodeChange == nil)
    walletPasscodeChange = flow
    walletPasscodeChangeRequestId = requestId
  }

  func testLockMultiWalletForRecoveryEntry() throws {
    try lockMultiWalletForRecoveryEntry()
  }

  func testUpdateSelectedWalletPresentation(
    name: String?,
    avatar: UInt8?,
    completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
  ) {
    do {
      updateSelectedWalletPresentation(
        name: name, avatar: avatar,
        expectedSession: try multiWallet.selectionSession(), completion: completion)
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage))
    }
  }

  var testRecoveryAdmissionHasFault: Bool { recoveryAdmission.hasFault }

  func testBeginRestoredMultiWalletRecovery(
    token: VaultNativeToken,
    presentPIN: @escaping IOSMultiWalletRecoveryCommitter.PINPresenter,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Bool {
    precondition(Thread.isMainThread)
    precondition(testRecoveryCommitter == nil)
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return false }
    if let failure = recoveryAdmission.reserve() {
      root.close(); completion(.failure(failure)); return false
    }
    let committer = IOSMultiWalletRecoveryCommitter(
      store: multiWallet, storageOwner: root, worker: rustQueue,
      presentPIN: presentPIN)
    testRecoveryCommitter = committer
    return committer.completeRestoredDraft(
      token: token, walletStart: .none, deadline: IOSMonotonicClock.now() + 30
    ) { [weak self] result in
      guard let self else {
        root.abandon(); completion(.failure(.storage)); return
      }
      self.testRecoveryCommitter = nil
      self.recoveryAdmission.finish(result)
      if case .failure(.storage) = result { root.block() }
      completion(result)
      root.close()
    }
  }

  var testMultiWalletBackgroundLockIsPending: Bool {
    precondition(Thread.isMainThread)
    return multiWalletBackgroundLockPending
  }

  var testMultiWalletBackgroundLockHasCleanupFault: Bool {
    precondition(Thread.isMainThread)
    return multiWalletCleanupFault
  }

  var testMultiWalletRetirementRenderEpoch: Int64? {
    precondition(Thread.isMainThread)
    return multiWalletRetirementRenderEpoch
  }

  private var testPresentationSafe: (() -> Bool)?
  private var testCameraAuthorized: (() -> Bool)?
  private var testInventory: (() -> IOSVaultInventory)?
  private var testInventoryObservation: (() -> IOSVaultInventoryObservation)?
  private var testCapacityReached: (() throws -> Bool)?
  private var testSelectedWalletReady: (() -> Bool)?
  private var testCapabilities: (() -> [String: Any])?
  private var testBeforeGenericDispatch: (() -> Void)?
  private var testGenericResult: ((Data?) -> Data?)?
  private var testGenericReset: (() -> Bool)?
  private var testSigningRoundCancelIntake: ((VaultNativeToken) -> UInt32)?
  var testMultiWalletBackgroundLock: (() throws -> Void)?
  var testMultiWalletBackgroundLockDidFinish: (() -> Void)?
  var testMultiWalletRetirementRenderDidAccept: ((Int64) -> Void)?
  var testBeforeWalletAdditionTransfer: (() -> Void)?
  var testAfterWalletAdditionTransfer: (() -> Void)?
  var testMultiWalletBackgroundLockDeadline: (() -> TimeInterval)?
  var testUnifiedSelectedCleanupObserver: ((IOSUnifiedScanCommand.Selection, String, Bool) -> Void)?
  init(testVault: IOSVaultCoordinator, admission: IOSRustAdmission,
       testPresentationSafe: (() -> Bool)? = nil, testCameraAuthorized: (() -> Bool)? = nil,
       testInventory: (() -> IOSVaultInventory)? = nil, testCapabilities: (() -> [String: Any])? = nil,
       testInventoryObservation: (() -> IOSVaultInventoryObservation)? = nil,
       testCapacityReached: (() throws -> Bool)? = nil,
       testSelectedWalletReady: (() -> Bool)? = nil,
       testBeforeGenericDispatch: (() -> Void)? = nil, testGenericResult: ((Data?) -> Data?)? = nil,
       testGenericReset: (() -> Bool)? = nil,
       testSigningRoundCancelIntake: ((VaultNativeToken) -> UInt32)? = nil,
       testMultiWallet: IOSMultiWalletStore = IOSMultiWalletStore()) {
    vault = testVault
    multiWallet = testMultiWallet
    rustAdmission = admission
    self.testPresentationSafe = testPresentationSafe
    self.testCameraAuthorized = testCameraAuthorized
    self.testInventory = testInventory
    self.testInventoryObservation = testInventoryObservation
    self.testCapacityReached = testCapacityReached
    self.testSelectedWalletReady = testSelectedWalletReady
    self.testCapabilities = testCapabilities
    self.testBeforeGenericDispatch = testBeforeGenericDispatch
    self.testGenericResult = testGenericResult
    self.testGenericReset = testGenericReset
    self.testSigningRoundCancelIntake = testSigningRoundCancelIntake
  }
  #endif

  private func completeUnifiedSelectedCleanup(
    _ selection: IOSUnifiedScanCommand.Selection, id: String,
    completion: @escaping (Bool) -> Void
  ) {
    let hasUnifiedCleanup = unifiedScans.hasSelectedCleanup(selection, id: id)
    unifiedScans.beginSelectedCleanup(selection, id: id)
    scanPreviewPresentation.clearAndDrain(id: id) {
      guard hasUnifiedCleanup else { completion(true); return }
      self.unifiedScans.finishSelectedCaptureCleanup(selection, id: id) { closed in
        #if DEBUG
        self.testUnifiedSelectedCleanupObserver?(selection, id, closed)
        #endif
        completion(closed)
      }
    }
  }

  private func clearSigningRoundCamera(_ alias: String) {
    let selected = unifiedScans.ownsSelectedCapture(handle: alias)
    let close = rustAdmission.transition {
      IOSUnifiedSelectedCameraAdmission.clear(
        alias, ownsSelectedCapture: selected, registry: cameraAdmissions)
    }
    close?()
  }

  private func inspectVaultInventory() -> IOSVaultInventory {
    inspectVaultObservation().state
  }

  private func inspectVaultObservation() -> IOSVaultInventoryObservation {
    #if DEBUG
    if let testInventoryObservation { return testInventoryObservation() }
    if let testInventory { return IOSVaultInventoryObservation(testInventory()) }
    #endif
    return multiWallet.observation()
  }

  private enum SelectedWalletReadiness {
    case absent, selectedWithoutViewing, ready
  }

  private func selectedWalletReadiness() -> SelectedWalletReadiness {
    let hasSelection: Bool
    #if DEBUG
    if let testSelectedWalletReady {
      hasSelection = testSelectedWalletReady()
    } else {
      do {
        let binding = try multiWallet.selectedBinding()
        _ = try multiWallet.selectedPresentation()
        hasSelection = binding.count == 32 && binding.contains(where: { $0 != 0 })
      } catch {
        hasSelection = false
      }
    }
    #else
    do {
      let binding = try multiWallet.selectedBinding()
      _ = try multiWallet.selectedPresentation()
      hasSelection = binding.count == 32 && binding.contains(where: { $0 != 0 })
    } catch {
      hasSelection = false
    }
    #endif
    guard hasSelection else { return .absent }
    return vault.passphraseContextKind() == .unavailable
      ? .selectedWithoutViewing : .ready
  }

  private func lockMultiWalletForRecoveryEntry() throws {
    try multiWallet.lock()
  }

  private enum RecoveryEntryAuthorization {
    case emptyStore
    case claimedAddition
  }

  private func authorizeRecoveryEntry(
    inventory: IOSVaultInventory
  ) throws -> RecoveryEntryAuthorization {
    switch inventory {
    case .empty:
      try lockMultiWalletForRecoveryEntry()
      return .emptyStore
    case .locked:
      try multiWallet.claimAdditionRecovery()
      return .claimedAddition
    default:
      throw IOSVaultFailure.unavailable
    }
  }

  private var cameraAuthorizationStatus: AVAuthorizationStatus {
    #if DEBUG
    if let testCameraAuthorized { return testCameraAuthorized() ? .authorized : .denied }
    #endif
    return AVCaptureDevice.authorizationStatus(for: .video)
  }
  private var cameraAuthorized: Bool { cameraAuthorizationStatus == .authorized }

  func presentRecovery(mode: IOSRecoverySession.Mode, from presenter: UIViewController,
                       storageOwner suppliedOwner: IOSVaultStorageGate.Owner? = nil,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    let root: IOSVaultStorageGate.Owner
    do {
      if let suppliedOwner {
        guard suppliedOwner.belongs(to: storageGate), suppliedOwner.isCurrent else { throw IOSVaultFailure.cancelled }
        root = suppliedOwner
      } else { root = try storageGate.reserveOwner() }
    } catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var presentedOwner = false
    defer { if !presentedOwner { root.close() } }
    guard lifecycleGate.ticketIfActive() != nil else { completion(.failure(.inactive)); return }
    guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault else { completion(.failure(.storage)); return }
    guard !custodyUnavailable, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil, !presenter.isBeingDismissed, !presenter.isBeingPresented
    else { completion(.failure(.busy)); return }
    if let failure = recoveryAdmission.reserve() { completion(.failure(failure)); return }
    let entryAuthorization: RecoveryEntryAuthorization
    do {
      entryAuthorization = try authorizeRecoveryEntry(inventory: inspectVaultInventory())
    } catch {
      recoveryAdmission.finish(.failure((error as? IOSVaultFailure) ?? .storage))
      completion(.failure((error as? IOSVaultFailure) ?? .storage))
      return
    }
    cameraAdmissions.invalidate()?()
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return root.isCurrent && IOSNativeOwner.reset()
    }
    guard cleared else {
      root.block()
      recoveryAdmission.finish(.failure(.storage)); completion(.failure(.storage)); return
    }
    let ownerTicket = rustAdmission.ticket()
    let directNative = IOSDirectRecoveryNative { [rustAdmission] in
      rustAdmission.dispatch(ownerTicket) { root.isCurrent && IOSNativeOwner.reset() } ?? false
    }
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let native: IOSRecoveryNative = IOSAppE2E.recoveryNative(directNative)
    #else
    let native: IOSRecoveryNative = directNative
    #endif
    weak var presented: IOSRecoveryViewController?
    let concreteCommitter = IOSMultiWalletRecoveryCommitter(
      store: multiWallet, storageOwner: root, worker: rustQueue,
      presentPIN: { purpose, feedback, completion in
        guard let recovery = presented, recovery.viewIfLoaded?.window != nil,
              recovery.presentedViewController == nil, !recovery.isBeingDismissed else {
          throw IOSVaultFailure.inactive
        }
        let controller = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, completion: completion)
        recovery.present(controller, animated: false)
        return controller
      })
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let committer: IOSRecoveryCommitter = IOSAppE2E.recoveryCommitter(concreteCommitter)
    #else
    let committer: IOSRecoveryCommitter = concreteCommitter
    #endif
    let controller = IOSRecoveryViewController(mode: mode, native: native,
      committer: committer,
      cleanupFailure: { [recoveryAdmission] in root.block(); recoveryAdmission.latchFault() }) { [weak self] result in
        guard let self else { root.abandon(); completion(.failure(.storage)); return }
        let finish: (Result<Void, IOSVaultFailure>) -> Void = { settled in
          if self.recoveryPresenter === presented { self.recoveryPresenter = nil }
          self.recoveryAdmission.finish(settled)
          if case .failure(.storage) = settled { root.block() }
          root.close()
          completion(settled)
        }
        guard case .claimedAddition = entryAuthorization,
              case .failure = result else {
          finish(result); return
        }
        // Revoke the exact claimed permission before releasing its storage
        // owner. A stale cleanup cannot reach a successor owner.
        self.rustQueue.async {
          let revoked: Result<Void, IOSVaultFailure>
          do {
            try self.multiWallet.lockUntilSettled()
            revoked = result
          } catch {
            revoked = .failure(.storage)
          }
          DispatchQueue.main.async { finish(revoked) }
        }
      }
    presented = controller
    recoveryPresenter = controller
    presentedOwner = true
    presenter.present(controller, animated: false)
  }

  private func beginWalletAttempt(
    kind: IOSWalletAttemptKind,
    purpose: IOSWalletPINPurpose,
    requestId: String? = nil,
    walletName: String? = nil,
    from presenter: UIViewController,
    completion: @escaping (Result<IOSWalletAttemptResult, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard walletAttempt == nil, lifecycleGate.ticketIfActive() != nil,
          presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
          !presenter.isBeingDismissed, !presenter.isBeingPresented else {
      completion(.failure(.busy)); return
    }
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    let store = multiWallet
    let revokedSuccessCleanup: (() throws -> Void)? = kind == .unlock
      ? { try store.lock() }
      : nil
    let flow = IOSWalletPINAttemptFlow(
      purpose: purpose,
      walletName: walletName,
      worker: rustQueue,
      presenter: { controller in
        guard presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil,
              !presenter.isBeingDismissed else { throw IOSVaultFailure.inactive }
        presenter.present(controller, animated: false)
      },
      attempt: { pin, current in
        guard use.isCurrent, current() else { throw IOSVaultFailure.cancelled }
        return try store.perform(
          kind: kind, pin: pin,
          current: { use.isCurrent && current() })
      },
      revokedSuccessCleanup: revokedSuccessCleanup)
    walletAttempt = flow
    walletAttemptKind = kind
    walletAttemptRequestId = requestId
    let releaseOwnership: () -> Void = { [weak self, weak flow] in
      guard let self else { use.block(); use.close(); owner.close(); return }
      if self.walletAttempt === flow {
        self.walletAttempt = nil
        self.walletAttemptKind = nil
        self.walletAttemptRequestId = nil
      }
      use.close(); owner.close()
    }
    flow.start { result in
      releaseOwnership()
      completion(result)
    }
  }

  private final class SelectedGrantCleanup {
    private let lock = NSLock()
    private var token = Data()

    func retain(_ value: Data) {
      lock.lock(); token = value; lock.unlock()
    }

    func transfer() -> Data {
      lock.lock(); defer { lock.unlock() }
      let value = token
      token.removeAll(keepingCapacity: false)
      return value
    }

    func release(using store: IOSMultiWalletStore) throws {
      let value = transfer()
      if !value.isEmpty { try store.releasePending(value) }
    }
  }

  private func beginSelectedReauthorization(
    _ request: IOSSelectedReauthorizationRequest,
    completion: @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard selectedReauthorizationFlow == nil, walletAttempt == nil,
          walletPasscodeChange == nil, request.intent.count == 33,
          lifecycleGate.ticketIfActive() != nil else {
      completion(.failure(.busy)); return
    }
    let selectedSession: IOSWalletSelectionSession
    do { selectedSession = try multiWallet.selectionSession() }
    catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    var presenter = recoveryPresentationSource()
    while let next = presenter?.presentedViewController { presenter = next }
    guard let presenter, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil,
          !presenter.isBeingDismissed, !presenter.isBeingPresented else {
      completion(.failure(.inactive)); return
    }
    multiWalletMutationLock.lock()
    let mutationTicket = multiWalletMutationEpoch
    multiWalletMutationLock.unlock()
    let current = { [weak self] in
      guard let self else { return false }
      self.multiWalletMutationLock.lock()
      defer { self.multiWalletMutationLock.unlock() }
      return self.multiWalletMutationEpoch == mutationTicket &&
        (try? self.multiWallet.selectionSession()) == selectedSession
    }
    let cleanup = SelectedGrantCleanup()
    let flow = IOSWalletPINAttemptFlow(
      purpose: .authorize,
      worker: rustQueue,
      presenter: { controller in
        guard current(), presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil,
              !presenter.isBeingDismissed else {
          throw IOSVaultFailure.inactive
        }
        presenter.present(controller, animated: false)
      },
      attempt: { pin, attemptCurrent in
        let result = try self.multiWallet.reauthorizeSelected(
          pin: pin, intent: request.intent,
          selectedSession: selectedSession,
          current: { current() && attemptCurrent() })
        if result.outcome == .ok { cleanup.retain(result.continuation) }
        return result
      },
      revokedSuccessCleanup: { try cleanup.release(using: self.multiWallet) })
    selectedReauthorizationFlow = flow
    flow.start { [weak self, weak flow] result in
      guard let self else {
        completion(.failure(.cancelled)); return
      }
      if self.selectedReauthorizationFlow === flow {
        self.selectedReauthorizationFlow = nil
      }
      switch result {
      case .success(let value) where value.outcome == .ok:
        let grant = cleanup.transfer()
        guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
          completion(.failure(.storage)); return
        }
        completion(.success(grant))
      case .success(let value):
        completion(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
      case .failure(let failure):
        if failure == .cancelled, current(),
           self.lifecycleGate.ticketIfActive() != nil,
           let phrase = presenter as? IOSPhraseViewController,
           self.phrasePresenter === phrase {
          phrase.selectedPINCancelledByUser()
        }
        completion(.failure(failure))
      }
    }
  }

  private func beginWalletPasscodeChange(
    requestId: String,
    from presenter: UIViewController,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard walletAttempt == nil, walletPasscodeChange == nil,
          lifecycleGate.ticketIfActive() != nil,
          presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
      completion(.failure(.busy)); return
    }
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    let flow = IOSWalletPasscodeChangeFlow(
      store: multiWallet, worker: rustQueue,
      presenter: { controller in
        guard use.isCurrent, presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
          throw IOSVaultFailure.inactive
        }
        presenter.present(controller, animated: false)
      })
    walletPasscodeChange = flow
    walletPasscodeChangeRequestId = requestId
    flow.start { [weak self, weak flow] outcome in
      guard let self else { use.block(); use.close(); owner.close(); return }
      if self.walletPasscodeChange === flow {
        self.walletPasscodeChange = nil
        self.walletPasscodeChangeRequestId = nil
      }
      use.close(); owner.close(); completion(outcome)
    }
  }

  private func publishMultiWalletRetirement(_ method: String) {
    precondition(Thread.isMainThread)
    multiWalletMutationLock.lock()
    multiWalletMutationEpoch &+= 1
    let retirementEpoch = Int64(multiWalletMutationEpoch)
    multiWalletMutationLock.unlock()
    multiWalletRetirementRenderEpoch = retirementEpoch
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    channel?.invokeMethod(
      method,
      arguments: ["version": 1, "epoch": retirementEpoch]
    ) { [weak self] reply in
      DispatchQueue.main.async {
        self?.acceptWalletRetirementRenderReply(reply, epoch: retirementEpoch)
      }
    }
  }

  private func lockMultiWalletAfterBackground() {
    precondition(Thread.isMainThread)
    guard !multiWalletBackgroundLockPending else {
      startMultiWalletBackgroundLockAttemptIfIdle()
      return
    }
    multiWalletBackgroundLockPending = true
    publishMultiWalletRetirement("walletSelectionRetired")
    walletAttempt?.cancel()
    walletPasscodeChange?.cancel()
    startMultiWalletBackgroundLockAttemptIfIdle()
  }

  /// Retains the process-local selection admission fence until command 6
  /// actually drains. This command cannot publish custody files, so a timeout
  /// remains a retryable selection drain rather than a global storage fault.
  private func startMultiWalletBackgroundLockAttemptIfIdle() {
    precondition(Thread.isMainThread)
    guard multiWalletBackgroundLockPending,
          !multiWalletBackgroundLockAttemptInFlight else { return }
    multiWalletBackgroundLockAttemptInFlight = true
    #if DEBUG
    let deadline = testMultiWalletBackgroundLockDeadline?() ??
      (IOSMonotonicClock.now() + 120)
    #else
    let deadline = IOSMonotonicClock.now() + 120
    #endif
    func attempt() {
      rustQueue.async { [weak self] in
        guard let self else { return }
        do {
          #if DEBUG
          if let lock = self.testMultiWalletBackgroundLock { try lock() }
          else { try self.multiWallet.lock() }
          #else
          try self.multiWallet.lock()
          #endif
          DispatchQueue.main.async {
            self.multiWalletBackgroundLockAttemptInFlight = false
            self.multiWalletBackgroundLockPending = false
            self.multiWalletBackgroundLockFailed = false
            let resume = self.multiWalletForegroundResumePending &&
              self.lifecycleGate.ticketIfActive() != nil
            self.multiWalletForegroundResumePending = false
            if resume { self.resumeCustodyAfterBackgroundLock() }
            self.notifyPrivacyCoverMayBeRemovedIfSafe()
            #if DEBUG
            self.testMultiWalletBackgroundLockDidFinish?()
            #endif
          }
        } catch IOSVaultFailure.busy where IOSMonotonicClock.now() < deadline {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { attempt() }
        } catch {
          let retryableDrain = (error as? IOSVaultFailure) == .busy
          DispatchQueue.main.async {
            self.multiWalletBackgroundLockAttemptInFlight = false
            if !retryableDrain {
              self.multiWalletBackgroundLockFailed = true
              // Keep concealment and refresh its existing restart guidance.
              NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
            }
            // Keep only the selection-admission fence. Foreground activation
            // retries the exact command-6 drain; no custody file write occurred.
            let retry = retryableDrain && self.multiWalletForegroundResumePending &&
              self.lifecycleGate.ticketIfActive() != nil
            #if DEBUG
            self.testMultiWalletBackgroundLockDidFinish?()
            #endif
            if retry { self.startMultiWalletBackgroundLockAttemptIfIdle() }
          }
        }
      }
    }
    attempt()
  }

  private func acceptWalletRetirementRenderReply(_ reply: Any?, epoch: Int64) {
    precondition(Thread.isMainThread)
    guard multiWalletRetirementRenderEpoch == epoch,
          let value = reply as? [String: Any], value.count == 3,
          let version = value["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(), !CFNumberIsFloatType(version),
          version.int64Value == 1,
          let acknowledgedEpoch = value["epoch"] as? NSNumber,
          CFGetTypeID(acknowledgedEpoch) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(acknowledgedEpoch), acknowledgedEpoch.int64Value == epoch,
          let rendered = value["rendered"] as? NSNumber,
          CFGetTypeID(rendered) == CFBooleanGetTypeID(), rendered.boolValue else { return }
    multiWalletRetirementRenderEpoch = nil
    #if DEBUG
    testMultiWalletRetirementRenderDidAccept?(epoch)
    #endif
    notifyPrivacyCoverMayBeRemovedIfSafe()
  }

  private func notifyPrivacyCoverMayBeRemovedIfSafe() {
    precondition(Thread.isMainThread)
    if !requiresPrivacyCover {
      NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
    }
  }

  func submitScanFrame(
    admission: IOSCameraAdmission,
    fragment: String,
    completion: @escaping (Data) -> Void
  ) {
    precondition(Thread.isMainThread)
    let handle = admission.handle
    guard let root = cameraStorageOwner(handle), let frameUse = try? root.acquireUse() else {
      completion(IOSQrCameraResponse.error("camera_inactive")); return
    }
    if unifiedScans.ownsHandle(handle) {
      defer { frameUse.close() }
      guard cameraAdmissions.isActive(admission), cameraCanStart(handle),
            admission.purpose == .unified else {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let status: String
      switch unifiedScans.receive(handle: handle, fragment: fragment) {
      case .unsupported: status = "unifiedUnsupported"
      case .candidate: status = "unifiedCandidate"
      case .inactive:
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      completion(Self.jsonData(["ok": true, "handle": handle, "status": status])!)
      return
    }
    if admission.purpose == .receiveAddress {
      defer { frameUse.close() }
      guard cameraAdmissions.isActive(admission), cameraCanStart(handle) else {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let accepted = addressScans.acceptCandidate(handle, text: fragment) { cameraAdmissions.complete(admission) }
      if !accepted, !cameraAdmissions.isActive(admission) {
        completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      completion(Self.jsonData(["ok": true, "handle": handle, "status": accepted ? "addressAccepted" : "addressInvalid"])!)
      return
    }
    if signingRounds.ownsHandle(handle) {
      guard IOSQrFrameValidator.isValidFragment(fragment),
            cameraAdmissions.isActive(admission), cameraCanStart(handle),
            let ticket = lifecycleGate.ticketIfActive(),
            let token = signingRounds.token(for: handle) else {
        frameUse.close(); completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let bytes = Array(fragment.utf8)
      let admissionTicket = rustAdmission.ticket()
      rustQueue.async {
        let scan: VaultRoundScanResult? = self.rustAdmission.dispatch(admissionTicket) {
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.cameraAdmissions.isActive(admission) else { return nil }
          return bytes.withUnsafeBufferPointer {
            vault_round_scan_frame(token, $0.baseAddress, $0.count)
          }
        } ?? nil
        DispatchQueue.main.async {
          defer { frameUse.close() }
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(admissionTicket), self.cameraAdmissions.isActive(admission),
                let scan, let value = self.signingRounds.acceptFrame(scan, handle: handle),
                let response = Self.jsonData(value),
                IOSQrCameraResponse.classify(response) != .invalid else {
            self.releaseCamera(admission)
            completion(IOSQrCameraResponse.error("camera_native")); return
          }
          completion(response)
        }
      }
      return
    }
    if sharedSpends.ownsHandle(handle) {
      guard IOSQrFrameValidator.isValidFragment(fragment),
            cameraAdmissions.isActive(admission), cameraCanStart(handle),
            let ticket = lifecycleGate.ticketIfActive(),
            let token = Self.nativeToken(handle) else {
        frameUse.close(); completion(IOSQrCameraResponse.error("camera_inactive")); return
      }
      let bytes = Array(fragment.utf8)
      let admissionTicket = rustAdmission.ticket()
      rustQueue.async {
        let scan: VaultSpendScanResult? = self.rustAdmission.dispatch(admissionTicket) {
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.cameraAdmissions.isActive(admission) else { return nil }
          return bytes.withUnsafeBufferPointer {
            vault_spend_scan_frame(token, $0.baseAddress, $0.count)
          }
        } ?? nil
        DispatchQueue.main.async {
          defer { frameUse.close() }
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          if let scan { IOSAppE2E.recordOrdinaryViewingScanResult(scan) }
          #endif
          guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(admissionTicket), self.cameraAdmissions.isActive(admission),
                let scan, let value = self.sharedSpends.acceptFrame(scan, handle: handle),
                let response = Self.jsonData(value),
                IOSQrCameraResponse.classify(response) != .invalid else {
            self.releaseCamera(admission)
            completion(IOSQrCameraResponse.error("camera_native")); return
          }
          completion(response)
        }
      }
      return
    }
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
        defer { frameUse.close() }
        completion(IOSQrCameraResponse.error("camera_invalid_frame"))
      }
      return
    }
    guard cameraAdmissions.isActive(admission), cameraCanStart(handle), let ticket = lifecycleGate.ticketIfActive() else {
      DispatchQueue.main.async {
        defer { frameUse.close() }
        completion(IOSQrCameraResponse.error("camera_inactive"))
      }
      return
    }

    let admissionTicket = rustAdmission.ticket()
    rustQueue.async {
      let response: Data? = self.rustAdmission.dispatch(admissionTicket) {
        guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket), self.cameraAdmissions.isActive(admission) else { return nil }
        return Self.callRust(payload)
      } ?? nil
      DispatchQueue.main.async {
        defer { frameUse.close() }
        guard frameUse.isCurrent, self.lifecycleGate.isCurrent(ticket),
              self.rustAdmission.isCurrent(admissionTicket), self.cameraAdmissions.isActive(admission),
              self.cameraCanStart(handle) else {
          completion(IOSQrCameraResponse.error("camera_inactive"))
          return
        }
        guard let response,
              response.count <= IOSQrCameraResponse.maximumBytes,
              IOSQrCameraResponse.classify(response) != .invalid
        else {
          self.releaseCamera(admission)
          completion(IOSQrCameraResponse.error("camera_native"))
          return
        }
        guard let value = try? JSONSerialization.jsonObject(with: response) as? [String: Any] else {
          self.releaseCamera(admission)
          completion(IOSQrCameraResponse.error("camera_native")); return
        }
        if value["ok"] as? Bool == true {
          guard value["handle"] as? String == handle else {
            self.releaseCamera(admission)
            completion(IOSQrCameraResponse.error("camera_native")); return
          }
          if IOSQrCameraResponse.classify(response) == .terminal {
            let committed: Bool
            if self.reviewScans.ownsHandle(handle) {
              guard let profile = self.reviewScans.profile(for: handle),
                    let binding = IOSVaultReviewBinding.fromCompleted(
                      value, handle: handle, profile: profile
                    ) else {
                self.reviewScans.cancelHandle(handle)
                completion(IOSQrCameraResponse.error("camera_native")); return
              }
              committed = self.reviewScans.completeReview(handle, binding: binding) { self.cameraAdmissions.complete(admission) }
            } else { committed = self.cameraAdmissions.complete(admission) }
            guard committed else { completion(IOSQrCameraResponse.error("camera_inactive")); return }
          }
        } else { self.releaseCamera(admission) }
        completion(response)
      }
    }
  }

  var canRequestCameraPermission: Bool {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { return false }
    return cameraAuthorized || (!custodyUnavailable && !cameraAdmissions.hasOwner)
  }

  func requestCameraPermission(reply: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { reply(.failure(.inactive)); return }
    let status = cameraAuthorizationStatus
    if status == .authorized { reply(.success(true)); return }
    guard !custodyUnavailable, !cameraAdmissions.hasOwner else { reply(.failure(.busy)); return }
    do {
      try cameraPermission.request({ completed in
        switch status {
        case .authorized: completed(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video, completionHandler: completed)
        case .denied, .restricted: completed(false)
        @unknown default: completed(false)
        }
      }, waitForForegroundReturn: status == .notDetermined) { granted in
        guard self.lifecycleGate.ticketIfActive() != nil else { reply(.failure(.inactive)); return }
        if granted { reply(.success(true)); return }
        switch self.cameraAuthorizationStatus {
        case .denied, .restricted: reply(.success(false))
        default: reply(.failure(.unavailable))
        }
      }
    } catch { reply(.failure((error as? IOSVaultFailure) ?? .unavailable)) }
  }

  private func cameraCanStart(_ handle: String) -> Bool {
    guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized, !vault.isBusy,
          !vault.hasCleanupFault, !recoveryAdmission.unavailable, !phraseAdmission.unavailable, !passphraseAdmission.unavailable, !hasAccountReveal else { return false }
    guard !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault else { return false }
    if addressScans.hasOwner { return addressScans.allowsCamera(handle) }
    if unifiedScans.ownsHandle(handle) { return unifiedScans.allowsCamera(handle) }
    if signingRounds.ownsHandle(handle) { return signingRounds.allowsCamera(handle) }
    if sharedSpends.hasOwner { return sharedSpends.allowsCamera(handle) }
    return !reviewScans.hasOwner || reviewScans.allowsCamera(handle)
  }

  func reserveCamera(viewId: Int64, handle: String) -> IOSCameraAdmission? {
    precondition(Thread.isMainThread)
    guard cameraCanStart(handle) else { return nil }
    return cameraAdmissions.reserve(viewId: viewId, handle: handle)
  }

  private func cameraStorageOwner(_ handle: String) -> IOSVaultStorageGate.Owner? {
    unifiedScans.storageOwner(for: handle) ?? signingRounds.storageOwner(for: handle) ?? sharedSpends.storageOwner(for: handle) ?? reviewScans.storageOwner(for: handle) ?? addressScans.storageOwner(for: handle) ?? genericWork.storageOwner(for: handle)
  }

  func acquireCameraUse(_ admission: IOSCameraAdmission) -> IOSVaultStorageGate.Use? {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission), cameraCanStart(admission.handle),
          let root = cameraStorageOwner(admission.handle) else { return nil }
    return try? root.acquireUse()
  }

  func attachCamera(
    _ admission: IOSCameraAdmission,
    close: @escaping () -> Void,
    prepareTransfer: ((IOSCameraAdmission) -> (() -> Bool)?)? = nil,
    transferPreflight: ((IOSCameraAdmission) -> Bool)? = nil,
    transferred: ((IOSCameraAdmission) -> Void)? = nil,
    terminalClose: ((@escaping (Bool) -> Void) -> Void)? = nil,
    releaseCaptureRoot: ((IOSStableCaptureIdentity) -> Bool)? = nil
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraCanStart(admission.handle) else { return false }
    return cameraAdmissions.attach(
      admission, close: close, prepareTransfer: prepareTransfer,
      transferPreflight: transferPreflight,
      transferred: transferred,
      terminalClose: terminalClose,
      releaseCaptureRoot: releaseCaptureRoot)
  }

  func unifiedCaptureSource(_ admission: IOSCameraAdmission) -> IOSCaptureConsumer? {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return nil }
    return unifiedScans.captureSource(for: admission)
  }

  func installUnifiedCapture(
    _ record: IOSCaptureCleanupRecord,
    admission: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.installCapture(record, admission: admission)
  }

  @discardableResult
  func failUnifiedCaptureInstallation(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.quarantine(admission) else { return false }
    return unifiedScans.captureInstallationFailed(admission)
  }

  @discardableResult
  func quarantineUnifiedCapture(_ admission: IOSCameraAdmission) -> Bool {
    return cameraAdmissions.quarantine(admission)
  }

  @discardableResult
  func reportUnifiedCaptureCleanupFailure(
    _ record: IOSCaptureCleanupRecord
  ) -> Bool {
    precondition(Thread.isMainThread)
    return unifiedScans.captureCleanupFailed(record)
  }

  func prepareUnifiedAddressCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.prepareTerminalAddressCapture(admission)
  }

  func closeUnifiedCamera(
    _ admission: IOSCameraAdmission,
    completion: @escaping (IOSUnifiedCaptureStop?) -> Void
  ) -> Bool {
    precondition(Thread.isMainThread)
    return cameraAdmissions.closeUnified(admission) { stopped in
      guard stopped else {
        completion(nil)
        return
      }
      completion(IOSUnifiedCaptureStop(handle: admission.handle, admission: admission))
    }
  }

  func canStartCamera(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return cameraAdmissions.isActive(admission) && cameraCanStart(admission.handle)
  }

  /// Read-only presentation metadata. This never grants camera ingress/work,
  /// authentication, ownership, acceptance, hidden receipts or cleanup authority.
  func isCameraPresentationCurrent(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return lifecycleGate.ticketIfActive() != nil && accountDisplayIsSafe &&
      cameraAdmissions.isActive(admission) && cameraStorageOwner(admission.handle)?.isCurrent == true
  }

  func canAcceptTransferredCamera(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return source.purpose == .unified && selected.purpose == .requestReview &&
      source.token == selected.token && source.viewId == selected.viewId &&
      source.generation == selected.generation && source.handle != selected.handle &&
      cameraAdmissions.isActive(source) && cameraCanStart(selected.handle)
  }

  func shouldRetainPausedUnifiedCamera(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return admission.purpose == .unified && cameraAdmissions.isActive(admission) &&
      unifiedScans.canPauseCamera(admission.handle)
  }

  func confirmAddressCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return admission.purpose == .receiveAddress && addressScans.cameraStopped(admission.handle)
  }

  func confirmSharedSpendCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    if admission.purpose == .requestReview, signingRounds.ownsHandle(admission.handle),
       let token = signingRounds.token(for: admission.handle) {
      let native = rustAdmission.transition { vault_round_camera_stopped(token) }
      return signingRounds.cameraStopped(handle: admission.handle, result: native) {
        if self.unifiedScans.selectedCaptureClosed(handle: admission.handle) {
          return true
        }
        return self.cameraAdmissions.complete(admission)
      }
    }
    guard admission.purpose == .requestReview, sharedSpends.ownsHandle(admission.handle),
          let token = Self.nativeToken(admission.handle) else { return false }
    let status = rustAdmission.transition { vault_spend_camera_stopped(token) }
    return sharedSpends.cameraStopped(handle: admission.handle, nativeStatus: status) {
      cameraAdmissions.complete(admission)
    }
  }

  func registerScanPreviewCameraWork(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    let id = admission.purpose == .unified ? unifiedScans.currentId : signingRounds.id(for: admission.handle)
    // This handoff belongs to unified intake and its selected signing route.
    guard let id else { return true }
    return scanPreviewPresentation.registerCameraWork(id: id, admission: admission)
  }

  func scanPreviewCameraClosing(_ admission: IOSCameraAdmission) {
    scanPreviewPresentation.cameraClosing(admission)
  }

  func retainScanPreviewCameraForSelection(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.retainCameraWorkForSelection(admission)
  }

  func unifiedCandidateRequiresTerminalClose(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.candidateRequiresTerminalClose(admission)
  }

  func confirmUnifiedCameraFenced(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.isActive(admission) else { return false }
    return unifiedScans.cameraFenced(admission)
  }

  func scanPreviewCameraTransferred(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.transferCameraWork(source, to: selected)
  }

  func canTransferScanPreviewCamera(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    return scanPreviewPresentation.canTransferCameraWork(source, to: selected)
  }

  func scanPreviewCameraDrained(_ admission: IOSCameraAdmission) {
    scanPreviewPresentation.cameraDrained(admission)
    if !requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
  }

  func confirmUnifiedCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return unifiedScans.cameraStopped(admission)
  }

  @discardableResult
  func rejectSharedSpendCameraResource(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    if admission.purpose == .requestReview, cameraAdmissions.isActive(admission),
       lifecycleGate.ticketIfActive() != nil, signingRounds.ownsHandle(admission.handle),
       let id = signingRounds.id(for: admission.handle) {
      _ = signingRounds.cancelScan(id: id, handle: admission.handle)
      return true
    }
    guard admission.purpose == .requestReview,
          cameraAdmissions.isActive(admission),
          lifecycleGate.ticketIfActive() != nil,
          sharedSpends.ownsHandle(admission.handle) else { return false }
    return sharedSpends.rejectResourceLimit(handle: admission.handle)
  }

  func releaseCamera(_ admission: IOSCameraAdmission) {
    precondition(Thread.isMainThread)
    let selected = unifiedScans.ownsSelectedCapture(handle: admission.handle)
    guard IOSUnifiedSelectedCameraAdmission.release(
      admission, ownsSelectedCapture: selected, registry: cameraAdmissions
    ) else { return }
    if unifiedScans.ownsHandle(admission.handle) {
      unifiedScans.cancelHandle(admission.handle)
    } else if signingRounds.ownsHandle(admission.handle) {
      if let id = signingRounds.id(for: admission.handle) {
        _ = signingRounds.cancelScan(id: id, handle: admission.handle)
      }
    } else if sharedSpends.ownsHandle(admission.handle) {
      // The platform view disappeared before its physical-stop acknowledgement.
      if let id = sharedSpends.id(for: admission.handle) { _ = sharedSpends.cancel(id: id) }
    } else if reviewScans.ownsHandle(admission.handle) { reviewScans.cancelHandle(admission.handle) }
    else if addressScans.ownsHandle(admission.handle) { addressScans.cancelHandle(admission.handle) }
    else if let token = Self.nativeToken(admission.handle) {
      let status = rustAdmission.transition { vault_native_cancel_handle(token) }
      let released = [UInt32(0), 2, 5].contains(status)
      genericWork.interrupt(verified: released)
      if !released { recoveryAdmission.latchFault() }
    }
  }

  @discardableResult
  func cancelUnifiedCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard admission.purpose == .unified,
          cameraAdmissions.isActive(admission),
          unifiedScans.ownsHandle(admission.handle) else { return false }
    unifiedScans.cancelHandle(admission.handle)
    return true
  }

  @discardableResult
  func cancelUnifiedSelectedCapture(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard admission.purpose == .requestReview,
          cameraAdmissions.isActive(admission),
          unifiedScans.ownsSelectedCapture(handle: admission.handle),
          let id = signingRounds.id(for: admission.handle) else { return false }
    _ = signingRounds.cancelScan(id: id, handle: admission.handle)
    return true
  }

  private func closeGenericCamera() {
    guard genericWork.hasOwner else { return }
    let verified = rustAdmission.transition { resetGenericNative() }
    cameraAdmissions.invalidate()?()
    genericWork.interrupt(verified: verified)
    if !verified { recoveryAdmission.latchFault() }
  }

  func configure(messenger: FlutterBinaryMessenger, presenter: @escaping () -> UIViewController?) {
    _ = qrAutoClose.read()
    bootstrapOneTimeAddressVerification()
    recoveryPresentationSource = presenter
    vault.installSelectedReauthorization { [weak self] request, completion in
      guard let self else { completion(.failure(.cancelled)); return }
      self.beginSelectedReauthorization(request, completion: completion)
    }
    let window: () -> UIWindow? = { [weak self] in
      self?.recoveryPresentationSource().flatMap { $0.viewIfLoaded?.window }
    }
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let effects = IOSSceneQrPresentationEffects(window: window, idle: idlePreferences) { observation in
      switch observation {
      case .began(let boostBrightness):
        IOSAppE2E.recordPresentationSnapshot(
          action: "effectsBegin", boostBrightnessRequested: boostBrightness)
      case .ended:
        IOSAppE2E.recordPresentationSnapshot(action: "effectsEnd")
      }
    }
    #else
    let effects = IOSSceneQrPresentationEffects(window: window, idle: idlePreferences)
    #endif
    qrPresentation = IOSQrPresentationController(effects: effects)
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
    scanPreviewPresentation.clearAll()
    qrPreferenceEpoch &+= 1
    qrAutoClose.cancelAll()
    // Close the admission gate before waiting on the Rust queue. A nativeCall
    // already queued for the old generation will be rejected before dispatch.
    lifecycleGate.didBecomeInactive()
    multiWalletForegroundResumePending = false
    let qrRevoked = qrPresentation?.revokeAll() == true
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if qrRevoked { IOSAppE2E.recordPresentationSnapshot(action: "background") }
    else { IOSAppE2E.recordPresentationBackgroundIfPending() }
    #endif
    cameraPermission.interrupt()
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = phraseAdmission.unavailable || passphraseAdmission.unavailable || reviewScans.hasOwner || reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault || signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault || cameraAdmissions.hasOwner
    let unifiedRequest = unifiedScans.ownsSelected(.request)
    let unifiedAddress = unifiedScans.ownsSelected(.address)
    revokeUnifiedScan()
    reviewScans.interrupt()
    sharedSpends.interrupt()
    if !unifiedRequest { signingRounds.interrupt() }
    if !unifiedAddress { addressScans.interrupt() }
    closeGenericCamera()
    revokeAccountDisplay(cancelPending: true)
    recoveryPresenter?.interrupt()
    selectedReauthorizationFlow?.cancel()
    phrasePresenter?.interrupt()
    passphrasePresenter?.close()
    // Invalidate protected retrieval before waiting on Rust. Authentication runs
    // on its own worker, so this queue never waits on a Keychain prompt.
    vault.didEnterBackground(allowIdleReset: !externalOwner)
    lockMultiWalletAfterBackground()
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let recordSigningRoundBackgroundDrain = {
      var passphraseContext = vault_passphrase_context_status()
      let passphraseContextStatus = passphraseContext.status
      let passphraseContextKind = passphraseContext.kind
      withUnsafeMutableBytes(of: &passphraseContext) {
        _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
      }
      IOSAppE2E.recordSigningRoundBackgroundDrain(
        ownerPresent: self.signingRounds.hasOwner,
        cleanupFault: self.signingRounds.hasCleanupFault,
        passphraseContextStatus: passphraseContextStatus,
        passphraseContextKind: passphraseContextKind)
    }
    if IOSAppE2E.waitsForSigningRoundBackgroundDrain {
      vault.cancel { _ in
        recordSigningRoundBackgroundDrain()
        IOSAppE2E.postSigningRoundBackgroundDrainComplete()
      }
    } else {
      recordSigningRoundBackgroundDrain()
    }
    #endif
  }

  func willResignActive() {
    scanPreviewPresentation.clearAll()
    cameraPermission.willResignActive()
    lifecycleGate.didBecomeInactive()
    multiWalletForegroundResumePending = false
    let qrRevoked = qrPresentation?.revokeAll() == true
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if qrRevoked { IOSAppE2E.recordPresentationSnapshot(action: "inactive") }
    #endif
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = phraseAdmission.unavailable || passphraseAdmission.unavailable || reviewScans.hasOwner || reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault || signingRounds.hasOwner || signingRounds.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault || cameraAdmissions.hasOwner
    revokeAccountDisplay(cancelPending: false)
    // Temporary inactivity (for example Control Center) keeps native setup
    // behind the privacy cover. Actual background retires it in resetSensitiveState().
    closeGenericCamera()
    vault.willResignActive(allowIdleReset: !externalOwner)
    phrasePresenter?.willResignActive()
    passphrasePresenter?.willResignActive()
    reviewScans.interruptForTransientInactive()
    // SceneDelegate's opaque cover conceals a transient inactive interval.
    // Actual background still retires these owners in didEnterBackground().
    if !unifiedScans.ownsSelected(.address) {
      addressScans.interrupt()
    }
    unifiedScans.didBecomeInactive()
  }

  func didBecomeActive() {
    lifecycleGate.didBecomeActive()
    guard !multiWalletBackgroundLockPending else {
      multiWalletForegroundResumePending = true
      startMultiWalletBackgroundLockAttemptIfIdle()
      return
    }
    resumeCustodyAfterBackgroundLock()
  }

  private func resumeCustodyAfterBackgroundLock() {
    precondition(Thread.isMainThread)
    vault.didBecomeActive()
    phrasePresenter?.didBecomeActive()
    cameraPermission.didBecomeActive()
    NotificationCenter.default.post(name: Self.custodyResumed, object: nil)
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    IOSAppE2E.verifySigningRoundBackgroundDrainOnForeground()
    #endif
  }

  func revokeAccountDisplay(cancelPending: Bool) {
    precondition(Thread.isMainThread)
    let revokedId = accountDisplayId ?? (cancelPending ? accountRevealId : nil)
    if let revokedId { _ = qrPresentation?.end(id: revokedId) }
    if cancelPending, let id = accountRevealId { beginAccountCleanup(id) }
    if let revokedId {
      channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "account", "id": revokedId])
    }
  }

  func revokePrivatePresentation() {
    revokePrivatePresentation(closePhrase: true)
  }

  /// A capture-trait transition may arrive during the exact phrase OS handoff.
  /// Every other private owner retains its existing strict interruption policy.
  func captureProtectionChanged() {
    revokePrivatePresentation(closePhrase: false)
    phrasePresenter?.captureProtectionChanged()
  }

  private func revokePrivatePresentation(closePhrase: Bool) {
    scanPreviewPresentation.clearAll()
    precondition(Thread.isMainThread)
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let unifiedRequest = unifiedScans.ownsSelected(.request)
    let unifiedAddress = unifiedScans.ownsSelected(.address)
    revokeUnifiedScan()
    reviewScans.interrupt()
    sharedSpends.interrupt()
    if !unifiedRequest { signingRounds.interrupt() }
    if !unifiedAddress { addressScans.interrupt() }
    revokeAccountDisplay(cancelPending: true)
    if closePhrase { phrasePresenter?.close() }
    passphrasePresenter?.close()
  }

  private func revokeUnifiedScan() {
    guard let id = unifiedScans.currentId else { return }
    channel?.invokeMethod(
      "privacyRevoked",
      arguments: ["version": 1, "kind": "unifiedScan", "id": id])
    unifiedScans.interrupt()
  }

  private func beginAccountCleanup(_ id: String) {
    let root = accountStorageOwner
    accountRevealId = nil
    accountCleanup.reserve(id)
    vault.cancel { cleanup in
      if case .failure = cleanup { root?.block(); self.recoveryAdmission.latchFault() }
      self.accountCleanup.finish(id, cleanup)
    }
  }

  private func expireAccountDisplay(_ id: String, deadline: TimeInterval) {
    let expiry = DispatchWorkItem { [weak self] in
      guard let self, self.accountDisplayId == id else { return }
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
      self.revokeAccountDisplay(cancelPending: false)
    }
    accountDisplayExpiry = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - IOSMonotonicClock.now()), execute: expiry)
  }

  private var accountDisplayIsSafe: Bool {
    #if DEBUG
    if let testPresentationSafe { return testPresentationSafe() }
    #endif
    guard let view = recoveryPresentationSource()?.viewIfLoaded,
          let scene = view.window?.windowScene, scene.activationState == .foregroundActive else { return false }
    if #available(iOS 17.0, *) { return view.traitCollection.sceneCaptureState == .inactive }
    return !scene.screen.isCaptured
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "notePresentationActivity" {
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid presentation activity.")); return
      }
      if UIApplication.shared.applicationState == .active { idlePreferences.noteUserActivity() }
      result(["version": 1, "status": "noted"])
      return
    }
    bootstrapOneTimeAddressVerification()
    if IOSApplicationSettingsLauncher.route(call, open: { url, completion in
      UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }, result: result) { return }
    if !qrPreferencePolicyReady && [
      "startSigningScan", "startVaultReviewScan", "startVaultMultipleRecipientReviewScan",
      "startVaultIndependentTransactionBatchReviewScan", "startVaultAddressScan", "startUnifiedScan", "revealAccount", "nativeCall",
    ].contains(call.method) {
      result(Self.flutterError(code: "qr_preference_unavailable", message: "Check the QR setting before trying again.")); return
    }
    if qrPreferenceRequestId != nil &&
        !["qrAutoCloseRead", "qrAutoCloseSet", "qrAutoCloseCancel", "appVersion"].contains(call.method) {
      result(Self.flutterError(code: "vault_busy", message: "Finish changing the QR setting first.")); return
    }
    if handleSelectedWalletAvatar(call, result: result) { return }
    switch call.method {
    case "readScreenLockAdvice":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid connection settings request.")); return
      }
      result(IOSScreenLockAdvice.read())
    case let method where Self.handlesAppAppearanceMethod(method):
      guard let command = IOSAppAppearanceCommand.parse(method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid appearance setting.")); return
      }
      let store = IOSAppAppearanceStore.shared
      if case .write(let theme) = command {
        guard store.write(theme) else {
          result(Self.flutterError(code: "app_appearance_unavailable", message: "Theme could not be saved.")); return
        }
      }
      store.applyToWindows()
      result(["version": 1, "theme": store.read().rawValue])
    case "startUnifiedScan":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments), let purpose = request.purpose else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault,
            !sharedSpends.hasCleanupFault, !signingRounds.hasCleanupFault,
            !addressScans.hasCleanupFault, !unifiedScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault,
            !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Unified scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        let code = lifecycleGate.ticketIfActive() == nil || !accountDisplayIsSafe
          ? "vault_inactive" : "vault_camera_permission"
        result(Self.flutterError(code: code, message: "Private camera is unavailable now.")); return
      }
      switch unifiedScans.start(id: request.id, purpose: purpose) {
      case .success(let value): result(value)
      case .failure(let failure):
        result(Self.flutterError(code: failure.channelCode, message: "Unified scan did not start."))
      }
    case "adoptUnifiedScan":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified scan acknowledgement.")); return
      }
      unifiedScans.acknowledgeHidden(request) { outcome in
        switch outcome {
        case .success(let value):
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordUnifiedHiddenForE2E(value)
          #endif
          result(value)
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Unified scan handoff did not complete."))
        }
      }
    case "readSelectedScanState", "consumeSelectedScanState":
      guard let request = IOSSelectedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid selected scan observation.")); return
      }
      if request.method == .read {
        result(unifiedScans.readSelected(request))
      } else if let value = unifiedScans.consumeSelected(request) {
        result(value)
      } else {
        result(Self.flutterError(code: "vault_cancelled", message: "Selected scan is no longer current."))
      }
    case "acknowledgeUnifiedScanSelection":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified selection acknowledgement.")); return
      }
      switch unifiedScans.acknowledgeSelection(request) {
      case .success(let value):
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSAppE2E.recordUnifiedSelectionForE2E()
        #endif
        result(value)
      case .failure(let failure):
        result(Self.flutterError(code: failure.channelCode, message: "Unified selection was not current."))
      }
    case "acknowledgeScanPresentation":
      guard let command = IOSScanPresentationCommand.parse(call.arguments),
            lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid scan presentation.")); return
      }
      let ready = command.selection == "request"
        ? signingRounds.isPresentationReady(id: command.id, handle: command.handle)
        : addressScans.isPresentationReady(id: command.id, handle: command.handle)
      guard (ready || unifiedScans.hasRetainedPresentationCleanup(command)),
            unifiedScans.acknowledgePresentation(command) else {
        result(Self.flutterError(code: "vault_cancelled", message: "Scan presentation is no longer current.")); return
      }
      let value: [String: Any] = ["version": 1, "id": command.id, "handle": command.handle,
                                  "selection": command.selection, "status": "hidden"]
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      IOSAppE2E.recordSourcePartRootAcknowledgement(value)
      #endif
      result(value)
    case "cancelUnifiedScan":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified scan cancellation.")); return
      }
      result(unifiedScans.cancel(request))
    case "acknowledgeUnifiedScanCancelledHidden":
      guard let request = IOSUnifiedScanCommand.parse(
        method: call.method, arguments: call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid unified cleanup acknowledgement.")); return
      }
      unifiedScans.acknowledgeCancelledHidden(request) { outcome in
        switch outcome {
        case .success(let value):
          if !self.requiresPrivacyCover {
            NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
          }
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordSourcePartRootAcknowledgement(value)
          #endif
          result(value)
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Unified cleanup was not confirmed."))
        }
      }
    case "oneTimeAddressVerificationRead":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid experimental setting read.")); return
      }
      result(Self.oneTimeAddressVerificationResponse(oneTimeAddressVerification.read()))
    case "oneTimeAddressVerificationSet":
      guard let enabled = IOSPresentationRequest.oneTimeAddressVerificationSet(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid experimental setting write.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Return to the app before changing this setting.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner, !genericWork.hasOwner,
            qrPreferenceRequestId == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Finish the current task before changing this setting.")); return
      }
      // Main-thread owners cannot enter while this synchronous transaction holds
      // the same Rust admission barrier used by disclosure and signing work.
      let observation = rustAdmission.withPolicyBarrier { oneTimeAddressVerification.set(enabled) }
      result(Self.oneTimeAddressVerificationResponse(observation))
    case "qrAutoCloseRead":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR setting read.")); return
      }
      result(Self.qrPreferenceResponse(qrAutoClose.read()))
    case "qrAutoCloseSet":
      guard let value = call.arguments as? [String: Any],
            Set(value.keys) == ["version", "id", "enabled", "expectedRevision"],
            value["version"] as? Int == 1,
            let id = value["id"] as? String,
            let enabled = value["enabled"] as? NSNumber, CFGetTypeID(enabled) == CFBooleanGetTypeID(),
            let revision = value["expectedRevision"] as? NSNumber,
            CFGetTypeID(revision) != CFBooleanGetTypeID(), revision.int64Value >= 0,
            revision.doubleValue == Double(revision.int64Value),
            lifecycleGate.ticketIfActive() != nil,
            qrPreferenceRequestId == nil || qrPreferenceRequestId == id,
            !hasPrivatePresentation, !cameraAdmissions.hasOwner, !genericWork.hasOwner, !vault.isBusy else {
        result(Self.flutterError(code: "qr_preference_unavailable", message: "The QR setting is unavailable now.")); return
      }
      do {
        _ = try IOSQrAutoCloseDisableIntent(id: id, expectedRevision: revision.uint64Value,
                                          foregroundEpoch: qrPreferenceEpoch)
        qrPreferenceRequestId = id
        try qrAutoClose.set(id: id, enabled: enabled.boolValue, expectedRevision: revision.uint64Value,
                            foregroundEpoch: qrPreferenceEpoch) { [weak self] outcome in
          guard let self else { return }
          if self.qrPreferenceRequestId == id { self.qrPreferenceRequestId = nil }
          var reply = Self.qrPreferenceResponse(outcome.publication)
          reply["id"] = id
          reply["outcome"] = String(describing: outcome.outcome)
          result(reply)
        }
      } catch {
        if qrPreferenceRequestId == id { qrPreferenceRequestId = nil }
        result(Self.flutterError(code: "qr_preference_unavailable", message: "The QR setting could not be changed."))
      }
    case "qrAutoCloseCancel":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR setting cancellation.")); return
      }
      let outcome = qrAutoClose.cancel(id: id)
      result(["version": 1, "status": outcome == .closed ? "closed" : "absent"])
    case "appVersion":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "App version takes no arguments.")); return
      }
      result(IOSAppVersionMetadata.payload(
        name: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
        supportedNetworkUpgrade: IOSAppVersionMetadata.supportedUpgrade()))
    case "launchVaultRetirement", "cancelVaultRetirement":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet removal request.")); return
      }
      if call.method == "cancelVaultRetirement" {
        guard let flow = walletAttempt, case .delete? = walletAttemptKind,
              walletAttemptRequestId == id else {
          result(["version": 1, "id": id, "status": "absent"])
          return
        }
        flow.cancelReporting { outcome in
          switch outcome {
          case .success(let attempt) where attempt.outcome == .ok:
            self.qrPresentation?.revokeAll()
            self.responseDisplayId = nil
            self.accountDisplayId = nil
            result(["version": 1, "id": id, "status": "removed"])
          case .success(let attempt):
            let failure = IOSMultiWalletStore.failure(for: attempt.outcome)
            result(Self.flutterError(code: failure.channelCode,
              message: "The selected wallet was not removed."))
          case .failure(.cancelled):
            result(["version": 1, "id": id, "status": "cancelled"])
          case .failure(let failure):
            result(Self.flutterError(code: failure.channelCode,
              message: "The selected wallet was not removed."))
          }
        }
        return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault,
            !custodyUnavailable, !cameraAdmissions.hasOwner, !genericWork.hasOwner,
            let presenter = recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet removal is unavailable now.")); return
      }
      let selectedName: String
      do { selectedName = try multiWallet.selectedPresentation().name }
      catch {
        result(Self.flutterError(code: "vault_storage", message: "The selected wallet is unavailable.")); return
      }
      beginWalletAttempt(
        kind: .delete, purpose: .delete, requestId: id,
        walletName: selectedName, from: presenter
      ) { outcome in
        switch outcome {
        case .success(let attempt) where attempt.outcome == .ok:
          self.qrPresentation?.revokeAll()
          self.responseDisplayId = nil
          self.accountDisplayId = nil
          result(["version": 1, "id": id, "status": "removed"])
        case .success(let attempt):
          let failure = IOSMultiWalletStore.failure(for: attempt.outcome)
          result(Self.flutterError(code: failure.channelCode,
            message: "The selected wallet was not removed."))
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode,
            message: "The selected wallet was not removed."))
        }
      }
    case "launchVaultPasscodeChange", "cancelVaultPasscodeChange":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passcode change request.")); return
      }
      if call.method == "cancelVaultPasscodeChange" {
        guard let flow = walletPasscodeChange,
              walletPasscodeChangeRequestId == id else {
          result(["version": 1, "id": id, "status": "cancelled"]); return
        }
        flow.cancelReporting { outcome in
          switch outcome {
          case .success:
            result(["version": 1, "id": id, "status": "changed"])
          case .failure(.cancelled):
            result(["version": 1, "id": id, "status": "cancelled"])
          case .failure(let failure):
            result(Self.flutterError(code: failure.channelCode,
              message: "Passcode change did not complete."))
          }
        }
        return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault,
            !addressScans.hasCleanupFault, !recoveryAdmission.hasFault,
            !phraseAdmission.hasFault, !passphraseAdmission.hasFault,
            !custodyUnavailable, !cameraAdmissions.hasOwner, !genericWork.hasOwner,
            let presenter = recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_busy", message: "Passcode change is unavailable now.")); return
      }
      beginWalletPasscodeChange(requestId: id, from: presenter) { outcome in
        switch outcome {
        case .success:
          result(["version": 1, "id": id, "status": "changed"])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Passcode change did not complete."))
        }
      }
    case "lockVaultWallet":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet lock request.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, !custodyUnavailable,
            !hasPrivatePresentation, !cameraAdmissions.hasOwner, !genericWork.hasOwner,
            walletAttempt == nil, walletPasscodeChange == nil,
            responseDisplayId == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
      }
      let deadline = IOSMonotonicClock.now() + 120
      func lockAfterDrain() {
        self.rustQueue.async {
          do {
            try self.multiWallet.lock()
            DispatchQueue.main.async { result(["version": 1, "status": "locked"]) }
          } catch IOSVaultFailure.busy where IOSMonotonicClock.now() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { lockAfterDrain() }
          } catch {
            let failure = (error as? IOSVaultFailure) ?? .storage
            DispatchQueue.main.async {
              result(Self.flutterError(
                code: failure.channelCode, message: "Wallet lock did not complete."))
            }
          }
        }
      }
      lockAfterDrain()
    case "startVaultAddressScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Address scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private camera is unavailable now.")); return
      }
      addressScans.start(id: id) { completion in
        switch completion {
        case .success(let accepted):
          guard let lifetime = accepted.lifetime.channelValue(now: IOSMonotonicClock.now()) else {
            result(Self.flutterError(code: "vault_expired", message: "Scan expired. Start a new scan.")); return
          }
          result(["version": 1, "id": id, "handle": accepted.handle, "lifetime": lifetime])
        case .failure(let failure): result(Self.flutterError(code: failure.channelCode, message: "Address scan did not complete."))
        }
      }
    case "verifyVaultAddress":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address verification.")); return
      }
      addressScans.verify(id: id) { completion in
        switch completion {
        case .success(let verification): result(["version": 2, "id": id, "verification": verification])
        case .failure(let failure): result(Self.flutterError(code: failure.channelCode, message: "Address verification did not complete."))
        }
      }
    case "cancelVaultAddressScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address cancellation.")); return
      }
      let status = addressScans.cancel(id: id) ? "revoked" : "absent"
      completeUnifiedSelectedCleanup(.address, id: id) { closed in
        if closed {
          result(["version": 1, "status": status])
        } else {
          result(Self.flutterError(
            code: IOSVaultFailure.storage.channelCode,
            message: "Private address closure was not confirmed."))
        }
      }
    case "acknowledgeVaultAddressScanHidden":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid hidden acknowledgement.")); return
      }
      guard !unifiedScans.hasSelectedCleanup(.address, id: id) else {
        result(Self.flutterError(
          code: IOSVaultFailure.storage.channelCode,
          message: "Private address closure was not confirmed.")); return
      }
      addressScans.acknowledgeHidden(id: id) { completion in
        switch completion {
        case .success(let closed):
          if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
          result(["version": 1, "status": closed ? "closed" : "absent"])
        case .failure(let failure): result(Self.flutterError(code: failure.channelCode, message: "Private address closure was not confirmed."))
        }
      }
    case "startVaultReviewScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid review scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Review scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe,
            cameraAuthorized else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private camera is unavailable now.")); return
      }
      reviewScans.start(id: id) { completion in
        switch completion {
        case .success(let accepted):
          guard let lifetime = accepted.lifetime.channelValue(now: IOSMonotonicClock.now()) else {
            result(Self.flutterError(code: "vault_expired", message: "Scan expired. Start a new scan.")); return
          }
          result(["version": 1, "id": id, "handle": accepted.handle, "lifetime": lifetime])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Review scan did not complete."))
        }
      }
    case "startSigningScan":
      guard let id = IOSSharedSpendRequest.id(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !sharedSpends.hasCleanupFault,
            !signingRounds.hasCleanupFault,
            !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.sharedSpendError(id: id, code: "storage")); return
      }
      let resuming = signingRounds.canStart(id: id)
      let otherCustodyUnavailable = vault.isBusy || storageGate.removalPending ||
        cameraPermission.isPending || recoveryAdmission.unavailable || phraseAdmission.unavailable ||
        passphraseAdmission.unavailable || hasAccountReveal || reviewScans.hasOwner ||
        reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault ||
        addressScans.hasOwner || addressScans.hasCleanupFault
      guard !otherCustodyUnavailable, !cameraAdmissions.hasOwner,
            (!signingRounds.hasOwner || resuming) else {
        result(Self.sharedSpendError(id: id, code: "busy")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        let code = lifecycleGate.ticketIfActive() == nil || !accountDisplayIsSafe
          ? "inactive" : "camera_permission"
        result(Self.sharedSpendError(id: id, code: code)); return
      }
      let root: IOSVaultStorageGate.Owner
      if let existing = signingRounds.reusableStorageOwner(id: id) { root = existing }
      else {
        do { root = try storageGate.reserveOwner() }
        catch { result(Self.sharedSpendError(id: id, code: "storage")); return }
      }
      var begin = rustAdmission.transition { vault_custody_round_scan_begin() }
      defer { withUnsafeMutableBytes(of: &begin.scan) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.scan) { $0.contains { $0 != 0 } }
      guard begin.status == 0, nonzero else {
        if !resuming { root.close() }
        let code = begin.status == 4 ? "busy" : begin.status == 7 ? "unavailable" : "native"
        result(Self.sharedSpendError(id: id, code: code)); return
      }
      switch signingRounds.adopt(id: id, begin: begin, storageOwner: root) {
      case .failure(let failure):
        result(Self.sharedSpendError(id: id, failure: failure))
      case .success(let accepted):
        guard rustAdmission.transition({ cameraAdmissions.beginScan(accepted.handle, purpose: .requestReview) }) else {
          _ = signingRounds.cancelScan(id: id, handle: accepted.handle)
          result(Self.sharedSpendError(id: id, code: "busy")); return
        }
        guard signingRounds.activateKeepAwake(
          id: id, begin: { self.requestKeepAwake.begin(id: $0) }
        ) else {
          _ = signingRounds.cancelScan(id: id, handle: accepted.handle)
          result(Self.sharedSpendError(id: id, code: "busy")); return
        }
        guard let lifetime = accepted.lifetime.channelValue(now: IOSMonotonicClock.now()) else {
          _ = signingRounds.cancelScan(id: id, handle: accepted.handle)
          result(Self.sharedSpendError(id: id, code: "expired")); return
        }
        result([
          "version": 1, "id": id, "handle": accepted.handle,
          "phase": "scanning", "lifetime": lifetime,
          "stagedFinalCandidate": accepted.stagedFinalCandidate,
          "signingRound": true,
        ])
      }
    case "acknowledgeSigningScanHidden":
      guard let request = IOSSigningRoundRequest.acknowledgeHidden(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing scan acknowledgement.")); return
      }
      if sharedSpends.currentId == request.id {
        guard sharedSpends.owns(id: request.id, handle: request.handle) else {
          result(Self.sharedSpendError(id: request.id, failure: .cancelled)); return
        }
        sharedSpends.acknowledgeHidden(id: request.id, emitEvent: false) { completion in
          switch completion {
          case .success:
            switch self.sharedSpends.reviewReadyReply(id: request.id) {
            case .success(let value): result(value)
            case .failure(let failure):
              result(Self.sharedSpendError(id: request.id, failure: failure))
            }
          case .failure(let failure):
            result(Self.sharedSpendError(id: request.id, failure: failure))
          }
        }
        return
      }
      signingRounds.acknowledgeHidden(id: request.id, handle: request.handle) { completion in
        switch completion {
        case .success(let value):
          self.registerSigningRoundHiddenResult(value)
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordSourcePartSigningRoundReview(value)
          #endif
          result(value)
        case .failure(let failure):
          result(Self.sharedSpendError(id: request.id, failure: failure))
        }
      }
    case "finishSharedSpend":
      if let request = IOSSigningRoundRequest.finish(call.arguments) {
        guard scanPreviewPresentation.isAbsent(id: request.id) else {
          result(Self.sharedSpendError(id: request.id, failure: .busy)); return
        }
        signingRounds.finish(id: request.id, reviewId: request.reviewId, binding: request.binding) { completion in
          switch completion {
          case .failure(let failure):
            result(Self.sharedSpendError(
              id: request.id, failure: failure,
              diagnostic: self.signingRounds.diagnostic(id: request.id)))
          case .success(let response):
            self.responseDisplayId = response["displayId"] as? String
            result(response)
          }
        }
        return
      }
      guard let request = IOSSharedSpendRequest.finish(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid shared spend approval.")); return
      }
      guard scanPreviewPresentation.isAbsent(id: request.id) else {
        result(Self.sharedSpendError(id: request.id, failure: .busy)); return
      }
      sharedSpends.finish(id: request.id, binding: request.binding) { completion in
        switch completion {
        case .failure(let failure):
          result(Self.sharedSpendError(id: request.id, failure: failure))
        case .success(let response):
          self.responseDisplayId = response["displayId"] as? String
          result(response)
        }
      }
    case "sharedSpendResponseFrame":
      let routed = IOSSharedSpendResponseFrameRouter.route(
        call.arguments,
        signingRoundOwns: { self.signingRounds.ownsResponse(id: $0, displayId: $1) },
        signingRoundFrame: { id, displayId, index, completion in
          self.signingRounds.frame(
            id: id, displayId: displayId, index: index, completion: completion
          )
        },
        genericFrame: { self.sharedSpends.frame(id: $0, displayId: $1, index: $2) }
      ) { id, completion in
        switch completion {
        case .success(let frame): result(frame)
        case .failure(let failure): result(Self.sharedSpendError(
          id: id, failure: failure, diagnostic: self.signingRounds.diagnostic(id: id)))
        }
      }
      guard routed else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response frame request.")); return
      }
    case "cancelSigningScan":
      guard let request = IOSSigningRoundRequest.cancelScan(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing cancellation.")); return
      }
      let currentScan = signingRounds.id(for: request.handle) == request.id
      let ownsPresentation = scanPreviewPresentation.ownsRequestAssociation(
        id: request.id, selectedHandle: request.handle)
      let ownsUnifiedCapture = unifiedScans.ownsSelectedCapture(handle: request.handle)
      if sharedSpends.currentId == request.id {
        guard sharedSpends.owns(id: request.id, handle: request.handle) else {
          result(Self.sharedSpendError(id: request.id, failure: .cancelled)); return
        }
        sharedSpends.terminate(id: request.id) { completion in
          switch completion {
          case .success(let value):
            let revoked: [String: Any] = [
              "version": 1, "id": request.id,
              "status": value["status"] as? String == "closed" ? "revoked" : "absent",
            ]
            if ownsUnifiedCapture {
              self.completeUnifiedSelectedCleanup(.request, id: request.id) { closed in
                if closed { result(revoked) }
                else { result(Self.sharedSpendError(id: request.id, failure: .storage)) }
              }
            } else if ownsPresentation {
              self.scanPreviewPresentation.clearAndDrain(
                id: request.id, handle: request.handle
              ) { result(revoked) }
            } else { result(revoked) }
          case .failure(let failure):
            result(Self.sharedSpendError(id: request.id, failure: failure))
          }
        }
        return
      }
      switch signingRounds.cancelScan(id: request.id, handle: request.handle) {
      case .success(let value):
        if ownsUnifiedCapture {
          self.completeUnifiedSelectedCleanup(.request, id: request.id) { closed in
            if closed { result(value) }
            else { result(Self.sharedSpendError(id: request.id, failure: .storage)) }
          }
        } else if currentScan || ownsPresentation {
          scanPreviewPresentation.clearAndDrain(id: request.id, handle: request.handle) { result(value) }
        } else { result(value) }
      case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
      }
    case "cancelSharedSpendReview":
      guard let request = IOSSigningRoundRequest.cancelReview(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid shared spend review cancellation.")); return
      }
      if sharedSpends.currentId == request.id {
        sharedSpends.terminate(id: request.id) { completion in
          switch completion {
          case .success(let value):
            result([
              "version": 1, "id": request.id,
              "status": value["status"] as? String == "closed" ? "cancelled" : "absent",
              "retained": false,
            ])
          case .failure(let failure):
            result(Self.sharedSpendError(id: request.id, failure: failure))
          }
        }
        return
      }
      let alias = signingRounds.reviewScanAlias(id: request.id, reviewId: request.reviewId)
      switch signingRounds.cancelReview(id: request.id, reviewId: request.reviewId) {
      case .success(let value):
        if let alias {
          scanPreviewPresentation.clearAndDrain(id: request.id, handle: alias) { result(value) }
        } else { result(value) }
      case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
      }
    case "concealSharedSpendResponse":
      guard let request = IOSSigningRoundRequest.conceal(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response concealment.")); return
      }
      if sharedSpends.currentId == request.id {
        switch sharedSpends.concealResponse(id: request.id, displayId: request.displayId) {
        case .success(let value): result(value)
        case .failure(let failure):
          result(Self.sharedSpendError(id: request.id, failure: failure))
        }
        return
      }
      switch signingRounds.concealResponse(id: request.id, displayId: request.displayId) {
      case .success(let value): result(value)
      case .failure(let failure): result(Self.sharedSpendError(id: request.id, failure: failure))
      }
    case "redisplaySharedSpendResponse":
      guard let id = IOSSigningRoundRequest.id(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response redisplay.")); return
      }
      if sharedSpends.currentId == id {
        sharedSpends.redisplayResponse(id: id) { completion in
          switch completion {
          case .success(let value):
            self.responseDisplayId = value["displayId"] as? String
            result(value)
          case .failure(let failure):
            result(Self.sharedSpendError(id: id, failure: failure))
          }
        }
        return
      }
      signingRounds.redisplayResponse(id: id) { completion in
        switch completion {
        case .success(let value):
          self.responseDisplayId = value["displayId"] as? String
          result(value)
        case .failure(let failure): result(Self.sharedSpendError(
          id: id, failure: failure, diagnostic: self.signingRounds.diagnostic(id: id)))
        }
      }
    case "terminateSigningOperation":
      guard let id = IOSSigningRoundRequest.id(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid signing termination.")); return
      }
      if sharedSpends.currentId == id {
        sharedSpends.terminate(id: id) { completion in
          switch completion {
          case .success(let value):
            self.completeUnifiedSelectedCleanup(.request, id: id) { closed in
              if closed { result(value) }
              else { result(Self.sharedSpendError(id: id, failure: .storage)) }
            }
          case .failure(let failure):
            result(Self.sharedSpendError(id: id, failure: failure))
          }
        }
        return
      }
      signingRounds.terminate(id: id) { completion in
        switch completion {
        case .success(let value):
          self.completeUnifiedSelectedCleanup(.request, id: id) { closed in
            if closed {
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSourcePartSigningRoundTermination(value)
              #endif
              result(value)
            } else { result(Self.sharedSpendError(id: id, failure: .storage)) }
          }
        case .failure(let failure): result(Self.sharedSpendError(id: id, failure: failure))
        }
      }
    case "acknowledgeSharedSpendHidden":
      guard let request = IOSSharedSpendRequest.concealed(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid response concealment acknowledgement.")); return
      }
      sharedSpends.acknowledgeConcealed(
        id: request.id, displayId: request.displayId
      ) { completion in
        switch completion {
        case .success(let closed):
          if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
          result(["version": 1, "id": request.id, "status": closed ? "closed" : "absent"])
        case .failure(let failure):
          result(Self.sharedSpendError(id: request.id, failure: failure))
        }
      }
    case "startVaultMultipleRecipientReviewScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid multiple-recipient review scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Review scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private camera is unavailable now.")); return
      }
      reviewScans.start(id: id, profile: .multipleRecipientV1) { completion in
        switch completion {
        case .success(let accepted):
          guard let lifetime = accepted.lifetime.channelValue(now: IOSMonotonicClock.now()) else {
            result(Self.flutterError(code: "vault_expired", message: "Scan expired. Start a new scan.")); return
          }
          result([
          "version": 1, "id": id, "handle": accepted.handle, "lifetime": lifetime,
          "profile": IOSVaultReviewProfile.multipleRecipientV1.wireName,
        ])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Review scan did not complete."))
        }
      }
    case "startVaultIndependentTransactionBatchReviewScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid independent batch review scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Review scan is unavailable now.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private camera is unavailable now.")); return
      }
      reviewScans.start(id: id, profile: .independentTransactionBatchV1) { completion in
        switch completion {
        case .success(let accepted):
          guard let lifetime = accepted.lifetime.channelValue(now: IOSMonotonicClock.now()) else {
            result(Self.flutterError(code: "vault_expired", message: "Scan expired. Start a new scan.")); return
          }
          result([
          "version": 1, "id": id, "handle": accepted.handle, "lifetime": lifetime,
          "profile": IOSVaultReviewProfile.independentTransactionBatchV1.wireName,
        ])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Review scan did not complete."))
        }
      }
    case "approveVaultReview":
      guard let approval = reviewScans.parseTransactionApproval(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid review approval.")); return
      }
      reviewScans.approve(approval) { completion in
        switch completion {
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Signing did not complete. Scan a new request."))
        case .success(let display):
          guard let lifetime = self.reviewScans.responseLifetime(id: approval.id),
                let lifetimeValue = lifetime.channelValue(now: IOSMonotonicClock.now()),
                let payload = display?.withBytes({ Data(buffer: $0) }) else {
            self.reviewScans.cancel(id: approval.id)
            result(Self.flutterError(code: "vault_native", message: "Signed response is unavailable. Scan a new request.")); return
          }
          self.responseDisplayId = approval.id
          result(["version": 1, "id": approval.id, "display": FlutterStandardTypedData(bytes: payload),
                  "lifetime": lifetimeValue])
        }
      }
    case "approveVaultIndependentTransactionBatchReview":
      guard let approval = IOSVaultReviewApproval.parse(
        call.arguments, profile: .independentTransactionBatchV1
      ) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid batch review approval.")); return
      }
      reviewScans.approve(approval) { completion in
        switch completion {
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Signing did not complete. Scan a new request."))
        case .success(let display):
          guard let lifetime = self.reviewScans.responseLifetime(id: approval.id),
                let lifetimeValue = lifetime.channelValue(now: IOSMonotonicClock.now()),
                let payload = display?.withBytes({ Data(buffer: $0) }) else {
            self.reviewScans.cancel(id: approval.id)
            result(Self.flutterError(code: "vault_native", message: "Signed response is unavailable. Scan a new request.")); return
          }
          self.responseDisplayId = approval.id
          result(["version": 1, "id": approval.id, "display": FlutterStandardTypedData(bytes: payload),
                  "lifetime": lifetimeValue])
        }
      }
    case "cancelVaultReviewScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid review cancellation.")); return
      }
      _ = qrPresentation?.end(id: id)
      if responseDisplayId == id { responseDisplayId = nil }
      let revoked = reviewScans.cancel(id: id)
      result(["version": 1, "status": revoked ? "revoked" : "absent"])
    case "acknowledgeVaultReviewScanHidden":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid hidden acknowledgement.")); return
      }
      _ = qrPresentation?.end(id: id)
      if responseDisplayId == id { responseDisplayId = nil }
      reviewScans.acknowledgeHidden(id: id) { completion in
        switch completion {
        case .success(let closed):
          if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
          result(["version": 1, "status": closed ? "closed" : "absent"])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Private review closure was not confirmed."))
        }
      }
    case "revealAccount":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account reveal.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Account reveal is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable else {
        result(Self.flutterError(code: "vault_busy", message: "Account reveal is unavailable now.")); return
      }
      guard accountDisplayIsSafe else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private display is unavailable now.")); return
      }
      revealAccount(id: id, result: result)
    case "cancelAccountReveal":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account cancellation.")); return
      }
      if accountDisplayId == id {
        _ = qrPresentation?.end(id: id)
        let root = accountStorageOwner
        accountDisplayId = nil
        accountDisplayExpiry?.cancel()
        accountDisplayExpiry = nil
        NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
        result(["version": 1, "status": "closed"])
        if accountStorageOwner === root { accountStorageOwner = nil }
        root?.close()
        return
      }
      if accountRevealId == id { beginAccountCleanup(id) }
      let root = accountStorageOwner
      if accountCleanup.join(id, completion: { cleanup in
        if !self.hasAccountReveal { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
        if case .failure = cleanup { result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")) }
        else { result(["version": 1, "status": "closed"]) }
        if case .failure = cleanup { root?.block() }
        if self.accountStorageOwner === root { self.accountStorageOwner = nil }
        root?.close()
      }) { return }
      if !hasAccountReveal { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
      result(["version": 1, "status": "absent"])
    case "launchPassphraseWallet":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passphrase wallet request.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Passphrase wallet is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Passphrase wallet is unavailable now.")); return
      }
      guard accountDisplayIsSafe, let presenter = recoveryPresentationSource(), presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed, !presenter.isBeingPresented, presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private input is unavailable now.")); return
      }
      let root: IOSVaultStorageGate.Owner
      do { root = try storageGate.reserveOwner() }
      catch {
        result(Self.flutterError(code: ((error as? IOSVaultFailure) ?? .storage).channelCode,
          message: "Passphrase wallet is unavailable now.")); return
      }
      if let failure = passphraseAdmission.reserve() {
        root.close()
        result(Self.flutterError(code: failure.channelCode, message: "Passphrase wallet is unavailable now.")); return
      }
      var presented: IOSPassphraseViewController!
      let controller = IOSPassphraseViewController(
        id: id, coordinator: vault, storageOwner: root
      ) { [weak self] completion in
        guard let self else { return }
        if self.passphrasePresenter === presented { self.passphrasePresenter = nil }
        self.passphraseAdmission.finish(completion)
        if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
        switch completion {
        case .success: result(["version": 1, "id": id, "status": "opened"])
        case .failure(.cancelled): result(["version": 1, "id": id, "status": "cancelled"])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Passphrase wallet did not open."))
        }
      }
      presented = controller
      rustAdmission.transition { passphrasePresenter = controller }
      presenter.present(controller, animated: false)
    case "cancelPassphraseWallet":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passphrase wallet cancellation.")); return
      }
      guard let presenter = passphrasePresenter, presenter.id == id else {
        if passphraseAdmission.hasFault || vault.hasCleanupFault {
          result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        } else { result(["version": 1, "id": id, "status": "absent"]) }
        return
      }
      presenter.close { cleanup in
        switch cleanup {
        case .success: result(["version": 1, "id": id, "status": "closed"])
        case .failure: result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        }
      }
    case "passphraseWalletStatus":
      guard IOSPassphraseRequest.parsesStatus(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passphrase wallet status request.")); return
      }
      result(["version": 1, "kind": vault.passphraseContextKind().rawValue])
    case "closePassphraseWallet":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid passphrase wallet closure.")); return
      }
      guard passphrasePresenter == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Passphrase entry is still open.")); return
      }
      vault.closePassphraseContext { completion in
        switch completion {
        case .success(let closed):
          result(["version": 1, "id": id, "status": closed ? "closed" : "absent"])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Passphrase wallet did not close."))
        }
      }
    case "launchPhraseView":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid phrase viewing request.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Phrase viewing is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Phrase viewing is unavailable now.")); return
      }
      guard accountDisplayIsSafe, let presenter = recoveryPresentationSource(), presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed, !presenter.isBeingPresented, presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private display is unavailable now.")); return
      }
      let root: IOSVaultStorageGate.Owner
      do { root = try storageGate.reserveOwner() }
      catch { result(Self.flutterError(code: ((error as? IOSVaultFailure) ?? .storage).channelCode,
        message: "Phrase viewing is unavailable now.")); return }
      if let failure = phraseAdmission.reserve() {
        root.close()
        result(Self.flutterError(code: failure.channelCode, message: "Phrase viewing is unavailable now.")); return
      }
      var presented: IOSPhraseViewController!
      let controller = IOSPhraseViewController(id: id, coordinator: vault, storageOwner: root) { [weak self] completion in
        guard let self else { return }
        if self.phrasePresenter === presented { self.phrasePresenter = nil }
        self.phraseAdmission.finish(completion)
        if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
        switch completion {
        case .success: result(["version": 1, "id": id, "status": "closed"])
        case .failure(.cancelled) where presented.cancelledByUser:
          result(["version": 1, "id": id, "status": "cancelled"])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Phrase viewing did not complete.",
            diagnostic: presented.supportDiagnostic))
        }
      }
      presented = controller
      rustAdmission.transition { phrasePresenter = controller }
      presenter.present(controller, animated: false)
    case "cancelPhraseView":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid phrase viewing cancellation.")); return
      }
      guard let presenter = phrasePresenter, presenter.id == id else {
        if phraseAdmission.hasFault || vault.hasCleanupFault {
          result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        } else { result(["version": 1, "id": id, "status": "absent"]) }
        return
      }
      presenter.close { cleanup in
        switch cleanup {
        case .success: result(["version": 1, "id": id, "status": "closed"])
        case .failure: result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed."))
        }
      }
    case "launchRecovery":
      guard let launch = IOSRecoveryLaunch.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid recovery launch.")); return
      }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.flutterError(code: "vault_inactive", message: "Recovery is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Recovery cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable else {
        result(Self.flutterError(code: "vault_busy", message: "Recovery is unavailable now.")); return
      }
      let root: IOSVaultStorageGate.Owner
      let preflight: IOSVaultStorageGate.Use
      do {
        root = try storageGate.reserveOwner()
        do { preflight = try root.acquireUse() } catch { root.close(); throw error }
      } catch { result(Self.flutterError(code: ((error as? IOSVaultFailure) ?? .storage).channelCode,
        message: "Recovery is unavailable now.")); return }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let inventory = preflight.isCurrent ? self.inspectVaultInventory() : .unavailable
        DispatchQueue.main.async {
          var transferred = false
          defer { preflight.close(); if !transferred { root.close() } }
          guard preflight.isCurrent, self.lifecycleGate.isCurrent(ticket), self.rustAdmission.isCurrent(ownerTicket) else {
            result(Self.flutterError(code: "vault_inactive", message: "Recovery was interrupted.")); return
          }
          guard !self.vault.hasCleanupFault, !self.reviewScans.hasCleanupFault, !self.addressScans.hasCleanupFault, !self.recoveryAdmission.hasFault, !self.phraseAdmission.hasFault, !self.passphraseAdmission.hasFault else {
            result(Self.flutterError(code: "vault_storage", message: "Recovery cleanup was not confirmed.")); return
          }
          guard !self.custodyUnavailable else {
            result(Self.flutterError(code: "vault_busy", message: "Recovery is unavailable now.")); return
          }
          guard inventory == .empty || inventory == .locked else {
            result(Self.flutterError(code: "vault_unavailable", message: "Wallet setup requires usable storage.")); return
          }
          guard let presenter = self.recoveryPresentationSource() else {
            result(Self.flutterError(code: "vault_inactive", message: "Recovery presentation is unavailable.")); return
          }
          self.presentRecovery(mode: launch.mode, from: presenter, storageOwner: root) { completion in
            if let value = IOSRecoveryLaunch.completed(completion) {
              result(value)
            }
            else {
              let failure: IOSVaultFailure
              switch completion { case .failure(let value): failure = value; case .success: failure = .native }
              result(Self.flutterError(
                code: Self.multiWalletChannelCode(failure),
                message: "Recovery did not complete."))
            }
          }
          transferred = true
        }
      }
    case "beginWalletAddition":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet lock request.")); return
      }
      guard let ticket = lifecycleGate.ticketIfActive() else {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet lock is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault, !passphraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !hasPrivatePresentation, !cameraAdmissions.hasOwner,
            !genericWork.hasOwner, walletAttempt == nil, walletPasscodeChange == nil,
            responseDisplayId == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Wallet lock is unavailable now.")); return
      }
      let root: IOSVaultStorageGate.Owner
      let use: IOSVaultStorageGate.Use
      do {
        root = try storageGate.reserveOwner()
        do { use = try root.acquireUse() } catch { root.close(); throw error }
      } catch {
        result(Self.flutterError(code: ((error as? IOSVaultFailure) ?? .storage).channelCode,
          message: "Wallet lock is unavailable now.")); return
      }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let capacity = Result {
          #if DEBUG
          if let testCapacityReached = self.testCapacityReached {
            return try testCapacityReached()
          }
          #endif
          return try self.multiWallet.capacityReached()
        }
        DispatchQueue.main.async {
          guard use.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(ownerTicket) else {
            use.close(); root.close()
            result(Self.flutterError(code: "vault_inactive", message: "Recovery was interrupted.")); return
          }
          switch capacity {
          case .success(true):
            use.close(); root.close()
            result(["version": 1, "status": "full"])
          case .failure(let error):
            use.close(); root.close()
            let failure = (error as? IOSVaultFailure) ?? .storage
            result(Self.flutterError(code: failure.channelCode,
              message: "Wallet lock is unavailable now."))
          case .success(false):
            // Conceal the selected wallet before Rust starts retiring it. The
            // rendered callback is presentation evidence only, never setup authority.
            self.publishMultiWalletRetirement("walletAdditionRetired")
            self.rustQueue.async {
              #if DEBUG
              self.testBeforeWalletAdditionTransfer?()
              #endif
              let isCurrent = {
                use.isCurrent && self.lifecycleGate.isCurrent(ticket) &&
                  self.rustAdmission.isCurrent(ownerTicket)
              }
              var transfer = Result {
                try self.multiWallet.beginAdditionTransfer(current: {
                  isCurrent()
                })
              }
              #if DEBUG
              self.testAfterWalletAdditionTransfer?()
              #endif
              if case .failure = transfer {
                do { try self.multiWallet.lockUntilSettled() }
                catch { transfer = .failure(IOSVaultFailure.storage) }
              }
              DispatchQueue.main.async {
                let deliveredCurrent = use.isCurrent && self.lifecycleGate.isCurrent(ticket) &&
                  self.rustAdmission.isCurrent(ownerTicket)
                if case .failure(let error) = transfer,
                   (error as? IOSVaultFailure) == .storage {
                  root.block()
                }
                if case .success = transfer, !deliveredCurrent {
                  self.rustQueue.async {
                    let revokeFailure: IOSVaultFailure?
                    do {
                      try self.multiWallet.lockUntilSettled()
                      revokeFailure = nil
                    } catch {
                      revokeFailure = .storage
                    }
                    DispatchQueue.main.async {
                      if revokeFailure == .storage { root.block() }
                      use.close(); root.close()
                      if let revokeFailure {
                        result(Self.flutterError(code: revokeFailure.channelCode,
                          message: "Wallet lock did not complete."))
                      } else {
                        result(Self.flutterError(code: "vault_inactive",
                          message: "Recovery was interrupted."))
                      }
                    }
                  }
                  return
                }
                use.close(); root.close()
                switch transfer {
                case .success where deliveredCurrent:
                  result(["version": 1, "status": "locked"])
                case .success:
                  result(Self.flutterError(code: "vault_inactive",
                    message: "Recovery was interrupted."))
                case .failure(let error):
                  let failure = (error as? IOSVaultFailure) ?? .storage
                  result(Self.flutterError(code: failure.channelCode,
                    message: "Wallet lock did not complete."))
                }
              }
            }
          }
        }
      }
    case "vaultPresentationRead":
      guard IOSPresentationRequest.selectedRead(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid presentation read.")); return
      }
      do {
        let (context, presentation) = try selectedWalletPresentationForRead()
        let name = IOSAccountNameChannelValue.encode(presentation?.name)
        let session: Any = presentation.map { $0.session.wire as Any } ?? NSNull()
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSAppE2E.recordPresentationName(operation: "read", name: presentation?.name)
        #endif
        result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                "accountName": name,
                "session": session])
      }
      catch IOSVaultFailure.unavailable {
        result(Self.flutterError(code: "vault_unavailable", message: "Account name is unavailable now."))
      }
      catch { result(Self.flutterError(code: "vault_storage", message: "Account name could not be read.")) }
    case "vaultSetupMetadataRead":
      guard IOSPresentationRequest.selectedRead(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid setup metadata read.")); return
      }
      do {
        let (context, metadata) = try selectedWalletPresentationForRead()
        let effectiveHeight = try metadata.map {
          try multiWallet.selectedEffectiveHeight(session: $0.session)
        } ?? nil
        result(IOSSetupMetadataChannelValue.encode(
          network: context.network,
          presentation: metadata,
          effectiveHeight: effectiveHeight))
      } catch IOSVaultFailure.unavailable {
        result(Self.flutterError(code: "vault_unavailable", message: "Setup metadata is unavailable now."))
      } catch { result(Self.flutterError(code: "vault_storage", message: "Setup metadata could not be read.")) }
    case "vaultPresentationWrite":
      guard let request = IOSPresentationRequest.selectedWrite(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account name.")); return
      }
      updateSelectedWalletPresentation(
        name: request.0, avatar: nil, expectedSession: request.1
      ) { outcome in
        switch outcome {
        case .success(let saved):
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordPresentationName(operation: "write", name: saved.name)
          #endif
          result(["version": 2, "network": IOSVaultNetwork.selected == .mainnet ? 0 : 1,
                  "accountName": IOSAccountNameChannelValue.encode(saved.name),
                  "session": saved.session.wire])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Account name could not be saved."))
        }
      }
    case "walletSelectionSession":
      guard IOSPresentationRequest.read(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid wallet selection session request.")); return
      }
      do {
        result(["version": 1, "session": try multiWallet.selectionSession().wire])
      } catch {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet selection is unavailable now."))
      }
    case "beginQrPresentation":
      guard let request = IOSPresentationRequest.beginQR(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR presentation request.")); return
      }
      do {
        guard let qrPresentation, try qrPresentation.begin(id: request.0, boostBrightness: request.1 && request.0 == self.responseDisplayId && request.0 != self.accountDisplayId,
          authorized: { $0 == self.accountDisplayId || $0 == self.responseDisplayId }) else {
          result(Self.flutterError(code: "vault_unavailable", message: "QR presentation has no current native owner.")); return
        }
        result(["version": 1, "id": request.0, "status": "active"])
      } catch { result(Self.flutterError(code: "vault_inactive", message: "QR presentation is unavailable now.")) }
    case "endQrPresentation":
      guard let id = IOSPresentationRequest.endQR(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid QR presentation closure.")); return
      }
      let ended = qrPresentation?.end(id: id) == true
      result(["version": 1, "id": id, "status": ended ? "ended" : "absent"])
    case "networkState":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Network inspection takes no arguments.")); return
      }
      result(networkStateResponse())
    case "networkSwitch":
      guard let args = call.arguments as? [String: Any], args.count == 3,
            args["version"] as? Int == 2, let value = args["target"] as? UInt32,
            let expectedSession = (args["session"] as? String)
              .flatMap(IOSWalletSelectionSession.init(wire:)),
            let target = IOSVaultNetwork(rawValue: value), target != .selected else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid network selection.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Return to this app to switch networks.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner, !genericWork.hasOwner,
            self.responseDisplayId == nil else {
        result(Self.flutterError(code: "vault_busy", message: "Finish the current step before switching networks.")); return
      }
      let foreground = lifecycleGate.ticketIfActive()
      let mutation: UInt64
      multiWalletMutationLock.lock(); mutation = multiWalletMutationEpoch
      multiWalletMutationLock.unlock()
      let current = { [weak self] in
        guard let self, let foreground, self.lifecycleGate.isCurrent(foreground) else { return false }
        self.multiWalletMutationLock.lock(); defer { self.multiWalletMutationLock.unlock() }
        return self.multiWalletMutationEpoch == mutation
      }
      do {
        guard current(), try multiWallet.selectedPresentation().session == expectedSession else {
          throw IOSVaultFailure.cancelled
        }
      } catch {
        result(Self.flutterError(code: "vault_inactive", message: "Wallet selection changed.")); return
      }
      let diagnostics = IOSPhraseDiagnosticTrace()
      vault.switchNetwork(
        target, expectedSelectionSession: expectedSession, current: current,
        diagnostics: diagnostics
      ) { outcome in
        switch outcome {
        case .success:
          result(self.networkStateResponse())
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "The network could not be changed.", diagnostic: diagnostics.wire))
        }
      }
    case "vaultInspect":
      let diagnostics = IOSPhraseDiagnosticTrace()
      diagnostics.mark("inventory")
      guard let arguments = call.arguments as? [String: Any], arguments.count == 1,
            let version = arguments["version"] as? NSNumber,
            CFGetTypeID(version) != CFBooleanGetTypeID(),
            !CFNumberIsFloatType(version), version.int64Value == 2 else {
        diagnostics.fail(IOSVaultFailure.invalidInput.diagnosticReason)
        result(Self.flutterError(code: "invalid_argument", message: "Invalid vault inspection request.",
          diagnostic: diagnostics.wire)); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        diagnostics.fail(IOSVaultFailure.inactive.diagnosticReason)
        result(Self.flutterError(code: "vault_busy", message: "Vault inspection is unavailable now.",
          diagnostic: diagnostics.wire)); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner, !genericWork.hasOwner else {
        diagnostics.fail(IOSVaultFailure.busy.diagnosticReason)
        result(Self.flutterError(code: "vault_busy", message: "Vault inspection is unavailable now.",
          diagnostic: diagnostics.wire)); return
      }
      let storageObservation: IOSVaultStorageGate.Observation
      do { storageObservation = try storageGate.acquireObservation() }
      catch {
        let failure = (error as? IOSVaultFailure) ?? .storage
        result(Self.flutterError(code: failure.channelCode,
          message: "Vault inspection is unavailable now.", diagnostic: diagnostics.wire)); return
      }
      let observation = inspectVaultObservation()
      if observation.state != .locked {
        storageObservation.close()
        result(["version": 2, "status": "observed", "inventory": observation.wire])
        return
      }
      let selectedReadiness = selectedWalletReadiness()
      if case .ready = selectedReadiness {
        storageObservation.close()
        result(["version": 2, "status": "opened", "inventory": observation.wire])
        return
      }
      storageObservation.close()
      if case .selectedWithoutViewing = selectedReadiness {
        do { try lockMultiWalletForRecoveryEntry() }
        catch {
          let failure = (error as? IOSVaultFailure) ?? .storage
          diagnostics.fail(failure.diagnosticReason)
          result(Self.flutterError(code: failure.channelCode,
            message: "Vault selection cleanup did not complete.", diagnostic: diagnostics.wire))
          return
        }
      }
      guard let presenter = recoveryPresentationSource() else {
        result(Self.flutterError(code: "vault_inactive", message: "Vault unlock presentation is unavailable.")); return
      }
      beginWalletAttempt(
        kind: .unlock, purpose: .unlock, from: presenter
      ) { outcome in
        switch outcome {
        case .success(let attempt) where attempt.outcome == .ok:
          let opened = self.inspectVaultObservation()
          guard opened.state == .locked,
                case .ready = self.selectedWalletReadiness() else {
            result(Self.flutterError(code: "vault_storage",
              message: "Vault unlock did not produce a selected wallet.",
              diagnostic: diagnostics.wire)); return
          }
          result(["version": 2, "status": "opened", "inventory": opened.wire])
        case .success(let attempt):
          let failure = IOSMultiWalletStore.failure(for: attempt.outcome)
          diagnostics.fail(failure.diagnosticReason)
          result(Self.flutterError(code: Self.multiWalletChannelCode(failure), message: "Vault unlock did not complete.",
            diagnostic: diagnostics.wire))
        case .failure(.cancelled):
          result(["version": 2, "status": "cancelled"])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode,
            message: "Vault inspection did not complete.", diagnostic: diagnostics.wire))
        }
      }
    case "vaultInventory":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Vault inventory takes no arguments.")); return
      }
      let ticket: IOSLifecycleGate.Ticket
      switch vaultObservationAvailability {
      case .fault:
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      case .busy, .inactive:
        result(Self.flutterError(code: "vault_busy", message: "Vault inventory is unavailable now.")); return
      case .ready(let current): ticket = current
      }
      let observation: IOSVaultStorageGate.Observation
      do { observation = try storageGate.acquireObservation() }
      catch { result(Self.flutterError(code: ((error as? IOSVaultFailure) ?? .storage).channelCode,
        message: "Vault inventory is unavailable now.")); return }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let inventory = observation.isCurrent
          ? self.inspectVaultObservation() : IOSVaultInventoryObservation(.unavailable)
        DispatchQueue.main.async {
          defer { observation.close() }
          let availability = self.vaultObservationAvailability
          if case .fault = availability {
            result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
          }
          guard observation.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(ownerTicket),
                case .ready = availability else {
            result(Self.flutterError(code: "vault_inactive", message: "Vault inventory was interrupted.")); return
          }
          result(inventory.wire)
        }
      }
    case "vaultCapacityReached":
      guard call.arguments == nil else {
        result(Self.flutterError(code: "invalid_argument", message: "Vault capacity takes no arguments.")); return
      }
      let ticket: IOSLifecycleGate.Ticket
      switch vaultObservationAvailability {
      case .fault:
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      case .busy, .inactive:
        result(Self.flutterError(code: "vault_busy", message: "Vault capacity is unavailable now.")); return
      case .ready(let current): ticket = current
      }
      let observation: IOSVaultStorageGate.Observation
      do { observation = try storageGate.acquireObservation() }
      catch { result(Self.flutterError(code: ((error as? IOSVaultFailure) ?? .storage).channelCode,
        message: "Vault capacity is unavailable now.")); return }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let capacity = Result { try self.multiWallet.capacityReached() }
        DispatchQueue.main.async {
          defer { observation.close() }
          let availability = self.vaultObservationAvailability
          if case .fault = availability {
            result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
          }
          guard observation.isCurrent, self.lifecycleGate.isCurrent(ticket),
                self.rustAdmission.isCurrent(ownerTicket), case .ready = availability else {
            result(Self.flutterError(code: "vault_inactive", message: "Vault capacity was interrupted.")); return
          }
          switch capacity {
          case .success(let full): result(full)
          case .failure(let error):
            let failure = (error as? IOSVaultFailure) ?? .storage
            result(Self.flutterError(code: failure.channelCode, message: "Vault capacity is unavailable now."))
          }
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
        if cameraPermission.isPending || storageGate.removalPending || storageGate.hasCleanupFault {
          result(Self.flutterError(code: storageGate.hasCleanupFault ? "native_failure" : "session_pending",
            message: "Native work is unavailable now.")); return
        }
        if phraseAdmission.unavailable || passphraseAdmission.unavailable || reviewScans.hasOwner || reviewScans.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault {
          result(Self.flutterError(code: "session_pending", message: "A protected review is pending.")); return
        }
        let command = try? JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        if command?.count == 1, command?["op"] as? String == "reset" {
          recoveryPresenter?.close()
          vault.cancel { cleanup in
            guard self.lifecycleGate.isCurrent(ticket) else { result(Self.inactiveFlutterError()); return }
            guard case .success = cleanup, !self.recoveryAdmission.hasFault, !self.phraseAdmission.hasFault, !self.passphraseAdmission.hasFault else {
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
      dispatchGeneric(payload.data, ticket: ticket, result: result)

    case "probeCapabilities":
      guard call.arguments == nil || call.arguments is NSNull else {
        result(Self.flutterError(
          code: "invalid_argument",
          message: "probeCapabilities takes no arguments."
        ))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        #if DEBUG
        if let testCapabilities = self.testCapabilities {
          let response = testCapabilities()
          DispatchQueue.main.async { result(response) }
          return
        }
        #endif
        let response = IOSCapabilityProbe.run()
        DispatchQueue.main.async { result(response.asDictionary) }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func registerSigningRoundHiddenResult(_ value: [String: Any]) {
    if value["outcome"] as? String == "replay" {
      responseDisplayId = value["displayId"] as? String
    }
  }

  private func revealAccount(id: String, result: @escaping FlutterResult) {
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { result(Self.flutterError(code: ((error as? IOSVaultFailure) ?? .storage).channelCode,
      message: "Account reveal is unavailable now.")); return }
    accountStorageOwner = root
    accountRevealId = id
    func failed(_ failure: IOSVaultFailure) {
      if accountRevealId == id { accountRevealId = nil }
      if failure == .storage { root.block() }
      result(Self.flutterError(code: failure.channelCode, message: "Account reveal did not complete."))
      if !hasAccountReveal {
        if accountStorageOwner === root { accountStorageOwner = nil }
        root.close()
      }
    }
    cameraAdmissions.invalidate()?()
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return root.isCurrent
    }
    guard cleared else { recoveryAdmission.latchFault(); failed(.storage); return }
    vault.withStorageOwner(root) { vault.exportAccount(id: id) { completion in
      let buffer: IOSVaultDisplayBuffer?
      let qrLifetime: IOSQrLifetime
      switch completion {
      case .failure(let failure): failed(failure); return
      case .success(let value): buffer = value.0; qrLifetime = value.1
      }
      guard self.accountRevealId == id else { failed(.cancelled); return }
      var conversionFailure: IOSVaultFailure = .native
      let display = buffer?.withBytes { bytes -> Data? in
        guard self.lifecycleGate.ticketIfActive() != nil else { conversionFailure = .cancelled; return nil }
        guard self.accountDisplayIsSafe else { conversionFailure = .unavailable; return nil }
        guard qrLifetime.failure(now: IOSMonotonicClock.now()) == nil else { conversionFailure = .expired; return nil }
        guard !bytes.isEmpty, bytes.count <= 96 * 1024 else { return nil }
        return Data(buffer: bytes)
      } ?? nil
      guard var display else { self.vault.cancel { cleanup in
        if case .failure = cleanup { failed(.storage) } else { failed(conversionFailure) }
      }; return }
      self.vault.discardResponse { cleanup in
        defer { display.resetBytes(in: display.startIndex..<display.endIndex) }
        if case .failure = cleanup { failed(.storage); return }
        guard self.accountRevealId == id, self.lifecycleGate.ticketIfActive() != nil else { failed(.cancelled); return }
        guard self.accountDisplayIsSafe else { failed(.unavailable); return }
        guard let lifetimeValue = qrLifetime.channelValue(now: IOSMonotonicClock.now()) else { failed(.expired); return }
        self.accountRevealId = nil
        self.accountDisplayId = id
        if case .timed(let deadline) = qrLifetime { self.expireAccountDisplay(id, deadline: deadline) }
        result(["version": 1, "id": id, "display": FlutterStandardTypedData(bytes: display),
                "lifetime": lifetimeValue])
      }
    } }
  }

  private func networkStateResponse() -> [String: Any] {
    let value = vault_network_state()
    return ["version": 1, "network": Int(value.network), "epoch": value.epoch]
  }

  private static func qrPreferenceResponse(_ value: IOSQrAutoClosePolicyPublication) -> [String: Any] {
    ["version": 1, "enabled": value.enabled, "revision": value.revision,
     "retryRequired": value.retryRequired]
  }

  private func avatarContext() -> IOSAvatarContext? {
    guard case .ready(let foreground) = vaultObservationAvailability else { return nil }
    let ticket = rustAdmission.ticket()
    let kind: IOSAvatarContext.Kind
    switch vault.passphraseContextKind() {
    case .base: kind = .base
    case .passphrase: kind = .hidden
    case .unavailable: return nil
    }
    let selected = vault_network_state()
    guard let network = IOSVaultNetwork(rawValue: selected.network), selected.epoch > 0,
          rustAdmission.isCurrent(ticket), lifecycleGate.isCurrent(foreground) else { return nil }
    return IOSAvatarContext(network: network, networkEpoch: selected.epoch, kind: kind,
      foreground: foreground, admission: ticket, session: nil)
  }

  private func selectedWalletPresentationForRead() throws
    -> (IOSAvatarContext, IOSWalletPresentation?) {
    guard let context = avatarContext() else { throw IOSVaultFailure.unavailable }
    let presentation = try IOSSelectedWalletPresentationRead.resolve(context: context) {
      try multiWallet.selectedPresentation()
    }
    return (context, presentation)
  }

  private func handleSelectedWalletAvatar(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) -> Bool {
    guard call.method == "vaultAvatarRead" || call.method == "vaultAvatarWrite" else { return false }
    let requested = call.method == "vaultAvatarWrite"
      ? IOSPresentationRequest.selectedAvatarWrite(call.arguments) : nil
    guard call.method == "vaultAvatarWrite"
      ? requested != nil : IOSPresentationRequest.selectedRead(call.arguments) else {
      result(Self.flutterError(code: "invalid_argument", message: "Profile image is unavailable now."))
      return true
    }
    guard let context = avatarContext() else {
      result(Self.flutterError(code: "vault_unavailable", message: "Profile image is unavailable now."))
      return true
    }
    guard context.kind == .base else {
      if call.method == "vaultAvatarRead" {
        result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                "avatar": NSNull(), "session": NSNull()])
      } else {
        result(Self.flutterError(code: "vault_unavailable", message: "Profile image is unavailable now."))
      }
      return true
    }
    if let requested {
      guard let avatar = UInt8(requested.0.rawValue) else {
        result(Self.flutterError(code: "invalid_argument", message: "Profile image is unavailable now."))
        return true
      }
      updateSelectedWalletPresentation(
        name: nil, avatar: avatar, expectedSession: requested.1
      ) { outcome in
        switch outcome {
        case .success(let presentation):
          let avatarValue: Any = presentation.avatar == 0
            ? NSNull() : String(format: "%02d", presentation.avatar)
          result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                  "avatar": avatarValue, "session": presentation.session.wire])
        case .failure(let failure):
          result(Self.flutterError(code: failure.channelCode, message: "Profile image is unavailable now."))
        }
      }
      return true
    }
    do {
      let presentation = try multiWallet.selectedPresentation()
      let avatarValue: Any = presentation.avatar == 0
        ? NSNull() : String(format: "%02d", presentation.avatar)
      result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
              "avatar": avatarValue, "session": presentation.session.wire])
    } catch {
      result(Self.flutterError(code: "vault_storage", message: "Profile image is unavailable now."))
    }
    return true
  }

  private func updateSelectedWalletPresentation(
    name: String?,
    avatar: UInt8?,
    expectedSession: IOSWalletSelectionSession,
    completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    multiWalletMutationLock.lock()
    let ticket = multiWalletMutationEpoch
    multiWalletMutationLock.unlock()
    let current = { [weak self] in
      guard let self, use.isCurrent else { return false }
      self.multiWalletMutationLock.lock(); defer { self.multiWalletMutationLock.unlock() }
      return self.multiWalletMutationEpoch == ticket
    }
    rustQueue.async {
      let outcome: Result<IOSWalletPresentation, IOSVaultFailure>
      do {
        guard current() else { throw IOSVaultFailure.cancelled }
        let existing = try self.multiWallet.selectedPresentation()
        guard existing.session == expectedSession else { throw IOSVaultFailure.cancelled }
        outcome = .success(try self.multiWallet.updateSelectedPresentation(
          name: name ?? existing.name, avatar: avatar ?? existing.avatar,
          expectedSession: expectedSession, current: current))
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async {
        if case .failure(.storage) = outcome { use.block() }
        use.close(); owner.close(); completion(outcome)
      }
    }
  }

  private func resetGenericNative() -> Bool {
    #if DEBUG
    if let testGenericReset { return testGenericReset() }
    #endif
    return IOSNativeOwner.reset()
  }

  private func cleanupGeneric(_ scope: IOSGenericNativeWork.Call) -> Bool {
    if let verified = scope.verifiedInterruption { return verified }
    let verified = rustAdmission.transition { resetGenericNative() }
    cameraAdmissions.invalidate()?()
    genericWork.interrupt(verified: verified)
    if !verified { recoveryAdmission.latchFault() }
    return verified
  }

  private func dispatchGeneric(_ input: Data, ticket: IOSLifecycleGate.Ticket, result: @escaping FlutterResult) {
    let scope: IOSGenericNativeWork.Call
    do { scope = try genericWork.reserve() }
    catch {
      result(Self.flutterError(code: storageGate.hasCleanupFault ? "native_failure" : "session_pending",
        message: "A native operation is pending.")); return
    }
    let admissionTicket = rustAdmission.ticket()
    rustQueue.async {
      #if DEBUG
      self.testBeforeGenericDispatch?()
      #endif
      var response: Data? = self.rustAdmission.dispatch(admissionTicket) {
        guard scope.use.isCurrent, self.lifecycleGate.isCurrent(ticket) else { return nil }
        return Self.callRust(input)
      } ?? nil
      #if DEBUG
      if let transform = self.testGenericResult { response = transform(response) }
      #endif
      let deliveredResponse = response
      DispatchQueue.main.async {
        guard scope.isCurrent, self.lifecycleGate.isCurrent(ticket), self.rustAdmission.isCurrent(admissionTicket) else {
          let verified = self.cleanupGeneric(scope)
          self.genericWork.finish(scope, outcome: verified ? .release : .fault) {
            result(verified ? Self.inactiveFlutterError() : Self.flutterError(code: "native_failure", message: "Native cleanup was not confirmed."))
          }
          return
        }
        guard let response = deliveredResponse,
              let outcome = self.observeNativeCall(input, response: response, scope: scope) else {
          let verified = self.cleanupGeneric(scope)
          self.genericWork.finish(scope, outcome: verified ? .release : .fault) {
            result(Self.flutterError(code: "native_failure", message: "Native output was not confirmed."))
          }
          return
        }
        // A failed first call may already have mutated native state. Only a
        // verified reset, while its original root is held, establishes release.
        if case .retain(nil) = outcome {
          let verified = self.cleanupGeneric(scope)
          self.genericWork.finish(scope, outcome: verified ? .release : .fault) {
            result(verified ? FlutterStandardTypedData(bytes: response) : Self.flutterError(code: "native_failure", message: "Native cleanup was not confirmed."))
          }
        } else {
          self.genericWork.finish(scope, outcome: outcome) { result(FlutterStandardTypedData(bytes: response)) }
        }
      }
    }
  }

  private func observeNativeCall(_ input: Data, response: Data,
                                 scope: IOSGenericNativeWork.Call) -> IOSGenericNativeWork.Outcome? {
    guard !response.isEmpty, response.count <= Self.maximumPayloadBytes,
          let value = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
          let ok = value["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID() else { return nil }
    let keys = Set(value.keys)
    if !ok.boolValue {
      guard keys == ["ok", "error"], let error = value["error"] as? String,
            (1...64).contains(error.utf8.count), error.utf8.allSatisfy({ $0 < 128 }) else { return nil }
      let command = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
      let operation = command?["op"] as? String
      // Errors can consume the Rust scan or clear an expired session. Verify
      // fixed reset before releasing their root; an error alone proves no idle.
      if error == "session_expired" ||
          (operation == "scanframe" && command?["handle"] as? String == scope.priorHandle) {
        return .retain(nil)
      }
      return .retain(scope.priorHandle)
    }
    guard let command = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
          let operation = command["op"] as? String else { return nil }
    let reviewKeys: Set<String> = ["ok", "handle", "review", "reviewHash", "requestDigest", "effectHash", "lifetime"]
    switch operation {
    case "review":
      guard keys == reviewKeys, let handle = value["handle"] as? String,
            let binding = IOSVaultReviewBinding.fromCompleted(value, handle: handle) else { return nil }
      binding.close()
      if handle != scope.priorHandle || handle != command["handle"] as? String { return nil }
      return .retain(handle)
    case "scanframe":
      guard let handle = value["handle"] as? String, handle == scope.priorHandle,
            handle == command["handle"] as? String else { return nil }
      if keys == reviewKeys {
        guard let binding = IOSVaultReviewBinding.fromCompleted(value, handle: handle) else { return nil }
        binding.close()
      } else {
        guard keys == ["ok", "handle", "status", "uniqueFragments", "expectedFragments", "lifetime"],
              IOSQrLifetime.validatesChannelValue(value["lifetime"]),
              IOSQrCameraResponse.classify(response) == .progress else { return nil }
      }
      return .retain(handle)
    case "cancel", "reset":
      guard keys == ["ok"] else { return nil }
      if operation == "cancel" {
        guard let handle = command["handle"] as? String,
              scope.priorHandle == nil || scope.priorHandle == handle else { return nil }
        cameraAdmissions.clearHandle(handle)?()
      } else { cameraAdmissions.invalidate()?() }
      return .release
    default: return nil
    }
  }

  private static func nativeToken(_ hex: String) -> VaultNativeToken? {
    guard IOSQrFrameValidator.isValidHandle(hex) else { return nil }
    let bytes = Array(hex.utf8)
    var token = VaultNativeToken()
    func nibble(_ byte: UInt8) -> UInt8 { byte <= 57 ? byte - 48 : byte - 87 }
    withUnsafeMutableBytes(of: &token.bytes) { target in
      for index in 0..<32 { target[index] = nibble(bytes[index * 2]) * 16 + nibble(bytes[index * 2 + 1]) }
    }
    return token
  }

  @discardableResult
  private static func callRust(_ input: Data) -> Data? {
    let output = input.withUnsafeBytes { bytes in
      vault_mobile_call(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
    }
    defer { vault_mobile_free(output) }
    guard output.len > 0,
          output.len <= Self.maximumPayloadBytes,
          let pointer = output.data else { return nil }
    return Data(bytes: pointer, count: output.len)
  }

  private static func jsonData(_ object: [String: Any]) -> Data? {
    guard JSONSerialization.isValidJSONObject(object) else { return nil }
    return try? JSONSerialization.data(withJSONObject: object)
  }

  private static func flutterError(code: String, message: String,
                                   diagnostic: [String: Any]? = nil) -> FlutterError {
    FlutterError(code: code, message: message, details: diagnostic)
  }

  private static func sharedSpendError(
    id: String, code: String, diagnostic: [String: Any]? = nil
  ) -> [String: Any] {
    var value: [String: Any] = [
      "version": 1, "kind": "sharedSpend", "id": id,
      "phase": "error", "result": ["code": code],
    ]
    if let diagnostic {
      value["result"] = ["code": code, "diagnostic": diagnostic]
    }
    return value
  }

  private static func sharedSpendError(
    id: String, failure: IOSVaultFailure, diagnostic: [String: Any]? = nil
  ) -> [String: Any] {
    let channelCode = failure.channelCode
    return sharedSpendError(
      id: id,
      code: channelCode.hasPrefix("vault_") ? String(channelCode.dropFirst(6)) : channelCode,
      diagnostic: diagnostic
    )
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
        "id": "ios-keychain-device-passcode",
        "status": profileStatus.rawValue,
        "reason": profileReason,
      ]],
    ]
  }
}

enum IOSCapabilityClassifier {
  static func classify(
    isSimulator: Bool,
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> IOSCapabilityReport {
    let probeSucceeded = randomStatus == errSecSuccess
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
        details: [probeDetail],
        profileStatus: .unverified,
        profileReason: probeSucceeded
          ? "The simulator exposed the required APIs, but only a physical-device run can validate this profile."
          : "The simulator did not complete the disposable probe and cannot establish physical-device support."
      )
    }

    guard probeSucceeded else {
      let knownUnavailableKeychain = addStatus == errSecAuthFailed
        || addStatus == errSecNotAvailable
      let failureStatus: IOSCapabilityReport.Status = knownUnavailableKeychain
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
        "API availability and item creation do not validate custody, prompt behavior, migration, backup, or update preservation.",
        "Physical G2 validation remains deferred.",
      ],
      profileStatus: .available,
      profileReason: "Required primitives are available at runtime; the custody and authentication profile remains physically unvalidated."
    )
  }

  private static func failureReason(
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> String {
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
        randomStatus: randomStatus,
        preflightCleanupStatus: errSecSuccess,
        addStatus: errSecSuccess,
        cleanupStatus: errSecSuccess
      )
    }

    var addQuery = identity
    addQuery[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    addQuery[kSecAttrSynchronizable] = false
    addQuery[kSecUseDataProtectionKeychain] = true
    addQuery[kSecValueData] = synthetic
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    let cleanupStatus = addStatus == errSecSuccess
      ? SecItemDelete(identity as CFDictionary)
      : errSecSuccess

    return IOSCapabilityClassifier.classify(
      isSimulator: isSimulator,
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
