import Flutter
import Foundation
import UIKit

/// Identity of the one Rust camera slot. Native never invents a slot,
/// generation, purpose or close decision; it relays this id and the snapshot.
final class IOSRustCameraLease {
  let cameraId: UInt64
  let ownerTicket: UInt64
  let viewId: Int64
  var handle: String
  var consumerEpoch: UInt64
  var purpose: UInt32

  init(cameraId: UInt64, ownerTicket: UInt64, viewId: Int64, handle: String,
       consumerEpoch: UInt64, purpose: UInt32) {
    self.cameraId = cameraId
    self.ownerTicket = ownerTicket
    self.viewId = viewId
    self.handle = handle
    self.consumerEpoch = consumerEpoch
    self.purpose = purpose
  }

  var isUnified: Bool { purpose == VAULT_CAMERA_PURPOSE_UNIFIED }
  var isRequestReview: Bool { purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW }
  var isAddress: Bool { purpose == VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS }
}

/// OS-side camera host retained strongly by the process adapter until Rust
/// reaches RELEASED or clears the slot. Every action is safe to run twice.
protocol IOSRustCameraHost: AnyObject {
  var hostCameraId: UInt64 { get }
  func executeCameraAction(_ action: UInt32, snapshot: VaultCameraSnapshot,
                           selectedHandle: String?, completion: @escaping () -> Void)
  func closeCameraPhysically(completion: @escaping (Bool) -> Void)
  func releaseCameraHost() -> Bool
  func cameraIngressOpened()
  func cameraRefused(cameraId: UInt64, refusal: UInt32)
  func cameraHostDisposed()
}

/// Process-lived Rust-backed camera adapter. It owns the current Rust camera id,
/// reads and executes snapshot actions in order, acknowledges the revision,
/// routes CAMERA_CLOSE/CAMERA_CHANGED from any lifecycle host even when the
/// Flutter view is gone, and keeps the physical close host strongly until
/// Rust reaches RELEASED.
final class IOSRustCameraAdapter {
  private struct ActionBatch {
    let cameraId: UInt64
    let revision: UInt32
    var remaining: Int
  }
  private final class ActionOnce {
    var done = false
  }
  private static let actionOrder: [UInt32] = [
    VAULT_CAMERA_ACTION_RUN,
    VAULT_CAMERA_ACTION_PAUSE,
    VAULT_CAMERA_ACTION_RESUME,
    VAULT_CAMERA_ACTION_FENCE,
    VAULT_CAMERA_ACTION_REBIND,
    VAULT_CAMERA_ACTION_FIRST_FRAME,
    VAULT_CAMERA_ACTION_TORCH,
    VAULT_CAMERA_ACTION_RELEASE_HOST,
  ]

  weak var bridge: NativeBridge?
  private(set) var lease: IOSRustCameraLease?
  private var host: IOSRustCameraHost?
  private var syncing = false
  private var syncAgain = false
  private var actionBatch: ActionBatch?
  private var closing = false
  private var startRequested = false
  private var hiddenReportedFor: UInt64 = 0
  private var disposedReportedFor: UInt64 = 0
  private var cleanupFailedFor: UInt64 = 0
  private var closedCameraFor: UInt64 = 0
  private var closeWaiters: [(UInt64, (Bool) -> Void)] = []
  private var releasedOwnerTickets = Set<UInt64>()
  private var closeRetryScheduled = false
  private var closeRetryAttempt = 0
  private var closeRetryToken: UInt64 = 0
  private var closeFailureReportedFor: UInt64 = 0
  #if DEBUG
  private var _testCloseFailureReports = 0
  #endif
  private var closeReceiptFor: UInt64 = 0
  private var ingressOpenFor: UInt64 = 0
  private var refusalNotified: (UInt64, UInt32)?
  #if DEBUG
  /// Test-only host factory. It still runs the real Rust slot, events and actions.
  var testMakeHost: ((IOSRustCameraLease, IOSVaultStorageGate.Use, FlutterBinaryMessenger) -> IOSRustCameraHost)?
  #endif

