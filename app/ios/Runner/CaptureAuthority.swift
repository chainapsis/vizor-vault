import Foundation

/// Stable physical identity. Consumer handles/epochs change without replacing
/// the concrete session/preview or completing the capture registry slot.
struct IOSStableCaptureIdentity: Equatable {
  let root: ObjectIdentifier
  let session: ObjectIdentifier
  let preview: ObjectIdentifier
  let token: UInt64
  let viewId: Int64
  let generation: UInt64
}

struct IOSCaptureConsumer: Equatable {
  enum Purpose: Equatable { case unifiedRequestCandidate, unifiedAddress, requestReview, receiveAddress }
  let id: String
  let handle: String
  let purpose: Purpose
  let epoch: UInt64
}

/// One native-only capability, not a physical CLOSED or hidden receipt.
final class IOSUnifiedCaptureTransfer {
  fileprivate let capture: IOSStableCaptureIdentity
  fileprivate let source: IOSCaptureConsumer
  fileprivate let selected: IOSCaptureConsumer
  fileprivate init(capture: IOSStableCaptureIdentity, source: IOSCaptureConsumer, selected: IOSCaptureConsumer) {
    self.capture = capture; self.source = source; self.selected = selected
  }
}

/// Stage-independent app-owned cleanup authority. Nothing here closes a logical
/// storage owner or claims erasure/drain of OS-private display/GPU buffers.
final class IOSCaptureCleanupRecord {
  enum Work: CaseIterable, Hashable { case metadataCallback, nativeWork, mainDelivery }
  enum Fact: CaseIterable, Hashable {
    case mainConcealed, configurationSealed, sessionStopped, metadataSentinel
    case previewDetachedOnMain, channelRetired, captureUseClosed
  }
  final class Ticket {
    fileprivate let capture: IOSStableCaptureIdentity
    fileprivate let consumer: IOSCaptureConsumer
    fileprivate let kind: Work
    fileprivate init(_ capture: IOSStableCaptureIdentity, _ consumer: IOSCaptureConsumer, _ kind: Work) {
      self.capture = capture; self.consumer = consumer; self.kind = kind
    }
  }
  let identity: IOSStableCaptureIdentity
  let source: IOSCaptureConsumer
  let deadline: TimeInterval
  private let lock = NSLock()
  private let now: () -> TimeInterval
  private let stop: (IOSCaptureCleanupRecord) -> Void
  private var consumer: IOSCaptureConsumer
  private var sourceFenced = false
  private var sourceSentinel = false
  private var firstFragmentConsumed = false
  private var transfer: IOSUnifiedCaptureTransfer?
  private var activated = false
  private var closing = false
  private var closed = false
  private var hidden = false
  private var facts: Set<Fact> = []
  private var tickets: [ObjectIdentifier: Ticket] = [:]
  private var waiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var fault = false
  private var primaryCode: String?

  init(identity: IOSStableCaptureIdentity, source: IOSCaptureConsumer, deadline: TimeInterval,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       stop: @escaping (IOSCaptureCleanupRecord) -> Void) {
    self.identity = identity; self.source = source; self.consumer = source
    self.deadline = deadline; self.now = now; self.stop = stop
  }

  var currentConsumer: IOSCaptureConsumer { synchronized { consumer } }
  var captureClosedAppDrained: Bool { synchronized { closed && !fault } }
  var hiddenAndRootReleased: Bool { synchronized { hidden && closed && !fault } }
  var hasFault: Bool { synchronized { fault } }
  var firstFailure: String? { synchronized { primaryCode } }
  var isClosing: Bool { synchronized { closing } }

  func admit(_ kind: Work, consumer expected: IOSCaptureConsumer) -> Ticket? {
    synchronized {
      guard !closing, !fault, consumer == expected,
            (expected == source ? !sourceFenced : (kind != .metadataCallback || activated)) else { return nil }
      let value = Ticket(identity, expected, kind); tickets[ObjectIdentifier(value)] = value
      return value
    }
  }

