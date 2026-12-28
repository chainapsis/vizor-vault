import XCTest
@testable import Runner

/// Models what Rust owns of one round, its phase and closes, and answers each
/// worker call at once unless a test holds it. Rust's own tests prove the real ones.
final class IOSSigningRoundFake {
  let test: SharedSpendTests
  let id = String(repeating: "a", count: 64)
  let gate: IOSVaultStorageGate
  lazy var owner = try! gate.reserveOwner()
  let effects: IOSPrivateWorkEffects

  // Rust
  private(set) var phase = VAULT_ROUND_PHASE_NONE
  private(set) var retained = false
  private var candidate = false
  private var approving = false
  private var signed = false
  private var closing: (whole: Bool, replies: [(UInt32) -> Void])?
  private var hides: [(UInt32) -> Void] = []
  private(set) var requests: [UInt32] = []
  private(set) var rollbacks = 0
  private(set) var ends = 0
  /// A worker still runs, so a close or hide stays unanswered until `drain`.
  var held = false

  // Scripted worker answers
  var foreground = true
  var operationId = String(repeating: "ab", count: 32)
  var fragmentCount = 1
  var binding = [UInt8](repeating: 7, count: 32)
  var onAdmitted: () -> Void = {}
  var prepareStatus: UInt32 = 0
  var replay = false
  var review: (() -> Result<IOSSigningRoundReview, IOSVaultFailure>)?
  var commitReceipts: [VaultRoundCommitResult?] = []
  var finishes: [Result<VaultRoundResponseHandle, IOSVaultFailure>] = []
  var metadata: (() -> Result<IOSSigningRoundMetadata, IOSVaultFailure>)?
  var holdsPrepare = false, holdsReview = false, holdsCommit = false, holdsFinish = false
  var prepared: (() -> Void)?, reviewed: (() -> Void)?, committed: (() -> Void)?
  var finished: ((Result<VaultRoundResponseHandle, IOSVaultFailure>) -> Void)?
  var finish: ((VaultNativeToken, [UInt8], IOSPhraseDiagnosticTrace, @escaping () -> Void,
                @escaping (IOSSigningRoundFinishOutcome) -> Void) -> Void)?
  var frames: [(Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void] = []
  var frameIndexes: [Int] = []
  var reads = 0, commits = 0, approvals = 0, aliases = 0
  var rejectedAlias: Int?
  var events: [[String: Any]] = []
  var endKeepAwake: (String) -> Void = { _ in }

  init(_ test: SharedSpendTests, gate: IOSVaultStorageGate = IOSVaultStorageGate(),
       effects: IOSPrivateWorkEffects = IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
       retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void = { _ in }) {
    self.test = test; self.gate = gate; self.effects = effects; self.retireRoot = retireRoot
  }
  private let retireRoot: (IOSVaultStorageGate.Owner) -> Void

  lazy var rounds = IOSSigningRoundCoordinator(native: .init(
    phase: { [unowned self] in closing == nil ? phase : VAULT_ROUND_PHASE_CLOSING },
    request: { [unowned self] in request($0, $1, $2) },
    foreground: { [unowned self] in foreground },
    prepare: { [unowned self] _, done in
      let status = prepareStatus, replays = replay, outcome: UInt32 = retained ? 3 : 1
      let answer = { [self] in
        var result = VaultRoundPreparedResult(); result.status = status
        if status == 0 {
          if closing == nil { phase = replays ? VAULT_ROUND_PHASE_RESPONSE : VAULT_ROUND_PHASE_PREPARING }
          candidate = !replays
          result.outcome = replays ? 2 : outcome
          if replays { result.response = test.roundReplay(30).response } else {
            result.candidate = test.roundScan(21).scan; result.review_bytes = 1
            withUnsafeMutableBytes(of: &result.review_binding) { $0.copyBytes(from: binding) }
          }
        }
        done(result)
      }
      phase = VAULT_ROUND_PHASE_PREPARING
      if holdsPrepare { prepared = answer } else { answer() }
    },
    review: { [unowned self] _, _, storage, done in
      XCTAssertTrue(storage === owner); reads += 1
      let answer = { [self] in done(review?() ?? .success(test.roundReview(operationId: operationId, fragmentCount: fragmentCount))) }
      if holdsReview { reviewed = answer } else { answer() }
    },
    commit: { [unowned self] _, binding, done in
      XCTAssertEqual(binding.count, 32); commits += 1
      var receipt = VaultRoundCommitResult(); receipt.state = 2; receipt.review = test.roundScan(22).scan
      let value: VaultRoundCommitResult? = commitReceipts.isEmpty ? receipt : commitReceipts.removeFirst()
      let answer = { [self] in
        if value?.status == 0, closing == nil { phase = VAULT_ROUND_PHASE_REVIEW; retained = false }
        done(value)
      }
      if holdsCommit { committed = answer } else { answer() }
    },
    finish: { [unowned self] token, binding, storage, trace, admit, done in
      XCTAssertTrue(storage === owner)
      if let finish { finish(token, binding, trace, admit, done); return }
      approvals += 1; phase = VAULT_ROUND_PHASE_APPROVAL; approving = true; candidate = false
      admit()
      let answer: (Result<VaultRoundResponseHandle, IOSVaultFailure>) -> Void = { [self] in
        if case .success = $0 { signed = true }
        done($0)
      }
      if holdsFinish { finished = answer; onAdmitted() } else {
        answer(finishes.isEmpty ? .success(test.roundReplay(30).response) : finishes.removeFirst())
      }
    },
    redisplay: { [unowned self] _, storage, _, done in
      XCTAssertTrue(storage === owner)
      done(metadata?() ?? .success(test.roundFrames(frameCount: fragmentCount, operationId: operationId)))
    },
    frame: { [unowned self] _, index, storage, _, _, done in
      XCTAssertTrue(storage === owner); frameIndexes.append(index); frames.append(done)
    },
    reportCameraHidden: { _ in }, concealDisplay: { _ in },
    endKeepAwake: { [unowned self] in endKeepAwake($0) }, event: { [unowned self] in events.append($0) },
    makeAlias: { [unowned self] in
      aliases += 1
      return aliases == rejectedAlias ? nil : String(format: "%064llx", UInt64(aliases))
    }
  ), workEffects: effects, retireRoot: retireRoot)

  private func request(_ event: UInt32, _ arg: UInt64, _ reply: @escaping (UInt32) -> Void) {
    requests.append(event)
    switch event {
    case VAULT_LIFECYCLE_ROUND_HIDE:
      hides.append(reply)
      if !held { drain() }
    case VAULT_LIFECYCLE_ROUND_SETTLED:
      let approved = phase == VAULT_ROUND_PHASE_APPROVAL && closing == nil
      approving = false
      if approved && signed { signed = false; phase = VAULT_ROUND_PHASE_RESPONSE; reply(VAULT_LIFECYCLE_REPLY_ROUND_RESPONSE) }
      else if approved && arg == 1 { rollbacks += 1; phase = VAULT_ROUND_PHASE_REVIEW; reply(VAULT_LIFECYCLE_REPLY_ROUND_REVIEW) }
      else { close(whole: true, reply) }
    default: close(whole: event == VAULT_LIFECYCLE_ROUND_END, reply)
    }
  }
  private func close(whole: Bool, _ reply: @escaping (UInt32) -> Void) {
    if let running = closing { closing = (running.whole || whole, running.replies + [reply]) }
    else {
      let scanning = (VAULT_ROUND_PHASE_SCANNING...VAULT_ROUND_PHASE_PREPARING).contains(phase)
        || phase == VAULT_ROUND_PHASE_REVIEW && candidate
      guard phase != VAULT_ROUND_PHASE_NONE, whole || scanning else { reply(VAULT_LIFECYCLE_REPLY_ROUND_ABSENT); return }
      closing = (whole, [reply])
    }
    if !held, !approving { drain() }
  }
  /// The worker ended. A status other than zero means the cleanup is unprovable.
  func drain(_ status: UInt32 = 0, beforeReply: () -> Void = {}) {
    held = false
    let hidden = hides; hides = []
    hidden.forEach { $0(VAULT_LIFECYCLE_REPLY_ROUND_HIDDEN) }
    guard let running = closing else { return }
    let keeps = !running.whole && retained
    if !keeps { ends += 1 }
    phase = keeps ? VAULT_ROUND_PHASE_RESPONSE : VAULT_ROUND_PHASE_NONE
    candidate = false; closing = nil
    let answer = status != 0 ? VAULT_LIFECYCLE_REPLY_STORAGE
      : keeps ? VAULT_LIFECYCLE_REPLY_ROUND_RETAINED : VAULT_LIFECYCLE_REPLY_ROUND_CLOSED
    beforeReply()
    running.replies.forEach { $0(answer) }
  }

  // MARK: - Steps every test shares

  func begin(_ seed: UInt8 = 10, id: String? = nil) -> String {
    retained = phase == VAULT_ROUND_PHASE_RESPONSE
    phase = VAULT_ROUND_PHASE_SCANNING; candidate = false
    return try! rounds.adopt(id: id ?? self.id, begin: test.roundScan(seed, state: retained ? 4 : 0),
                             storageOwner: owner).get().handle
  }
  func stop(_ alias: String, _ seed: UInt8 = 10) {
    phase = VAULT_ROUND_PHASE_STOPPING
    XCTAssertNotNil(rounds.acceptFrame(test.roundScan(seed, state: 3, unique: 1, expected: 1), handle: alias))
    phase = VAULT_ROUND_PHASE_STOPPED
    XCTAssertTrue(rounds.cameraStopped(handle: alias))
  }
  func scanned(_ seed: UInt8 = 10) -> String { let alias = begin(seed); stop(alias, seed); return alias }
  func review(_ alias: String) -> [String: Any]? {
    var value: [String: Any]?
    rounds.acknowledgeHidden(id: rounds.id(for: alias) ?? id, handle: alias) { value = try? $0.get() }
    return value
  }
  func sign(_ review: [String: Any], _ completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void = { _ in }) {
    rounds.finish(id: review["ownerId"] as! String, reviewId: review["reviewId"] as! String,
                  binding: review["binding"] as! String, completion: completion)
  }
  /// Signs one request and hides its response.
  func signedPredecessor() {
    var response: [String: Any]?
    sign(review(scanned())!) { response = try? $0.get() }
    XCTAssertEqual(hide(response!["displayId"] as! String), "hidden")
  }
  func hide(_ display: String) -> String? {
    var status: String?
    rounds.concealResponse(id: rounds.operation?.id ?? id, displayId: display) { status = try? $0.get()["status"] as? String }
    return status
  }
}


/// Test-only OS endpoint driven by the real Rust camera adapter. It performs
/// no AVFoundation work but reports the same facts and executes actions twice
/// safely, so native tests still exercise the Rust slot and explicit replies.
final class IOSTestRustCameraHost: IOSRustCameraHost {
  weak var bridge: NativeBridge?
  let adapter: IOSRustCameraAdapter
  let hostCameraId: UInt64
  let ownerTicket: UInt64
  let viewId: Int64
  var handle: String
  var use: IOSVaultStorageGate.Use?
  var autoStream: Bool
  var autoClose = true
  var autoHiddenRelease = true
  var actions: [UInt32] = []
  var closeCount = 0
  var releaseCount = 0
  var closed = false
  var paused = false
  var ingressOpened = 0
  var pendingClose: ((Bool) -> Void)?
  var holdClose = false
  var holdActions = false
  var pendingActions: [() -> Void] = []