  var hasCamera: Bool { lease != nil }
  var hasHost: Bool { host != nil }
  #if DEBUG
  /// The production endpoint created by `reserve`, for camera-host device tests.
  var testHost: IOSRustCameraHost? { host }
  var testCloseFailureReports: Int { _testCloseFailureReports }
  #endif

  func attachBridge(_ bridge: NativeBridge) { self.bridge = bridge }

  /// Reads one snapshot without a native decision of its own.
  func snapshot(_ camera: UInt64 = 0) -> VaultCameraSnapshot {
    vault_camera_snapshot(camera)
  }

  func isCurrent(_ cameraId: UInt64) -> Bool { lease?.cameraId == cameraId }
  func lease(ownerTicket: UInt64) -> IOSRustCameraLease? {
    lease?.ownerTicket == ownerTicket ? lease : nil
  }
  func lease(handle: String) -> IOSRustCameraLease? {
    lease?.handle == handle ? lease : nil
  }

  func hasCleanupFault() -> Bool {
    let value = vault_camera_snapshot(0)
    return value.fault == VAULT_CAMERA_FAULT_CLEANUP
      || value.phase == VAULT_CAMERA_PHASE_CLEANUP_FAULT
      || value.phase == VAULT_CAMERA_PHASE_HANDOFF_FAULT
  }

  var requiresPrivacyCover: Bool {
    let value = vault_camera_snapshot(0)
    return value.phase == VAULT_CAMERA_PHASE_CLOSING
      || value.phase == VAULT_CAMERA_PHASE_CLOSED
      || value.phase == VAULT_CAMERA_PHASE_RELEASING
      || value.phase == VAULT_CAMERA_PHASE_HANDOFF_FAULT
      || value.phase == VAULT_CAMERA_PHASE_CLEANUP_FAULT
  }

  func exactCleanupReleased(ownerTicket: UInt64) -> Bool {
    releasedOwnerTickets.contains(ownerTicket)
  }

  /// Reserves the view for a registered flow by its live work ticket. Rust
  /// issues the camera id in the returned ticket and refuses duplicate/foreign
  /// reservations, so a second view never takes over the slot.
  func reserve(bridge: NativeBridge, viewId: Int64, handle: String,
               preview: IOSQrPreviewView, messenger: FlutterBinaryMessenger) -> IOSRustCameraLease? {
    precondition(Thread.isMainThread)
    guard lease == nil else { return nil }
    guard let ticket = bridge.cameraWorkTicket(forHandle: handle) else { return nil }
    guard bridge.cameraCanAdmitReservation(handle: handle) else { return nil }
    let result = vault_camera_reserve(
      ticket, viewId, IOSMonotonicClock.milliseconds(), bridge.cameraAdmissionFacts())
    bridge.cameraApplyResult(result)
    guard result.status == 0, result.reply == 0, result.ticket != 0 else { return nil }
    let current = vault_camera_snapshot(result.ticket)
    guard current.ticket == result.ticket else {
      releaseUnattachedCamera(result.ticket)
      return nil
    }
    let next = IOSRustCameraLease(
      cameraId: result.ticket, ownerTicket: ticket, viewId: viewId, handle: handle,
      consumerEpoch: current.consumer_epoch, purpose: current.purpose)
    lease = next
    closing = false
    startRequested = false
    hiddenReportedFor = 0
    disposedReportedFor = 0
    cleanupFailedFor = 0
    closedCameraFor = 0
    closeWaiters.removeAll()
    closeFailureReportedFor = 0
    #if DEBUG
    _testCloseFailureReports = 0
    #endif
    closeReceiptFor = 0
    closeRetryScheduled = false
    closeRetryAttempt = 0
    closeRetryToken &+= 1
    ingressOpenFor = 0
    refusalNotified = nil
    releasedOwnerTickets.remove(ticket)

    guard let root = bridge.cameraStorageOwner(handle),
          let use = try? root.acquireUse() else {
      failReservedCameraWithoutUse(bridge: bridge, cameraId: next.cameraId)
      return nil
    }
    #if DEBUG
    if let make = testMakeHost {
      host = make(next, use, messenger)
      return next
    }
    #endif
    let endpoint = IOSQrCameraHost(
      bridge: bridge, adapter: self, lease: next, preview: preview,
      messenger: messenger, use: use)
    host = endpoint
    if !endpoint.attachPreview() {
      endpoint.reportStartupFailure("camera_unavailable", cleanupFault: false)
      hostDisposed(cameraId: next.cameraId)
      return nil
    }
    return next
  }