  func release(_ ticket: Ticket) {
    lock.lock()
    guard ticket.capture == identity, tickets.removeValue(forKey: ObjectIdentifier(ticket)) === ticket else { lock.unlock(); return }
    let callbacks = finishLocked(); lock.unlock(); deliver(callbacks)
  }

  /// Called before joining the metadata queue; never waits for its own callback.
  @discardableResult
  func fenceSource(_ expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard consumer == source, expected == source, !closing, !fault, !sourceFenced else { return false }
      sourceFenced = true; return true
    }
  }

  func sourceQueueDrained(_ expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard expected == source, sourceFenced, !closing, !fault else { return false }
      sourceSentinel = true; return true
    }
  }

  var sourceQuiescent: Bool { synchronized { sourceFenced && sourceSentinel && tickets.isEmpty && !closing && !fault } }

  /// Separate from receipt installation: Rust/decoder consumes the retained
  /// fragment once, while this bit prevents replay of the native handoff.
  func consumedFirstFragment(_ expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard expected == source, sourceFenced, sourceSentinel, tickets.isEmpty,
            !closing, !fault, !firstFragmentConsumed else { return false }
      firstFragmentConsumed = true; return true
    }
  }

  func select(_ selected: IOSCaptureConsumer) -> IOSUnifiedCaptureTransfer? {
    synchronized {
      guard !closing, !fault, transfer == nil, firstFragmentConsumed,
            sourceFenced, sourceSentinel, tickets.isEmpty,
            selected.id == source.id, selected.handle != source.handle,
            IOSUnifiedScanCommand.identity(selected.handle) != nil,
            selected.purpose == .requestReview, source.epoch < UInt64.max,
            selected.epoch == source.epoch + 1 else { return nil }
      let value = IOSUnifiedCaptureTransfer(capture: identity, source: source, selected: selected)
      transfer = value; consumer = selected; return value
    }
  }

  func activate(_ value: IOSUnifiedCaptureTransfer, selected expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard !closing, !fault, !activated, transfer === value,
            value.capture == identity, value.source == source,
            value.selected == expected, consumer == expected else { return false }
      activated = true; return true
    }
  }

  func latchRequestFailure(_ code: String) { synchronized { if primaryCode == nil { primaryCode = code } } }

  /// The selected stage may already be gone. Every joiner retains this exact
  /// record; duplicate close starts no second stop or source lookup.
  func closeAndJoin(consumer expected: IOSCaptureConsumer,
                    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    lock.lock()
    guard expected == consumer || expected == source else { lock.unlock(); completion(.failure(.cancelled)); return }
    if now() >= deadline, !closed { fault = true; if primaryCode == nil { primaryCode = "capture_cleanup" } }
    if fault { lock.unlock(); completion(.failure(.storage)); return }
    if closed { lock.unlock(); completion(.success(())); return }
    waiters.append(completion)
    let begin = !closing; closing = true; sourceFenced = true
    lock.unlock()
    if begin { stop(self) }
  }

  func mark(_ fact: Fact, capture expected: IOSStableCaptureIdentity) -> Bool {
    lock.lock()
    guard expected == identity, closing, !fault, !hidden else { lock.unlock(); return false }
    guard now() < deadline else {
      fault = true; if primaryCode == nil { primaryCode = "capture_cleanup" }
      let callbacks = finishLocked(); lock.unlock(); deliver(callbacks); return false
    }
    switch fact {
    case .mainConcealed: break
    case .configurationSealed: guard facts.contains(.mainConcealed) else { lock.unlock(); return false }
    case .sessionStopped: guard facts.contains(.configurationSealed) else { lock.unlock(); return false }
    case .metadataSentinel: guard facts.contains(.sessionStopped) else { lock.unlock(); return false }
    case .previewDetachedOnMain: guard facts.contains(.sessionStopped), facts.contains(.mainConcealed) else { lock.unlock(); return false }
    case .channelRetired: guard facts.contains(.previewDetachedOnMain) else { lock.unlock(); return false }
    case .captureUseClosed:
      guard tickets.isEmpty, Set(Fact.allCases).subtracting([.captureUseClosed]).isSubset(of: facts) else { lock.unlock(); return false }
    }
    facts.insert(fact)
    let callbacks = finishLocked(); lock.unlock(); deliver(callbacks); return true
  }

  var canCloseCaptureUse: Bool {
    synchronized { closing && !fault && tickets.isEmpty && Set(Fact.allCases).subtracting([.captureUseClosed]).isSubset(of: facts) }
  }

  func failCleanup() {
    lock.lock(); fault = true; closing = true; sourceFenced = true
    if primaryCode == nil { primaryCode = "capture_cleanup" }
    let callbacks = finishLocked(); lock.unlock(); deliver(callbacks)
  }

  /// This is an app rendered-hidden receipt, not camera closure or custody close.
  func acknowledgeHidden(consumer expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard expected == consumer, closed, !fault else { return false }
      guard now() < deadline else {
        fault = true; if primaryCode == nil { primaryCode = "capture_cleanup" }; return false
      }
      hidden = true; return true
    }
  }

  private func finishLocked() -> [(Result<Void, IOSVaultFailure>) -> Void] {
    if fault { let values = waiters; waiters.removeAll(); return values }
    guard closing, !closed, tickets.isEmpty, facts == Set(Fact.allCases) else { return [] }
    closed = true; let values = waiters; waiters.removeAll(); return values
  }
  private func deliver(_ callbacks: [(Result<Void, IOSVaultFailure>) -> Void]) {
    let outcome: Result<Void, IOSVaultFailure> = hasFault ? .failure(.storage) : .success(())
    callbacks.forEach { $0(outcome) }
  }
  private func synchronized<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
}

