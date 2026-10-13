import AVFoundation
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
  #if DEBUG && SEAL_APP_E2E && targetEnvironment(simulator)
  static let shared = IOSAppE2E.makeBridge()
  #else
  static let shared = NativeBridge()
  #endif

  static let channelName = "com.chainapsis.seal/native"
  static let maximumPayloadBytes = 256 * 1024
  static let custodyAdmission = Notification.Name("com.chainapsis.seal.nativeCustodyAdmission")

  private let rustQueue = DispatchQueue(label: "com.chainapsis.seal.native-rust")
  private let lifecycleGate = IOSLifecycleGate()
  private let cameraAdmissions = IOSCameraAdmissionRegistry()
  private let rustAdmission: IOSRustAdmission
  let vault: IOSVaultCoordinator
  private let recoveryAdmission = IOSRecoveryAdmission()
  private var recoveryPresenter: IOSRecoveryViewController?
  private let phraseAdmission = IOSRecoveryAdmission()
  private var phrasePresenter: IOSPhraseViewController?
  private var accountRevealId: String?
  private var accountDisplayId: String?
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
      self.rustAdmission.transition { seal_native_cancel_handle(handle) }
    },
    revoke: { [unowned self] id in
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
      self.channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "reviewScan", "id": id])
    })
  private lazy var addressScans = IOSVaultAddressScan(coordinator: vault,
    foreground: { [unowned self] in self.lifecycleGate.ticketIfActive() != nil && self.accountDisplayIsSafe },
    cameraOccupied: { [unowned self] in self.cameraAdmissions.hasOwner },
    beginNative: { [unowned self] in self.rustAdmission.transition { seal_address_scan_begin() } },
    registerCamera: { [unowned self] handle in self.rustAdmission.transition { self.cameraAdmissions.beginScan(handle, purpose: .receiveAddress) } },
    clearCamera: { [unowned self] handle in
      let close = self.rustAdmission.transition { self.cameraAdmissions.clearHandle(handle) }; close?()
    },
    cancelNative: { [unowned self] handle in self.rustAdmission.transition { seal_native_cancel_handle(handle) } },
    revoke: { [unowned self] id in
      NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
      self.channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "addressScan", "id": id])
    })
  var hasPrivateAccountDisplay: Bool { accountDisplayId != nil || accountCleanup.isBusy }
  var hasAccountReveal: Bool { accountRevealId != nil || accountDisplayId != nil || accountCleanup.isBusy }
  var hasPrivatePresentation: Bool { phraseAdmission.unavailable || hasAccountReveal || reviewScans.hasOwner || reviewScans.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault }
  var requiresPrivacyCover: Bool {
    hasPrivateAccountDisplay || reviewScans.requiresPrivacyCover || addressScans.requiresPrivacyCover || recoveryAdmission.hasFault || phraseAdmission.hasFault || vault.hasCleanupFault
  }
  static let accountDisplayClosed = Notification.Name("com.chainapsis.seal.accountDisplayClosed")
  static let accountDisplayRevoked = Notification.Name("com.chainapsis.seal.accountDisplayRevoked")
  private var custodyUnavailable: Bool {
    vault.isBusy || vault.hasCleanupFault || recoveryAdmission.unavailable || phraseAdmission.unavailable || hasAccountReveal ||
      reviewScans.hasOwner || reviewScans.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault
  }
  private var channel: FlutterMethodChannel?
  private var recoveryPresentationSource: () -> UIViewController? = { nil }

  private init() {
    let admission = IOSRustAdmission()
    rustAdmission = admission
    vault = IOSVaultCoordinator(admission: admission)
  }

  #if DEBUG
  private var testPresentationSafe: (() -> Bool)?
  private var testCameraAuthorized: (() -> Bool)?
  private var testInventory: (() -> IOSVaultInventory)?
  private var testCapabilities: (() -> [String: Any])?
  init(testVault: IOSVaultCoordinator, admission: IOSRustAdmission,
       testPresentationSafe: (() -> Bool)? = nil, testCameraAuthorized: (() -> Bool)? = nil,
       testInventory: (() -> IOSVaultInventory)? = nil, testCapabilities: (() -> [String: Any])? = nil) {
    vault = testVault
    rustAdmission = admission
    self.testPresentationSafe = testPresentationSafe
    self.testCameraAuthorized = testCameraAuthorized
    self.testInventory = testInventory
    self.testCapabilities = testCapabilities
  }
  #endif

  private func inspectVaultInventory() -> IOSVaultInventory {
    #if DEBUG
    if let testInventory { return testInventory() }
    #endif
    return IOSVaultInventory.inspect()
  }

  private var cameraAuthorized: Bool {
    #if DEBUG
    if let testCameraAuthorized { return testCameraAuthorized() }
    #endif
    return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
  }

  func presentRecovery(mode: IOSRecoverySession.Mode, from presenter: UIViewController,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard lifecycleGate.ticketIfActive() != nil else { completion(.failure(.inactive)); return }
    guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault else { completion(.failure(.storage)); return }
    guard !custodyUnavailable, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil, !presenter.isBeingDismissed, !presenter.isBeingPresented
    else { completion(.failure(.busy)); return }
    if let failure = recoveryAdmission.reserve() { completion(.failure(failure)); return }
    cameraAdmissions.invalidate()?()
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
    admission: IOSCameraAdmission,
    fragment: String,
    completion: @escaping (Data) -> Void
  ) {
    precondition(Thread.isMainThread)
    let handle = admission.handle
    if admission.purpose == .receiveAddress {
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
    guard cameraAdmissions.isActive(admission), cameraCanStart(handle), let ticket = lifecycleGate.ticketIfActive() else {
      DispatchQueue.main.async {
        completion(IOSQrCameraResponse.error("camera_inactive"))
      }
      return
    }

    let admissionTicket = rustAdmission.ticket()
    rustQueue.async {
      let response: Data? = self.rustAdmission.dispatch(admissionTicket) {
        guard self.lifecycleGate.isCurrent(ticket), self.cameraAdmissions.isActive(admission) else { return nil }
        return Self.callRust(payload)
      } ?? nil
      DispatchQueue.main.async {
        guard self.lifecycleGate.isCurrent(ticket),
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
              guard let binding = IOSVaultReviewBinding.fromCompleted(value, handle: handle) else {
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
    return lifecycleGate.ticketIfActive() != nil && !custodyUnavailable && !cameraAdmissions.hasOwner
  }

  private func cameraCanStart(_ handle: String) -> Bool {
    guard lifecycleGate.ticketIfActive() != nil, accountDisplayIsSafe, cameraAuthorized, !vault.isBusy,
          !vault.hasCleanupFault, !recoveryAdmission.unavailable, !phraseAdmission.unavailable, !hasAccountReveal else { return false }
    guard !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault else { return false }
    if addressScans.hasOwner { return addressScans.allowsCamera(handle) }
    return !reviewScans.hasOwner || reviewScans.allowsCamera(handle)
  }

  func reserveCamera(viewId: Int64, handle: String) -> IOSCameraAdmission? {
    precondition(Thread.isMainThread)
    guard cameraCanStart(handle) else { return nil }
    return cameraAdmissions.reserve(viewId: viewId, handle: handle)
  }

  func attachCamera(_ admission: IOSCameraAdmission, close: @escaping () -> Void) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraCanStart(admission.handle) else { return false }
    return cameraAdmissions.attach(admission, close: close)
  }

  func canStartCamera(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return cameraAdmissions.isActive(admission) && cameraCanStart(admission.handle)
  }

  func confirmAddressCameraStopped(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    return admission.purpose == .receiveAddress && addressScans.cameraStopped(admission.handle)
  }

  func releaseCamera(_ admission: IOSCameraAdmission) {
    precondition(Thread.isMainThread)
    guard cameraAdmissions.release(admission) else { return }
    if reviewScans.ownsHandle(admission.handle) { reviewScans.cancelHandle(admission.handle) }
    else if addressScans.ownsHandle(admission.handle) { addressScans.cancelHandle(admission.handle) }
    else if let token = Self.nativeToken(admission.handle) {
      let status = rustAdmission.transition { seal_native_cancel_handle(token) }
      if ![0, 2, 5].contains(status) { recoveryAdmission.latchFault() }
    }
  }

  private func closeGenericCamera() {
    guard !reviewScans.hasOwner, !addressScans.hasOwner, let handle = cameraAdmissions.ownedHandle else { return }
    let close = rustAdmission.transition { cameraAdmissions.clearHandle(handle) }
    close?()
    if let token = Self.nativeToken(handle) {
      let status = rustAdmission.transition { seal_native_cancel_handle(token) }
      if ![0, 2, 5].contains(status) { recoveryAdmission.latchFault() }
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
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = phraseAdmission.unavailable || reviewScans.hasOwner || reviewScans.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || cameraAdmissions.hasOwner
    reviewScans.interrupt()
    addressScans.interrupt()
    closeGenericCamera()
    revokeAccountDisplay(cancelPending: true)
    recoveryPresenter?.close()
    phrasePresenter?.close()
    // Invalidate protected retrieval before waiting on Rust. Authentication runs
    // on its own worker, so this queue never waits on a Keychain prompt.
    vault.didEnterBackground(allowIdleReset: !externalOwner)
  }

  func willResignActive() {
    lifecycleGate.didBecomeInactive()
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    let externalOwner = phraseAdmission.unavailable || reviewScans.hasOwner || reviewScans.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault || cameraAdmissions.hasOwner
    revokeAccountDisplay(cancelPending: false)
    recoveryPresenter?.close()
    // Only an expected protected Keychain read may survive temporary inactivity.
    // The privacy cover stays visible; actual background always resets everything.
    closeGenericCamera()
    let handoff = vault.willResignActive(allowIdleReset: !externalOwner)
    phrasePresenter?.willResignActive(protectedReadHandoff: handoff)
    reviewScans.interrupt(protectedReadHandoff: handoff)
    addressScans.interrupt(protectedReadHandoff: handoff)
  }

  func didBecomeActive() {
    lifecycleGate.didBecomeActive()
    vault.didBecomeActive()
  }

  func revokeAccountDisplay(cancelPending: Bool) {
    precondition(Thread.isMainThread)
    let revokedId = accountDisplayId ?? (cancelPending ? accountRevealId : nil)
    if cancelPending, let id = accountRevealId { beginAccountCleanup(id) }
    if let revokedId {
      channel?.invokeMethod("privacyRevoked", arguments: ["version": 1, "kind": "account", "id": revokedId])
    }
  }

  func revokePrivatePresentation() {
    precondition(Thread.isMainThread)
    NotificationCenter.default.post(name: Self.accountDisplayRevoked, object: nil)
    reviewScans.interrupt()
    addressScans.interrupt()
    revokeAccountDisplay(cancelPending: true)
    phrasePresenter?.close()
  }

  private func beginAccountCleanup(_ id: String) {
    accountRevealId = nil
    accountCleanup.reserve(id)
    vault.cancel { cleanup in
      if case .failure = cleanup { self.recoveryAdmission.latchFault() }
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
    switch call.method {
    case "startVaultAddressScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault else {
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
        case .success(let handle): result(["version": 1, "id": id, "handle": handle])
        case .failure(let failure): result(Self.flutterError(code: "vault_\(failure)", message: "Address scan did not complete."))
        }
      }
    case "verifyVaultAddress":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address verification.")); return
      }
      addressScans.verify(id: id) { completion in
        switch completion {
        case .success(let verification): result(["version": 1, "id": id, "verification": verification])
        case .failure(let failure): result(Self.flutterError(code: "vault_\(failure)", message: "Address verification did not complete."))
        }
      }
    case "cancelVaultAddressScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid address cancellation.")); return
      }
      result(["version": 1, "status": addressScans.cancel(id: id) ? "revoked" : "absent"])
    case "acknowledgeVaultAddressScanHidden":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid hidden acknowledgement.")); return
      }
      addressScans.acknowledgeHidden(id: id) { completion in
        switch completion {
        case .success(let closed):
          if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
          result(["version": 1, "status": closed ? "closed" : "absent"])
        case .failure(let failure): result(Self.flutterError(code: "vault_\(failure)", message: "Private address closure was not confirmed."))
        }
      }
    case "startVaultReviewScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid review scan.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault else {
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
        case .success(let handle): result(["version": 1, "id": id, "handle": handle])
        case .failure(let failure):
          result(Self.flutterError(code: "vault_\(failure)", message: "Review scan did not complete."))
        }
      }
    case "approveVaultReview":
      guard let approval = IOSVaultReviewApproval.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid review approval.")); return
      }
      reviewScans.approve(approval) { completion in
        switch completion {
        case .failure(let failure):
          result(Self.flutterError(code: "vault_\(failure)", message: "Signing did not complete. Scan a new request."))
        case .success(let display):
          guard let payload = display?.withBytes({ Data(buffer: $0) }) else {
            self.reviewScans.cancel(id: approval.id)
            result(Self.flutterError(code: "vault_native", message: "Signed response is unavailable. Scan a new request.")); return
          }
          result(["version": 1, "id": approval.id, "display": FlutterStandardTypedData(bytes: payload)])
        }
      }
    case "cancelVaultReviewScan":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid review cancellation.")); return
      }
      let revoked = reviewScans.cancel(id: id)
      result(["version": 1, "status": revoked ? "revoked" : "absent"])
    case "acknowledgeVaultReviewScanHidden":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid hidden acknowledgement.")); return
      }
      reviewScans.acknowledgeHidden(id: id) { completion in
        switch completion {
        case .success(let closed):
          if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
          result(["version": 1, "status": closed ? "closed" : "absent"])
        case .failure(let failure):
          result(Self.flutterError(code: "vault_\(failure)", message: "Private review closure was not confirmed."))
        }
      }
    case "revealAccount":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid account reveal.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Account reveal is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault else {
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
        accountDisplayId = nil
        accountDisplayExpiry?.cancel()
        accountDisplayExpiry = nil
        NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil)
        result(["version": 1, "status": "closed"])
        return
      }
      if accountRevealId == id { beginAccountCleanup(id) }
      if accountCleanup.join(id, completion: { cleanup in
        if !self.hasAccountReveal { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
        if case .failure = cleanup { result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")) }
        else { result(["version": 1, "status": "closed"]) }
      }) { return }
      if !hasAccountReveal { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
      result(["version": 1, "status": "absent"])
    case "launchPhraseView":
      guard let id = IOSAccountReveal.parse(call.arguments) else {
        result(Self.flutterError(code: "invalid_argument", message: "Invalid phrase viewing request.")); return
      }
      guard lifecycleGate.ticketIfActive() != nil else {
        result(Self.flutterError(code: "vault_inactive", message: "Phrase viewing is unavailable now.")); return
      }
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault,
            !recoveryAdmission.hasFault, !phraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Custody cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable, !cameraAdmissions.hasOwner else {
        result(Self.flutterError(code: "vault_busy", message: "Phrase viewing is unavailable now.")); return
      }
      guard accountDisplayIsSafe, let presenter = recoveryPresentationSource(), presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed, !presenter.isBeingPresented, presenter.presentedViewController == nil else {
        result(Self.flutterError(code: "vault_unavailable", message: "Private display is unavailable now.")); return
      }
      if let failure = phraseAdmission.reserve() {
        result(Self.flutterError(code: "vault_\(failure)", message: "Phrase viewing is unavailable now.")); return
      }
      var presented: IOSPhraseViewController!
      let controller = IOSPhraseViewController(id: id, coordinator: vault) { [weak self] completion in
        guard let self else { return }
        if self.phrasePresenter === presented { self.phrasePresenter = nil }
        self.phraseAdmission.finish(completion)
        if !self.requiresPrivacyCover { NotificationCenter.default.post(name: Self.accountDisplayClosed, object: nil) }
        switch completion {
        case .success: result(["version": 1, "id": id, "status": "closed"])
        case .failure(.cancelled): result(["version": 1, "id": id, "status": "cancelled"])
        case .failure(let failure): result(Self.flutterError(code: "vault_\(failure)", message: "Phrase viewing did not complete."))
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
      guard !vault.hasCleanupFault, !reviewScans.hasCleanupFault, !addressScans.hasCleanupFault, !recoveryAdmission.hasFault, !phraseAdmission.hasFault else {
        result(Self.flutterError(code: "vault_storage", message: "Recovery cleanup was not confirmed.")); return
      }
      guard !custodyUnavailable else {
        result(Self.flutterError(code: "vault_busy", message: "Recovery is unavailable now.")); return
      }
      let ownerTicket = rustAdmission.ticket()
      rustQueue.async {
        let inventory = self.inspectVaultInventory()
        DispatchQueue.main.async {
          guard self.lifecycleGate.isCurrent(ticket), self.rustAdmission.isCurrent(ownerTicket) else {
            result(Self.flutterError(code: "vault_inactive", message: "Recovery was interrupted.")); return
          }
          guard !self.vault.hasCleanupFault, !self.reviewScans.hasCleanupFault, !self.addressScans.hasCleanupFault, !self.recoveryAdmission.hasFault, !self.phraseAdmission.hasFault else {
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
        let inventory = self.inspectVaultInventory()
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
        if phraseAdmission.unavailable || reviewScans.hasOwner || reviewScans.hasCleanupFault || addressScans.hasOwner || addressScans.hasCleanupFault {
          result(Self.flutterError(code: "session_pending", message: "A protected review is pending.")); return
        }
        let command = try? JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        if command?.count == 1, command?["op"] as? String == "reset" {
          recoveryPresenter?.close()
          vault.cancel { cleanup in
            guard self.lifecycleGate.isCurrent(ticket) else { result(Self.inactiveFlutterError()); return }
            guard case .success = cleanup, !self.recoveryAdmission.hasFault, !self.phraseAdmission.hasFault else {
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
          guard self.lifecycleGate.isCurrent(ticket) else { return nil }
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
          guard self.observeNativeCall(payload.data, response: response) else {
            result(Self.flutterError(code: "session_pending", message: "Camera ownership could not be transferred.")); return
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

  private func revealAccount(id: String, result: @escaping FlutterResult) {
    accountRevealId = id
    let deadline = IOSMonotonicClock.now() + 120
    func failed(_ failure: IOSVaultFailure) {
      if accountRevealId == id { accountRevealId = nil }
      let code = failure == .alreadyExists ? "already_exists" : String(describing: failure)
      result(Self.flutterError(code: "vault_\(code)", message: "Account reveal did not complete."))
    }
    cameraAdmissions.invalidate()?()
    let cleared = rustAdmission.transition {
      NotificationCenter.default.post(name: Self.custodyAdmission, object: nil)
      return IOSNativeOwner.reset()
    }
    guard cleared else { recoveryAdmission.latchFault(); failed(.storage); return }
    vault.exportAccount { completion in
      let buffer: IOSVaultDisplayBuffer?
      switch completion {
      case .failure(let failure): failed(failure); return
      case .success(let value): buffer = value
      }
      guard self.accountRevealId == id else { failed(.cancelled); return }
      var conversionFailure: IOSVaultFailure = .native
      let display = buffer?.withBytes { bytes -> Data? in
        guard self.lifecycleGate.ticketIfActive() != nil else { conversionFailure = .cancelled; return nil }
        guard self.accountDisplayIsSafe else { conversionFailure = .unavailable; return nil }
        guard IOSMonotonicClock.now() < deadline else { conversionFailure = .expired; return nil }
        guard !bytes.isEmpty, bytes.count <= 1536 else { conversionFailure = .corrupt; return nil }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        guard var input = Self.jsonData(["op": "displayaccount", "account": hex]) else { return nil }
        defer { input.resetBytes(in: input.startIndex..<input.endIndex) }
        guard var output = Self.callRust(input) else { return nil }
        var transferred = false
        defer { if !transferred { output.resetBytes(in: output.startIndex..<output.endIndex) } }
        guard output.count <= 96 * 1024,
              let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              object["ok"] as? Bool == true else { return nil }
        transferred = true
        return output
      } ?? nil
      guard var display else { self.vault.cancel { cleanup in
        if case .failure = cleanup { failed(.storage) } else { failed(conversionFailure) }
      }; return }
      self.vault.discardResponse { cleanup in
        defer { display.resetBytes(in: display.startIndex..<display.endIndex) }
        if case .failure = cleanup { failed(.storage); return }
        guard self.accountRevealId == id, self.lifecycleGate.ticketIfActive() != nil else { failed(.cancelled); return }
        guard self.accountDisplayIsSafe else { failed(.unavailable); return }
        guard IOSMonotonicClock.now() < deadline else { failed(.expired); return }
        self.accountRevealId = nil
        self.accountDisplayId = id
        self.expireAccountDisplay(id, deadline: deadline)
        result(["version": 1, "id": id, "display": FlutterStandardTypedData(bytes: display)])
      }
    }
  }

  private func observeNativeCall(_ input: Data, response: Data) -> Bool {
    guard let command = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
          let value = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
          value["ok"] as? Bool == true else { return true }
    switch command["op"] as? String {
    case "scanbegin":
      guard let handle = value["handle"] as? String, let token = Self.nativeToken(handle) else { return false }
      guard cameraAdmissions.beginScan(handle, purpose: .requestReview) else {
        let status = rustAdmission.transition { seal_native_cancel_handle(token) }
        if ![0, 2, 5].contains(status) { recoveryAdmission.latchFault() }
        return false
      }
    case "reset": cameraAdmissions.invalidate()?()
    case "cancel":
      if let handle = command["handle"] as? String { cameraAdmissions.clearHandle(handle)?() }
    default: break
    }
    return true
  }

  private static func nativeToken(_ hex: String) -> SealNativeToken? {
    guard IOSQrFrameValidator.isValidHandle(hex) else { return nil }
    let bytes = Array(hex.utf8)
    var token = SealNativeToken()
    func nibble(_ byte: UInt8) -> UInt8 { byte <= 57 ? byte - 48 : byte - 87 }
    withUnsafeMutableBytes(of: &token.bytes) { target in
      for index in 0..<32 { target[index] = nibble(bytes[index * 2]) * 16 + nibble(bytes[index * 2 + 1]) }
    }
    return token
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