  private func releaseUnattachedCamera(_ cameraId: UInt64) {
    let now = IOSMonotonicClock.milliseconds()
    _ = vault_lifecycle_event(VAULT_LIFECYCLE_CAMERA_DISPOSED, now, 0, cameraId)
    _ = vault_lifecycle_event(VAULT_LIFECYCLE_CAMERA_CAPTURE_CLOSED, now, 0, cameraId)
    _ = vault_lifecycle_event(VAULT_LIFECYCLE_CAMERA_RELEASED, now, 0, cameraId)
  }

  private func failReservedCameraWithoutUse(bridge: NativeBridge, cameraId: UInt64) {
    // No physical capture opened; report a cleanup fault so the slot is never
    // reused while the storage lease is unproven.
    _ = bridge.cameraSendEvent(
      VAULT_LIFECYCLE_CAMERA_WORK_FAILED, camera: cameraId,
      facts: bridge.cameraEventFacts(cleanupFault: true))
  }

  // MARK: - Effects

  /// Routes one Rust lifecycle effect bit to the process adapter.
  func effect(_ effect: UInt32) {
    precondition(Thread.isMainThread)
    switch effect {
    case VAULT_LIFECYCLE_EFFECT_CAMERA_CLOSE:
      closeWithoutSnapshot()
    case VAULT_LIFECYCLE_EFFECT_CAMERA_CHANGED:
      sync()
    default:
      break
    }
  }

  /// bit 17: close whatever camera this process holds without reading the
  /// snapshot. Repeats until CAMERA_CAPTURE_CLOSED is reported. After a failed
  /// physical close the scheduled retry alone owns the next attempt; a
  /// lifecycle effect in the meantime starts none.
  func closeWithoutSnapshot() {
    precondition(Thread.isMainThread)
    guard let current = lease, host != nil else { return }
    if closeReceiptFor == current.cameraId || closedCameraFor == current.cameraId { return }
    if closeFailureReportedFor == current.cameraId { return }
    if closing { return }
    startPhysicalClose(cameraId: current.cameraId, ownerTicket: current.ownerTicket)
  }