  init(bridge: NativeBridge, adapter: IOSRustCameraAdapter, lease: IOSRustCameraLease,
       use: IOSVaultStorageGate.Use, autoStream: Bool = true) {
    self.bridge = bridge; self.adapter = adapter
    self.hostCameraId = lease.cameraId; self.ownerTicket = lease.ownerTicket
    self.viewId = lease.viewId; self.handle = lease.handle
    self.use = use; self.autoStream = autoStream
  }

  func executeCameraAction(_ action: UInt32, snapshot: VaultCameraSnapshot,
                           selectedHandle: String?, completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    actions.append(action)
    switch action {
    case VAULT_CAMERA_ACTION_RUN:
      if autoStream {
        adapter.hostDidOpen(cameraId: hostCameraId)
        adapter.hostDidStream(cameraId: hostCameraId)
      }
    case VAULT_CAMERA_ACTION_PAUSE:
      paused = true
    case VAULT_CAMERA_ACTION_RESUME:
      paused = false
    case VAULT_CAMERA_ACTION_FENCE:
      adapter.hostDidFence(cameraId: hostCameraId, true)
    case VAULT_CAMERA_ACTION_REBIND:
      if let selectedHandle { handle = selectedHandle }
      adapter.hostDidRebind(cameraId: hostCameraId, true)
    case VAULT_CAMERA_ACTION_FIRST_FRAME, VAULT_CAMERA_ACTION_TORCH:
      break
    case VAULT_CAMERA_ACTION_RELEASE_HOST:
      let ok = releaseCameraHost()
      adapter.hostDidRelease(cameraId: hostCameraId, ok: ok)
    default:
      break
    }
    if holdActions { pendingActions.append(completion) } else { completion() }
  }