/// Source alias and selected lookup converge on ONE retained record. CAS is
/// serialized here; native ACK reconciles identity only, never Dart commit.
final class IOSCaptureCleanupRegistry {
  private enum Alias { case active, cancelConsumed, reconciled }
  private let lock = NSLock()
  private var record: IOSCaptureCleanupRecord?
  private var alias: Alias = .active
  private var selected: IOSCaptureConsumer?
  private var transfer: IOSUnifiedCaptureTransfer?

  func install(_ value: IOSCaptureCleanupRecord) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard record == nil else { return false }
    record = value; alias = .active; selected = nil; transfer = nil; return true
  }
  func bindSelected(_ consumer: IOSCaptureConsumer, transfer value: IOSUnifiedCaptureTransfer) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard let record, selected == nil, alias == .active,
          value.capture == record.identity, value.source == record.source,
          value.selected == consumer else { return false }
    selected = consumer; transfer = value; return true
  }
  func acknowledgeSelection(_ expected: IOSCaptureConsumer, activate: Bool) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard let record, selected == expected, alias == .active, !record.isClosing,
          let transfer else { return false }
    if activate, !record.activate(transfer, selected: expected) { return false }
    alias = .reconciled; return true
  }
  func sourceCancellation(_ expected: IOSCaptureConsumer) -> IOSCaptureCleanupRecord? {
    lock.lock(); defer { lock.unlock() }
    guard let record, record.source == expected, alias != .reconciled else { return nil }
    alias = .cancelConsumed; return record
  }
  func selectedRecord(_ expected: IOSCaptureConsumer) -> IOSCaptureCleanupRecord? {
    lock.lock(); defer { lock.unlock() }
    guard selected == expected else { return nil }; return record
  }
  func retire(_ expected: IOSCaptureCleanupRecord) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard record === expected, expected.hiddenAndRootReleased else { return false }
    record = nil; selected = nil; transfer = nil; alias = .reconciled; return true
  }
  var hasOwner: Bool { lock.lock(); defer { lock.unlock() }; return record != nil }
}