  private func startPhysicalClose(cameraId: UInt64, ownerTicket: UInt64,
                                  completion: ((Bool) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    guard let target = host else { completion?(false); return }
    if closing {
      if let completion { closeWaiters.append((cameraId, completion)) }
      return
    }
    closing = true
    target.closeCameraPhysically { [weak self] ok in
      guard let self else { completion?(ok); return }
      let deliver = {
        self.completePhysicalClose(cameraId: cameraId, ownerTicket: ownerTicket, ok: ok)
        completion?(ok)
      }
      if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
    }
  }

  /// Closes the physical capture that the terminal round frame reply ended,
  /// then reports CAMERA_CAPTURE_CLOSED with the exact camera id.
  func closeAfterTerminalFrame(completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = lease, host != nil else { completion(false); return }
    if closeReceiptFor == current.cameraId || closedCameraFor == current.cameraId {
      completion(true); return
    }
    if closing || closeFailureReportedFor == current.cameraId {
      closeWaiters.append((current.cameraId, completion))
      return
    }
    startPhysicalClose(cameraId: current.cameraId, ownerTicket: current.ownerTicket,
                       completion: completion)
  }

  private func completePhysicalClose(cameraId: UInt64, ownerTicket: UInt64, ok: Bool) {
    precondition(Thread.isMainThread)
    closing = false
    actionBatch = nil
    syncAgain = false
    if lease?.cameraId == cameraId {
      finishPhysicalClose(cameraId: cameraId, ownerTicket: ownerTicket, ok: ok)
      return
    }
    let waiters = closeWaiters.filter { $0.0 == cameraId }
    closeWaiters.removeAll { $0.0 == cameraId }
    waiters.forEach { $0.1(ok) }
  }

  private func finishPhysicalClose(cameraId: UInt64, ownerTicket: UInt64, ok: Bool) {
    if ok {
      closeReceiptFor = cameraId
      notifyRefusal(cameraId: cameraId, refusal: vault_camera_snapshot(cameraId).refusal)
      let recovered = closeFailureReportedFor == cameraId
      if recovered {
        // The failed close already retired the flow into the covered fault
        // state. Report the physical receipt only to stop Rust's close effects.
        _ = reportEvent(VAULT_LIFECYCLE_CAMERA_CAPTURE_CLOSED, cameraId: cameraId)
      } else {
        closedCameraFor = cameraId
        _ = reportEvent(VAULT_LIFECYCLE_CAMERA_CAPTURE_CLOSED, cameraId: cameraId)
        bridge?.cameraDidReportCaptureClosed(ownerTicket: ownerTicket)
      }
      if !recovered { closeFailureReportedFor = 0 }
      closeRetryAttempt = 0
      closeRetryScheduled = false
      closeRetryToken &+= 1
    } else {
      cleanupFailedFor = cameraId
      notifyRefusal(cameraId: cameraId, refusal: vault_camera_snapshot(cameraId).refusal)
      host?.cameraHostDisposed()
      if closeFailureReportedFor != cameraId {
        closeFailureReportedFor = cameraId
        #if DEBUG
        _testCloseFailureReports += 1
        #endif
        _ = reportEvent(
          VAULT_LIFECYCLE_CAMERA_WORK_FAILED, cameraId: cameraId,
          facts: bridge?.cameraEventFacts(cleanupFault: true))
        bridge?.cameraDidObserveCleanupFault(ownerTicket: ownerTicket)
      }
      scheduleCloseRetry()
    }
    let waiters = closeWaiters.filter { $0.0 == cameraId }
    closeWaiters.removeAll { $0.0 == cameraId }
    waiters.forEach { $0.1(ok) }
  }

  private func notifyRefusal(cameraId: UInt64, refusal: UInt32) {
    if refusal == 0 {
      if refusalNotified?.0 == cameraId { refusalNotified = nil }
      return
    }
    if let notified = refusalNotified, notified.0 == cameraId, notified.1 == refusal { return }
    refusalNotified = (cameraId, refusal)
    host?.cameraRefused(cameraId: cameraId, refusal: refusal)
  }

  private func scheduleCloseRetry() {
    precondition(Thread.isMainThread)
    guard let current = lease, host != nil,
          closedCameraFor != current.cameraId, closeReceiptFor != current.cameraId,
          !closeRetryScheduled else { return }
    closeRetryScheduled = true
    let shift = min(closeRetryAttempt, 6)
    closeRetryAttempt += 1
    let delay = min(5.0, 0.1 * Double(1 << shift))
    let cameraId = current.cameraId
    let token = closeRetryToken
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self else { return }
      guard self.closeRetryToken == token else { return }
      self.closeRetryScheduled = false
      guard let active = self.lease, active.cameraId == cameraId,
            self.closedCameraFor != cameraId, self.closeReceiptFor != cameraId else { return }
      self.startPhysicalClose(cameraId: active.cameraId, ownerTicket: active.ownerTicket)
    }
  }

  /// The frame coordinator waits for exact physical close completion before
  /// publishing an address acceptance. Rust's event 64 and flow fact 33 are
  /// relayed before this completion runs.
  func whenCaptureClosed(cameraId: UInt64, completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    if closedCameraFor == cameraId { completion(true); return }
    if cleanupFailedFor == cameraId { completion(false); return }
    if lease?.cameraId != cameraId { completion(false); return }
    closeWaiters.append((cameraId, completion))
  }