  func closeCameraPhysically(completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    closeCount += 1
    if closed { completion(true); return }
    if holdClose {
      pendingClose = completion; return
    }
    closed = autoClose
    completion(autoClose)
  }

  func finishHeldClose(_ ok: Bool) {
    closed = ok
    let completion = pendingClose
    pendingClose = nil
    completion?(ok)
  }

  func releaseCameraHost() -> Bool {
    precondition(Thread.isMainThread)
    releaseCount += 1
    if let use {
      self.use = nil
      if !use.closeAfterDrain() {
        use.block(); use.close(); return false
      }
    }
    return true
  }

  func cameraIngressOpened() { ingressOpened += 1 }

  func cameraRefused(cameraId: UInt64, refusal: UInt32) {}

  func cameraHostDisposed() {}
}

func reserveTestCamera(_ bridge: NativeBridge, viewId: Int64, handle: String,
                       autoStream: Bool = true) -> (lease: IOSRustCameraLease, host: IOSTestRustCameraHost)? {
  var created: IOSTestRustCameraHost?
  let previous = bridge.cameraAdapter.testMakeHost
  bridge.cameraAdapter.testMakeHost = { [weak bridge] lease, use, _ in
    let host = IOSTestRustCameraHost(bridge: bridge!, adapter: bridge!.cameraAdapter,
      lease: lease, use: use, autoStream: autoStream)
    created = host
    return host
  }
  defer { bridge.cameraAdapter.testMakeHost = previous }
  guard let lease = bridge.cameraAdapter.reserve(
    bridge: bridge, viewId: viewId, handle: handle, preview: IOSQrPreviewView(frame: .zero),
    messenger: NativeBridgeTestMessenger()) else { return nil }
  return created.map { (lease, $0) }
}

@discardableResult
func startTestCamera(_ bridge: NativeBridge, cameraId: UInt64) -> UInt32 {
  precondition(Thread.isMainThread)
  return bridge.cameraAdapter.requestStart(cameraId: cameraId)
}

@discardableResult
func closeTestTerminalCamera(_ bridge: NativeBridge, completion: @escaping (Bool) -> Void) -> Bool {
  precondition(Thread.isMainThread)
  bridge.cameraAdapter.closeAfterTerminalFrame { ok in
    if Thread.isMainThread { completion(ok) } else { DispatchQueue.main.async { completion(ok) } }
  }
  return true
}