  /// Reads vault_camera_snapshot(0), executes pending actions in order and sends
  /// one CAMERA_EFFECTS_DONE acknowledgement after every action is done.
  func sync() {
    precondition(Thread.isMainThread)
    if syncing || actionBatch != nil { syncAgain = true; return }
    syncing = true
    repeat {
      syncAgain = false
      guard let current = lease else { break }
      let next = vault_camera_snapshot(0)
      if next.ticket == 0 {
        let ticket = current.ownerTicket
        releaseLocal(cameraId: current.cameraId)
        bridge?.cameraDidReleaseHost(ownerTicket: ticket)
        break
      }
      guard next.ticket == current.cameraId else { break }
      current.consumerEpoch = next.consumer_epoch
      current.purpose = next.purpose
      notifyRefusal(cameraId: current.cameraId, refusal: next.refusal)
      if next.phase == VAULT_CAMERA_PHASE_ACTIVE {
        if ingressOpenFor != current.cameraId {
          ingressOpenFor = current.cameraId
          host?.cameraIngressOpened()
        }
      } else {
        ingressOpenFor = 0
      }
      if next.actions != 0 {
        var selectedHandle: String?
        if next.actions & VAULT_CAMERA_ACTION_REBIND != 0 {
          selectedHandle = bridge?.cameraSelectedHandle(forOwnerTicket: current.ownerTicket)
          if let selectedHandle { current.handle = selectedHandle }
        }
        let bits = Self.actionOrder.filter { next.actions & $0 != 0 }
        if let host, !bits.isEmpty {
          actionBatch = ActionBatch(cameraId: current.cameraId, revision: next.revision,
                                    remaining: bits.count)
          for bit in bits {
            let once = ActionOnce()
            host.executeCameraAction(bit, snapshot: next, selectedHandle: selectedHandle) { [weak self] in
              let complete = {
                guard !once.done else { return }
                once.done = true
                self?.completeAction(cameraId: current.cameraId, revision: next.revision)
              }
              if Thread.isMainThread { complete() } else { DispatchQueue.main.async(execute: complete) }
            }
          }
        } else if host == nil {
          _ = reportEvent(
            VAULT_LIFECYCLE_CAMERA_WORK_FAILED, cameraId: current.cameraId,
            facts: bridge?.cameraEventFacts(cleanupFault: true))
        }
      } else if next.phase == VAULT_CAMERA_PHASE_RESERVED, startRequested,
                bridge?.cameraForegroundActive == true {
        _ = reportEvent(VAULT_LIFECYCLE_CAMERA_START, cameraId: current.cameraId)
      }
      if actionBatch != nil { break }
    } while syncAgain
    syncing = false
    if actionBatch == nil, syncAgain {
      syncAgain = false
      sync()
    }
  }

  private func completeAction(cameraId: UInt64, revision: UInt32) {
    precondition(Thread.isMainThread)
    guard var batch = actionBatch, batch.cameraId == cameraId, batch.revision == revision else { return }
    batch.remaining -= 1
    if batch.remaining > 0 { actionBatch = batch; return }
    actionBatch = nil
    let arg = (UInt64(revision) << 32) | cameraId
    _ = reportEvent(VAULT_LIFECYCLE_CAMERA_EFFECTS_DONE, cameraId: cameraId, arg: arg)
    syncAgain = true
    if !syncing {
      syncAgain = false
      sync()
    }
  }

  /// Native view asked Flutter start. Rust accepts only foreground facts and
  /// re-arms CAMERA_CHANGED on foreground return when it refuses.
  func requestStart(cameraId: UInt64) -> UInt32 {
    precondition(Thread.isMainThread)
    guard lease?.cameraId == cameraId else { return VaultStatusCode.invalidHandle }
    startRequested = true
    let result = reportEvent(VAULT_LIFECYCLE_CAMERA_START, cameraId: cameraId)
    return result.status
  }

  // MARK: - Host facts

  func hostDidStream(cameraId: UInt64) {
    precondition(Thread.isMainThread)
    guard lease?.cameraId == cameraId else { return }
    _ = reportEvent(VAULT_LIFECYCLE_CAMERA_STREAMING, cameraId: cameraId)
  }

  func hostDidOpen(cameraId: UInt64) {
    precondition(Thread.isMainThread)
    guard lease?.cameraId == cameraId else { return }
    _ = reportEvent(VAULT_LIFECYCLE_CAMERA_OPENED, cameraId: cameraId)
  }

  func hostDidFence(cameraId: UInt64, _ ok: Bool) {
    precondition(Thread.isMainThread)
    guard let current = lease, current.cameraId == cameraId else { return }
    if ok {
      _ = reportEvent(VAULT_LIFECYCLE_CAMERA_FENCED, cameraId: cameraId)
      bridge?.cameraDidReportFenced(ownerTicket: current.ownerTicket)
    } else {
      _ = reportEvent(
        VAULT_LIFECYCLE_CAMERA_WORK_FAILED, cameraId: cameraId,
        facts: bridge?.cameraEventFacts(cleanupFault: false))
    }
  }

  func hostDidRebind(cameraId: UInt64, _ ok: Bool) {
    precondition(Thread.isMainThread)
    guard lease?.cameraId == cameraId else { return }
    if ok {
      _ = reportEvent(VAULT_LIFECYCLE_CAMERA_REBOUND, cameraId: cameraId)
    } else {
      _ = reportEvent(
        VAULT_LIFECYCLE_CAMERA_WORK_FAILED, cameraId: cameraId,
        facts: bridge?.cameraEventFacts(cleanupFault: false))
    }
  }

  func hostDidRelease(cameraId: UInt64, ok: Bool) {
    precondition(Thread.isMainThread)
    guard let current = lease, current.cameraId == cameraId else { return }
    guard ok else {
      cleanupFailedFor = cameraId
      _ = reportEvent(
        VAULT_LIFECYCLE_CAMERA_WORK_FAILED, cameraId: cameraId,
        facts: bridge?.cameraEventFacts(cleanupFault: true))
      bridge?.cameraDidObserveCleanupFault(ownerTicket: current.ownerTicket)
      return
    }
    _ = reportEvent(VAULT_LIFECYCLE_CAMERA_RELEASED, cameraId: cameraId)
    let cleared = vault_camera_snapshot(0).ticket != cameraId
    if cleared {
      releasedOwnerTickets.insert(current.ownerTicket)
      let ticket = current.ownerTicket
      releaseLocal(cameraId: cameraId)
      bridge?.cameraDidReleaseHost(ownerTicket: ticket)
    }
  }

  /// Opens camera ingress after Rust processed UNIFIED_SELECTION_SEEN.
  func openIngress(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    guard let current = lease, current.ownerTicket == ownerTicket else { return }
    sync()
  }

  /// Native reports an app-rendered hidden receipt once per exact camera.
  func reportHidden(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    guard let current = lease, current.ownerTicket == ownerTicket else { return }
    reportHiddenOnce(cameraId: current.cameraId)
  }

  func reportHiddenOnce(cameraId: UInt64) {
    precondition(Thread.isMainThread)
    guard let current = lease, current.cameraId == cameraId,
          hiddenReportedFor != cameraId else { return }
    hiddenReportedFor = cameraId
    _ = reportEvent(VAULT_LIFECYCLE_CAMERA_HIDDEN, cameraId: cameraId)
  }

  /// The Flutter view is gone; Rust counts DISPOSED as hidden.
  func hostDisposed(cameraId: UInt64) {
    precondition(Thread.isMainThread)
    guard let current = lease, current.cameraId == cameraId,
          disposedReportedFor != cameraId else { return }
    disposedReportedFor = cameraId
    hiddenReportedFor = cameraId
    host?.cameraHostDisposed()
    _ = reportEvent(VAULT_LIFECYCLE_CAMERA_DISPOSED, cameraId: cameraId)
  }

  /// Fails a camera whose startup or frame path could not continue. Rust
  /// decides the ordinary or cleanup close and its effects.
  func failCamera(cameraId: UInt64, cleanupFault: Bool = false) {
    precondition(Thread.isMainThread)
    guard lease?.cameraId == cameraId else { return }
    _ = reportEvent(
      VAULT_LIFECYCLE_CAMERA_WORK_FAILED, cameraId: cameraId,
      facts: bridge?.cameraEventFacts(cleanupFault: cleanupFault))
  }

  @discardableResult
  func reportEvent(_ event: UInt32, cameraId: UInt64, facts: UInt32? = nil,
                   arg: UInt64? = nil) -> VaultLifecycleResult {
    guard let bridge else { return VaultLifecycleResult() }
    return bridge.cameraSendEvent(event, camera: arg ?? cameraId, facts: facts)
  }

  private func releaseLocal(cameraId: UInt64) {
    guard lease?.cameraId == cameraId else { return }
    lease = nil
    host = nil
    closing = false
    startRequested = false
    actionBatch = nil
    syncAgain = false
    ingressOpenFor = 0
  }
}
